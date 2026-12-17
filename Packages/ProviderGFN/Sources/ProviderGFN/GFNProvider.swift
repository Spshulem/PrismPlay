import Foundation
@preconcurrency import LiveKitWebRTC
import Observation
import os.log
import PrismCore
import PrismMedia
import Synchronization

private nonisolated let gfnLog = Logger(subsystem: "org.prismplay", category: "GFNProvider")

@Observable
public final class GFNProvider: NSObject, StreamingProvider, @unchecked Sendable {
    public let descriptor = ProviderDescriptor(
        id: .geforceNow,
        displayName: "GeForce NOW",
        shortTag: "Up to 5K · 120Hz",
        subtitle: "Stream your Steam, Epic & Ubisoft PC games from the cloud",
        sfSymbolName: "bolt.horizontal.icloud",
        accentHex: 0x76B900,
        maturity: .ready,
        supportsWebOAuth: true,
        supportsDeviceCodeAuth: true,
        supportsCatalog: true,
        supportsConsoleTargets: false,
        supportsHDR10Bit: true,
        supports120Hz: true,
        maxResolutionLabel: "5K 120Hz HDR"
    )

    @MainActor public private(set) var authState: ProviderAuthState = .signedOut
    @MainActor public private(set) var sessionState: StreamSessionState = .idle
    @MainActor public private(set) var latestMetrics = StreamMetrics()

    @MainActor public private(set) var availableLoginProviders: [GFNLoginProvider] = [.nvidiaDirect]
    @MainActor public var selectedLoginProvider: GFNLoginProvider = .nvidiaDirect
    @MainActor public private(set) var availableServerZones: [GFNServerZone] = []
    @MainActor public var selectedServerZone: GFNServerZone?

    private let authClient = GFNAuthClient()
    private let gamesClient = GFNGamesClient()
    private let cloudMatch = GFNCloudMatchClient()
    private let statsPoller = PrismRTCStatsPoller()

    private struct InputChannelState: Sendable {
        var protocolVersion: Int = 2
        var handshakeCompleted: Bool = false
        var bridgeAttached: Bool = false
        var gamepadSeqBySlot: [Int: UInt16] = [:]
    }

    private var activeAllocation: GFNSessionAllocation?
    private var activeToken: String?
    private var signaling: GFNSignalingClient?
    private var nvstClient: NVSTRtspClient?
    private var peerConnection: LKRTCPeerConnection?
    private var inputChannel: LKRTCDataChannel?
    private var partiallyReliableInputChannel: LKRTCDataChannel?
    private var videoAdapter: PrismRTCVideoRendererAdapter?
    private var videoTrack: LKRTCVideoTrack?
    private var inputTokenIDs: (UUID?, UUID?, UUID?) = (nil, nil, nil)
    private let inputState = Mutex(InputChannelState())
    private weak var activeInputSource: (any InputEventSource)?
    private weak var activeVideoSink: (any VideoFrameSink)?
    private var qualityConfig = StreamQualityConfig()
    private var heartbeatTask: Task<Void, Never>?

    private static let peerConnectionFactory: LKRTCPeerConnectionFactory = {
        LKRTCInitializeSSL()
        return LKRTCPeerConnectionFactory(
            encoderFactory: LKRTCDefaultVideoEncoderFactory(),
            decoderFactory: PrismVideoDecoderFactory()
        )
    }()

    public override init() {
        super.init()
    }

    public func loadLoginProviders() async {
        if let providers = try? await authClient.fetchLoginProviders(), !providers.isEmpty {
            await MainActor.run {
                availableLoginProviders = providers
                if let exactMatch = providers.first(where: { $0.idpId == selectedLoginProvider.idpId }) {
                    selectedLoginProvider = exactMatch
                } else if let nvidia = providers.first(where: { $0.code.uppercased() == "NVIDIA" }) {
                    selectedLoginProvider = nvidia
                } else {
                    selectedLoginProvider = providers[0]
                }
            }
        }
    }

    private func withServiceToken<T: Sendable>(
        _ operation: (GFNSessionTokens) async throws -> T
    ) async throws -> T {
        let session = try await authClient.ensureValidSession()
        do {
            return try await operation(session)
        } catch GFNHTTPAuthError.unauthorized {
            let refreshed = try await authClient.ensureValidSession(
                forceRefresh: true,
                rejecting: session.serviceToken
            )
            return try await operation(refreshed)
        }
    }

    public func loadServerZonesIfSignedIn() async {
        guard let info = try? await withServiceToken({ session in
            try await cloudMatch.fetchServerInfo(baseURL: session.streamingBaseURL, token: session.serviceToken)
        }) else { return }
        await MainActor.run {
            availableServerZones = info.regions
            if selectedServerZone == nil, let local = info.localRegionName {
                selectedServerZone = info.regions.first { $0.name == local }
            }
        }
    }

    public func restoreSession() async {
        await loadLoginProviders()
        if let saved = await authClient.loadSavedSession() {
            await MainActor.run {
                self.authState = .signedIn(accountName: saved.displayName, tier: saved.membershipTier)
                if let match = availableLoginProviders.first(where: { $0.idpId == saved.idpID }) {
                    selectedLoginProvider = match
                }
            }
            await loadServerZonesIfSignedIn()
        }
    }

    public func exportSavedSession() async -> GFNSessionTokens? {
        await authClient.loadSavedSession()
    }

    public func importSavedSession(_ tokens: GFNSessionTokens) async throws {
        try await authClient.saveSession(tokens)
        await loadLoginProviders()
        await MainActor.run {
            self.authState = .signedIn(accountName: tokens.displayName, tier: tokens.membershipTier)
            if let match = availableLoginProviders.first(where: { $0.idpId == tokens.idpID }) {
                selectedLoginProvider = match
            }
        }
        await loadServerZonesIfSignedIn()
    }

    public func signInInteractive(authenticate: @escaping InteractiveAuthCallback) async throws {
        await MainActor.run { authState = .signingIn("Opening NVIDIA sign-in…") }
        let selectedIdp = await MainActor.run { selectedLoginProvider.idpId }
        let pkce = GFNPKCEChallenge.generate()
        let redirectURI = "http://localhost:2259"

        do {
            guard let url = await authClient.buildAuthorizeURL(
                redirectURI: redirectURI,
                pkce: pkce,
                idpID: selectedIdp
            ) else {
                throw ProviderError.sessionFailed("Unable to build NVIDIA OAuth authorize URL.")
            }

            let callbackURL = try await authenticate(url, "http")
            let params = GFNOAuthLoopbackBridge.parseQuery(callbackURL.query ?? "")
            if let returnedState = params["state"], !returnedState.isEmpty, returnedState != pkce.state {
                throw ProviderError.sessionFailed("OAuth state mismatch on NVIDIA callback.")
            }
            if let err = params["error"], !err.isEmpty {
                let desc = params["error_description"] ?? err
                throw ProviderError.sessionFailed(desc)
            }
            guard let code = params["code"], !code.isEmpty else {
                throw ProviderError.sessionFailed("Authorization code missing from NVIDIA sign-in callback.")
            }
            let tokens = try await authClient.exchangeCode(
                code,
                verifier: pkce.verifier,
                redirectURI: redirectURI,
                idpID: selectedIdp
            )
            try await authClient.saveSession(tokens)
            await MainActor.run {
                authState = .signedIn(accountName: tokens.displayName, tier: tokens.membershipTier)
            }
            await loadServerZonesIfSignedIn()
        } catch {
            let nsError = error as NSError
            if error is CancellationError || (nsError.domain == "com.apple.AuthenticationServices.WebAuthenticationSession" && nsError.code == 1) {
                await MainActor.run { authState = .signedOut }
            } else {
                await MainActor.run { authState = .error(error.localizedDescription) }
            }
            throw error
        }
    }

    public func adoptWebPortalToken(_ jwt: String) async {
        guard let tokens = try? await authClient.adoptPortalToken(jwt) else { return }
        await MainActor.run {
            authState = .signedIn(accountName: tokens.displayName, tier: tokens.membershipTier)
        }
        await loadServerZonesIfSignedIn()
    }

    public func startDeviceCodeSignIn() async throws -> DeviceCodePromptInfo {
        let selectedIdp = await MainActor.run { selectedLoginProvider.idpId }
        await MainActor.run { authState = .signingIn("Requesting login code…") }
        return try await authClient.startDeviceAuthorization(idpID: selectedIdp)
    }

    public func completeDeviceCodeSignIn(prompt: DeviceCodePromptInfo) async throws {
        do {
            let tokens = try await authClient.pollDeviceAuthorization(promptID: prompt.id)
            await MainActor.run {
                authState = .signedIn(accountName: tokens.displayName, tier: tokens.membershipTier)
            }
            await loadServerZonesIfSignedIn()
        } catch {
            await MainActor.run { authState = .error(error.localizedDescription) }
            throw error
        }
    }

    public func signOut() async {
        await stopSession()
        await authClient.clearSession()
        await MainActor.run {
            availableServerZones = []
            selectedServerZone = nil
            authState = .signedOut
        }
    }

    public func fetchCatalog(query: String?) async throws -> [CatalogItem] {
        do {
            return try await withServiceToken { session in
                let baseURL = await MainActor.run { selectedServerZone?.address } ?? session.streamingBaseURL
                return try await gamesClient.fetchCatalog(
                    token: session.serviceToken,
                    streamingBaseURL: baseURL,
                    query: query
                )
            }
        } catch GFNHTTPAuthError.unauthorized {
            throw ProviderError.sessionFailed("NVIDIA session expired or rejected (HTTP 401). Please Sign Out and sign back in to PC Cloud Stream.")
        }
    }

    public func startSession(
        item: CatalogItem,
        quality: StreamQualityConfig,
        videoSink: any VideoFrameSink,
        inputSource: any InputEventSource
    ) async throws {
        if activeAllocation != nil || signaling != nil || nvstClient != nil || peerConnection != nil {
            await stopSession()
        }
        qualityConfig = quality
        activeVideoSink = videoSink
        activeInputSource = inputSource

        await MainActor.run { sessionState = .authenticating }
        let launchAppId = item.metadata["launchAppId"] ?? item.id
        gfnLog.info("Starting GFN session for appId=\(launchAppId) title=\(item.title)")

        await MainActor.run { sessionState = .allocating(status: "Requesting cloud rig…") }
        let (tokens, initialAllocation) = try await withServiceToken { session -> (GFNSessionTokens, GFNSessionAllocation) in
            let baseURL = await MainActor.run { selectedServerZone?.address } ?? session.streamingBaseURL
            let alloc = try await cloudMatch.createSession(
                appId: launchAppId,
                title: item.title,
                token: session.serviceToken,
                streamingBaseURL: baseURL,
                quality: quality
            )
            return (session, alloc)
        }
        activeToken = tokens.serviceToken
        var allocation = initialAllocation
        activeAllocation = allocation

        var nonQueuePolls = 0
        while allocation.status != 2 && allocation.status != 3 {
            try Task.checkCancellation()
            if let q = allocation.queuePosition, q > 0 {
                nonQueuePolls = 0
                await MainActor.run { sessionState = .queued(position: q, etaSeconds: nil) }
            } else {
                nonQueuePolls += 1
                if nonQueuePolls > 120 {
                    throw ProviderError.sessionFailed("Timed out waiting for NVIDIA rig allocation (status \(allocation.status)).")
                }
                await MainActor.run { sessionState = .allocating(status: "Preparing rig…") }
            }
            try await Task.sleep(for: .seconds(1.5))
            allocation = try await withServiceToken { session in
                activeToken = session.serviceToken
                return try await cloudMatch.pollSession(allocation, token: session.serviceToken)
            }
            activeAllocation = allocation
        }

        let prefersDirectNVST = quality.transportPreference == .directLowLatency
        if !prefersDirectNVST {
            await MainActor.run { sessionState = .allocating(status: "Claiming WebRTC stream…") }
            allocation = try await withServiceToken { session in
                activeToken = session.serviceToken
                return try await cloudMatch.claimSession(
                    allocation,
                    appId: launchAppId,
                    token: session.serviceToken,
                    quality: quality
                )
            }
            activeAllocation = allocation

            var claimPolls = 0
            while allocation.status != 2 && allocation.status != 3 {
                try Task.checkCancellation()
                if let q = allocation.queuePosition, q > 0 {
                    claimPolls = 0
                    await MainActor.run { sessionState = .queued(position: q, etaSeconds: nil) }
                } else {
                    claimPolls += 1
                    if claimPolls > 60 {
                        throw ProviderError.sessionFailed("Timed out claiming WebRTC transport (status \(allocation.status)).")
                    }
                    await MainActor.run { sessionState = .allocating(status: "Finalizing stream connection…") }
                }
                try await Task.sleep(for: .seconds(1.2))
                allocation = try await withServiceToken { session in
                    activeToken = session.serviceToken
                    return try await cloudMatch.pollSession(allocation, token: session.serviceToken)
                }
                activeAllocation = allocation
            }
        }

        await MainActor.run { sessionState = .connecting }
        await MainActor.run {
            StreamAudioCoordinator.shared.configureForStreaming(enableMicrophone: quality.enableMicrophone)
        }

        if prefersDirectNVST {
            let targetEndpoint = allocation.rtspsEndpoints.first ?? (!allocation.serverIP.isEmpty ? "rtsps://\(allocation.serverIP):322" : "")
            if let url = URL(string: targetEndpoint.replacingOccurrences(of: "rtsps://", with: "https://")),
               let host = url.host
            {
                let client = NVSTRtspClient(
                    serverHost: host,
                    rtspPort: url.port ?? NVSTRtspClient.defaultControlPort,
                    mediaPort: allocation.mediaPort ?? 47998,
                    sessionId: allocation.sessionId,
                    quality: quality,
                    videoSink: videoSink
                )
                nvstClient = client
                try await client.start()
                attachDirectNVSTInputBridge(client: client, source: inputSource)
                await MainActor.run { sessionState = .streaming }
                return
            }
        }

        guard !allocation.signalingURL.isEmpty else {
            throw ProviderError.sessionFailed("CloudMatch did not return a signaling endpoint (serverIP: '\(allocation.serverIP)').")
        }

        gfnLog.info("Connecting GFN signaling: \(allocation.signalingURL)")
        let sig = GFNSignalingClient(
            signalingURL: allocation.signalingURL,
            sessionId: allocation.sessionId,
            resolution: quality.effectiveWireResolution
        )
        sig.onEvent = { [weak self] event in
            self?.handleSignalingEvent(event)
        }
        signaling = sig
        try await sig.connect()
    }

    public func stopSession() async {
        statsPoller.stop()
        heartbeatTask?.cancel()
        heartbeatTask = nil
        if let src = activeInputSource {
            if let id = inputTokenIDs.0 { src.removeGamepadHandler(id) }
            if let id = inputTokenIDs.1 { src.removeMouseHandler(id) }
            if let id = inputTokenIDs.2 { src.removeKeyboardHandler(id) }
        }
        inputTokenIDs = (nil, nil, nil)
        signaling?.disconnect()
        signaling = nil
        nvstClient?.stop()
        nvstClient = nil
        if let adapter = videoAdapter {
            videoTrack?.remove(adapter)
        }
        videoTrack = nil
        videoAdapter = nil
        peerConnection?.close()
        peerConnection = nil
        inputChannel = nil
        partiallyReliableInputChannel = nil
        inputState.withLock {
            $0 = InputChannelState()
        }

        if let allocation = activeAllocation, let token = activeToken {
            await cloudMatch.stopSession(allocation, token: token)
        }
        activeAllocation = nil
        activeToken = nil
        activeVideoSink?.resetVideoSurface()
        await MainActor.run {
            StreamAudioCoordinator.shared.deactivate()
            sessionState = .ended
        }
    }

    private func handleSignalingEvent(_ event: GFNSignalingEvent) {
        switch event {
        case .connected:
            break
        case let .offer(sdp, _):
            Task { await negotiateWebRTC(offerSDP: sdp) }
        case let .remoteICE(candidate, mid, mline):
            let ice = LKRTCIceCandidate(sdp: candidate, sdpMLineIndex: Int32(mline ?? 0), sdpMid: mid)
            peerConnection?.add(ice) { _ in }
        case let .disconnected(reason):
            Task { @MainActor in
                switch sessionState {
                case .authenticating, .allocating, .queued, .connecting, .streaming, .reconnecting:
                    sessionState = .failed("Signaling disconnected: \(reason)")
                case .idle, .failed, .ended:
                    break
                }
            }
        }
    }

    private func negotiateWebRTC(offerSDP: String) async {
        guard let allocation = activeAllocation else { return }
        let rtcConfig = LKRTCConfiguration()
        rtcConfig.sdpSemantics = .unifiedPlan
        rtcConfig.bundlePolicy = .maxBundle
        rtcConfig.rtcpMuxPolicy = .require
        rtcConfig.continualGatheringPolicy = .gatherContinually
        rtcConfig.audioJitterBufferFastAccelerate = true
        rtcConfig.iceServers = allocation.iceServers.map {
            LKRTCIceServer(urlStrings: $0.urls, username: $0.username, credential: $0.credential)
        }

        let constraints = LKRTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
        guard let pc = Self.peerConnectionFactory.peerConnection(with: rtcConfig, constraints: constraints, delegate: self) else {
            await MainActor.run { sessionState = .failed("Failed to initialize WebRTC peer connection.") }
            return
        }
        peerConnection = pc
        if let sink = activeVideoSink {
            statsPoller.start(peerConnection: pc, sink: sink) { [weak self] metrics in
                self?.latestMetrics = metrics
            }
        }

        let dcConfig = LKRTCDataChannelConfiguration()
        dcConfig.isOrdered = true
        if let dc = pc.dataChannel(forLabel: "input_channel_v1", configuration: dcConfig) {
            inputChannel = dc
            dc.delegate = self
        }

        let prConfig = LKRTCDataChannelConfiguration()
        prConfig.isOrdered = false
        prConfig.maxRetransmits = 0
        if let prdc = pc.dataChannel(forLabel: "input_channel_partially_reliable", configuration: prConfig) {
            partiallyReliableInputChannel = prdc
            prdc.delegate = self
        }

        let normalizedOffer = GFNSDPMunger.normalizeRemoteOffer(offerSDP)
        let offerCodecSummary = GFNSDPMunger.videoCodecSummary(from: offerSDP)
        gfnLog.info("GFN offer video codecs: \(offerCodecSummary)")
        let remoteDesc = LKRTCSessionDescription(type: .offer, sdp: normalizedOffer)
        do {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                pc.setRemoteDescription(remoteDesc) { err in
                    if let err { cont.resume(throwing: err) } else { cont.resume() }
                }
            }
            let answerConstraints = LKRTCMediaConstraints(
                mandatoryConstraints: ["OfferToReceiveVideo": "true", "OfferToReceiveAudio": "true"],
                optionalConstraints: nil
            )
            let answer: LKRTCSessionDescription = try await withCheckedThrowingContinuation { cont in
                pc.answer(for: answerConstraints) { sdp, err in
                    if let err { cont.resume(throwing: err) }
                    else if let sdp { cont.resume(returning: sdp) }
                    else { cont.resume(throwing: ProviderError.sessionFailed("No SDP answer generated.")) }
                }
            }

            if answer.sdp.components(separatedBy: CharacterSet.newlines).contains(where: { $0.hasPrefix("m=video 0 ") }) {
                gfnLog.error("GFN WebRTC answer rejected video stream (m=video 0). Offer codecs: \(offerCodecSummary)")
                throw ProviderError.sessionFailed("WebRTC could not match server video codecs (\(offerCodecSummary)).")
            }

            let codecFiltered = GFNSDPMunger.preferCodec(
                answer.sdp,
                codec: qualityConfig.codec,
                preferTenBit: qualityConfig.effectiveBitDepth >= 10
            )
            let safeSDP = GFNSDPMunger.rewriteH265Safety(
                GFNSDPMunger.injectBandwidth(codecFiltered, videoKbps: qualityConfig.maxBitrateKbps)
            )
            let localDesc = LKRTCSessionDescription(type: .answer, sdp: safeSDP)
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                pc.setLocalDescription(localDesc) { err in
                    if let err { cont.resume(throwing: err) } else { cont.resume() }
                }
            }

            let lines = safeSDP.components(separatedBy: CharacterSet.newlines)
            let ufrag = lines.first { $0.hasPrefix("a=ice-ufrag:") }?.replacingOccurrences(of: "a=ice-ufrag:", with: "") ?? ""
            let pwd = lines.first { $0.hasPrefix("a=ice-pwd:") }?.replacingOccurrences(of: "a=ice-pwd:", with: "") ?? ""
            let fp = lines.first { $0.hasPrefix("a=fingerprint:sha-256 ") }?.replacingOccurrences(of: "a=fingerprint:sha-256 ", with: "") ?? ""
            let nvst = GFNSDPMunger.buildNvstSdp(
                quality: qualityConfig,
                iceUfrag: ufrag.trimmingCharacters(in: .whitespaces),
                icePwd: pwd.trimmingCharacters(in: .whitespaces),
                dtlsFingerprint: fp.trimmingCharacters(in: .whitespaces)
            )
            signaling?.sendAnswer(sdp: safeSDP, nvstSdp: nvst)

            if !allocation.serverIP.isEmpty, let port = allocation.mediaPort ?? Optional(47998) {
                let cand = LKRTCIceCandidate(
                    sdp: "candidate:1 1 UDP 2130706431 \(allocation.serverIP) \(port) typ host",
                    sdpMLineIndex: 0,
                    sdpMid: "0"
                )
                try? await pc.add(cand)
            }
        } catch {
            await MainActor.run { sessionState = .failed(error.localizedDescription) }
        }
    }

    private nonisolated func sendInputPayload(_ data: Data, preferUnreliable: Bool = false) {
        if preferUnreliable, let pr = partiallyReliableInputChannel, pr.readyState == .open {
            _ = pr.sendData(LKRTCDataBuffer(data: data, isBinary: true))
            return
        }
        guard let dc = inputChannel, dc.readyState == .open else { return }
        _ = dc.sendData(LKRTCDataBuffer(data: data, isBinary: true))
    }

    private func attachInputBridge() {
        let shouldAttach = inputState.withLock { state -> Bool in
            if state.bridgeAttached { return false }
            state.bridgeAttached = true
            return true
        }
        guard shouldAttach, let inputSource = activeInputSource else {
            if shouldAttach {
                inputState.withLock { $0.bridgeAttached = false }
            }
            return
        }
        let version = inputState.withLock { $0.protocolVersion }
        sendInputPayload(GFNInputCodec.encodeHapticsEnabled(qualityConfig.enableHaptics, protocolVersion: version))

        let gId = inputSource.addGamepadHandler { [weak self] state in
            guard let self else { return }
            let (ver, seq) = self.inputState.withLock { s -> (Int, UInt16) in
                let cur = s.gamepadSeqBySlot[state.controllerIndex] ?? 1
                s.gamepadSeqBySlot[state.controllerIndex] = cur &+ 1
                return (s.protocolVersion, cur)
            }
            let packet = GFNInputCodec.encodeGamepad(state, sequence: seq, protocolVersion: ver)
            self.sendInputPayload(packet, preferUnreliable: ver >= 3)
        }
        let mId = inputSource.addMouseHandler { [weak self] ev in
            guard let self else { return }
            let ver = self.inputState.withLock { $0.protocolVersion }
            let packet = GFNInputCodec.encodeMouseEvent(ev, protocolVersion: ver)
            let isRelativeMove: Bool = if case .relativeMove = ev { true } else { false }
            self.sendInputPayload(packet, preferUnreliable: ver >= 3 && isRelativeMove)
        }
        let kId = inputSource.addKeyboardHandler { [weak self] ev in
            guard let self else { return }
            let ver = self.inputState.withLock { $0.protocolVersion }
            let packet = GFNInputCodec.encodeKeyboardEvent(ev, protocolVersion: ver)
            self.sendInputPayload(packet)
        }
        inputTokenIDs = (gId, mId, kId)

        heartbeatTask?.cancel()
        heartbeatTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                self?.sendInputPayload(GFNInputCodec.encodeHeartbeat())
            }
        }
    }

    private func attachDirectNVSTInputBridge(client: NVSTRtspClient, source: any InputEventSource) {
        client.sendInputPacket(GFNInputCodec.encodeHapticsEnabled(qualityConfig.enableHaptics))
        let gId = source.addGamepadHandler { state in
            client.sendInputPacket(GFNInputCodec.encodeGamepad(state))
        }
        let mId = source.addMouseHandler { ev in
            client.sendInputPacket(GFNInputCodec.encodeMouseEvent(ev))
        }
        let kId = source.addKeyboardHandler { ev in
            client.sendInputPacket(GFNInputCodec.encodeKeyboardEvent(ev))
        }
        inputTokenIDs = (gId, mId, kId)
        heartbeatTask?.cancel()
        heartbeatTask = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                client.sendInputPacket(GFNInputCodec.encodeHeartbeat())
            }
        }
    }
}

extension GFNProvider: LKRTCPeerConnectionDelegate, LKRTCDataChannelDelegate {
    public nonisolated func peerConnection(_ peerConnection: LKRTCPeerConnection, didChange stateChanged: LKRTCSignalingState) {}

    public nonisolated func peerConnection(_ peerConnection: LKRTCPeerConnection, didAdd stream: LKRTCMediaStream) {
        attachVideoTrack(stream.videoTracks.first)
    }

    public nonisolated func peerConnection(_ peerConnection: LKRTCPeerConnection, didAdd rtpReceiver: LKRTCRtpReceiver, streams: [LKRTCMediaStream]) {
        attachVideoTrack(rtpReceiver.track as? LKRTCVideoTrack ?? streams.first?.videoTracks.first)
    }

    private nonisolated func attachVideoTrack(_ track: LKRTCVideoTrack?) {
        guard let track, videoTrack == nil, let sink = activeVideoSink else { return }
        let adapter = PrismRTCVideoRendererAdapter(sink: sink)
        videoAdapter = adapter
        videoTrack = track
        track.add(adapter)
    }

    public nonisolated func peerConnection(_ peerConnection: LKRTCPeerConnection, didRemove stream: LKRTCMediaStream) {}
    public nonisolated func peerConnectionShouldNegotiate(_ peerConnection: LKRTCPeerConnection) {}

    public nonisolated func peerConnection(_ peerConnection: LKRTCPeerConnection, didChange newState: LKRTCIceConnectionState) {
        gfnLog.info("GFN ICE state: \(newState.rawValue)")
        if newState == .connected || newState == .completed {
            Task { @MainActor in
                sessionState = .streaming
            }
        } else if newState == .failed || newState == .disconnected {
            Task { @MainActor in
                if case .streaming = sessionState {
                    sessionState = .failed("WebRTC connection lost (ICE \(newState.rawValue)).")
                } else if case .connecting = sessionState {
                    sessionState = .failed("WebRTC connection failed (ICE \(newState.rawValue)).")
                }
            }
        }
    }

    public nonisolated func peerConnection(_ peerConnection: LKRTCPeerConnection, didChange newState: LKRTCIceGatheringState) {}

    public nonisolated func peerConnection(_ peerConnection: LKRTCPeerConnection, didGenerate candidate: LKRTCIceCandidate) {
        signaling?.sendICECandidate(candidate: candidate.sdp, sdpMid: candidate.sdpMid, sdpMLineIndex: Int(candidate.sdpMLineIndex))
    }

    public nonisolated func peerConnection(_ peerConnection: LKRTCPeerConnection, didRemove candidates: [LKRTCIceCandidate]) {}
    public nonisolated func peerConnection(_ peerConnection: LKRTCPeerConnection, didOpen dataChannel: LKRTCDataChannel) {
        if dataChannel.label == "input_channel_v1" && inputChannel == nil {
            inputChannel = dataChannel
        } else if dataChannel.label == "input_channel_partially_reliable" && partiallyReliableInputChannel == nil {
            partiallyReliableInputChannel = dataChannel
        }
        dataChannel.delegate = self
    }

    public nonisolated func dataChannelDidChangeState(_ dataChannel: LKRTCDataChannel) {
        if dataChannel.label == "input_channel_v1", dataChannel.readyState == .open {
            // Attach bridge immediately with v2; if server sends v3 handshake, inputState updates dynamically.
            attachInputBridge()
        }
    }

    public nonisolated func dataChannel(_ dataChannel: LKRTCDataChannel, didReceiveMessageWith buffer: LKRTCDataBuffer) {
        if let negotiatedVersion = GFNInputCodec.parseHandshakeProtocolVersion(buffer.data) {
            let alreadyAttached = inputState.withLock { state -> Bool in
                state.protocolVersion = negotiatedVersion
                state.handshakeCompleted = true
                return state.bridgeAttached
            }
            gfnLog.info("GFN input channel handshake negotiated protocol v\(negotiatedVersion)")
            sendInputPayload(GFNInputCodec.encodeHapticsEnabled(qualityConfig.enableHaptics, protocolVersion: negotiatedVersion))
            if !alreadyAttached {
                attachInputBridge()
            }
            return
        }
        if let rumble = GFNInputCodec.decodeRumble(buffer.data) {
            activeInputSource?.triggerHaptics(rumble)
        }
    }
}
