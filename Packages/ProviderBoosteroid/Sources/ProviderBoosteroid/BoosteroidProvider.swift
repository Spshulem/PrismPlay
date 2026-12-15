import Foundation
@preconcurrency import LiveKitWebRTC
import Observation
import os.log
import PrismCore
import PrismMedia

private nonisolated let boosteroidLog = Logger(subsystem: "org.prismplay", category: "BoosteroidProvider")

@Observable
public final class BoosteroidProvider: NSObject, StreamingProvider, @unchecked Sendable {
    public let descriptor = ProviderDescriptor(
        id: .boosteroid,
        displayName: "Cloud PC (Boosteroid)",
        shortTag: "4K · 120Hz · HDR10",
        subtitle: "OpenStroid WebRTC cloud VM + VideoToolbox Main10",
        sfSymbolName: "cloud.bolt",
        accentHex: 0x3370FF,
        maturity: .ready,
        supportsWebOAuth: true,
        supportsDeviceCodeAuth: true,
        supportsCatalog: true,
        supportsConsoleTargets: false,
        supportsHDR10Bit: true,
        supports120Hz: true,
        maxResolutionLabel: "4K 120Hz HDR"
    )

    @MainActor public private(set) var authState: ProviderAuthState = .signedOut
    @MainActor public private(set) var sessionState: StreamSessionState = .idle
    @MainActor public private(set) var latestMetrics = StreamMetrics()

    private let client = BoosteroidClient()
    private let statsPoller = PrismRTCStatsPoller()
    private var tokens: BoosteroidSessionTokens?
    private var activeDetails: BoosteroidSessionDetails?
    private var signalingClient: BoosteroidWebRTCClient?
    private var peerConnection: LKRTCPeerConnection?
    private var inputChannel: LKRTCDataChannel?
    private var videoAdapter: PrismRTCVideoRendererAdapter?
    private var videoTrack: LKRTCVideoTrack?
    private var inputTokenIDs: (UUID?, UUID?, UUID?) = (nil, nil, nil)
    private var icePollingTask: Task<Void, Never>?
    private weak var activeInputSource: (any InputEventSource)?
    private weak var activeVideoSink: (any VideoFrameSink)?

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

    public func restoreSession() async {
        if let saved = await client.loadSavedTokens(), !saved.isExpired {
            tokens = saved
            await MainActor.run {
                authState = .signedIn(accountName: saved.accountName, tier: saved.subscriptionTier)
            }
        }
    }

    public func signInInteractive(authenticate: @escaping InteractiveAuthCallback) async throws {
        await MainActor.run { authState = .signingIn("Opening Boosteroid QR validation…") }
        do {
            let prompt = try await client.syncQRCodeLogin()
            let callbackURL = try await authenticate(prompt.verificationURL, "https")
            if let comps = URLComponents(url: callbackURL, resolvingAgainstBaseURL: false),
               let token = comps.queryItems?.first(where: { $0.name == "token" || $0.name == "access_token" })?.value
            {
                let manual = BoosteroidSessionTokens(
                    accessToken: token,
                    refreshToken: nil,
                    userID: "boosteroid-user",
                    accountName: "Boosteroid Member",
                    subscriptionTier: "Ultra 4K",
                    expiresAt: Date().addingTimeInterval(86_400)
                )
                try await client.saveTokens(manual)
                tokens = manual
                await MainActor.run {
                    authState = .signedIn(accountName: manual.accountName, tier: manual.subscriptionTier)
                }
                return
            }
            try await completeDeviceCodeSignIn(prompt: prompt)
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

    public func startDeviceCodeSignIn() async throws -> DeviceCodePromptInfo {
        await MainActor.run { authState = .signingIn("Requesting Boosteroid QR code…") }
        return try await client.syncQRCodeLogin()
    }

    public func completeDeviceCodeSignIn(prompt: DeviceCodePromptInfo) async throws {
        do {
            let loaded = try await client.pollQRCodeLogin(prompt: prompt)
            try await client.saveTokens(loaded)
            tokens = loaded
            await MainActor.run {
                authState = .signedIn(accountName: loaded.accountName, tier: loaded.subscriptionTier)
            }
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

    public func signOut() async {
        await stopSession()
        await client.clearTokens()
        tokens = nil
        await MainActor.run { authState = .signedOut }
    }

    public func fetchCatalog(query: String?) async throws -> [CatalogItem] {
        guard let tokens else {
            throw ProviderError.notSignedIn(descriptor.displayName)
        }
        return try await client.fetchCatalog(query: query, accessToken: tokens.accessToken)
    }

    public func startSession(
        item: CatalogItem,
        quality: StreamQualityConfig,
        videoSink: any VideoFrameSink,
        inputSource: any InputEventSource
    ) async throws {
        guard let tokens else {
            throw ProviderError.notSignedIn(descriptor.displayName)
        }
        await stopSession()
        activeVideoSink = videoSink
        activeInputSource = inputSource

        await MainActor.run {
            sessionState = .allocating(status: "Allocating Boosteroid VM for \(item.title)…")
            StreamAudioCoordinator.shared.configureForStreaming(enableMicrophone: quality.enableMicrophone)
        }

        let appId = item.metadata["launchId"] ?? item.id
        let details = try await client.startStreamingSession(
            appId: appId,
            quality: quality,
            accessToken: tokens.accessToken
        )
        activeDetails = details

        await MainActor.run { sessionState = .connecting }
        let webRTC = BoosteroidWebRTCClient(details: details)
        signalingClient = webRTC
        webRTC.connectGatewaySocket()

        let iceServers = await webRTC.fetchIceServers()
        let config = LKRTCConfiguration()
        config.iceServers = iceServers
        config.sdpSemantics = .unifiedPlan
        config.continualGatheringPolicy = .gatherContinually

        let constraints = LKRTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
        guard let pc = Self.peerConnectionFactory.peerConnection(with: config, constraints: constraints, delegate: self) else {
            throw ProviderError.sessionFailed("Unable to allocate Boosteroid WebRTC peer connection.")
        }
        peerConnection = pc
        statsPoller.start(peerConnection: pc, sink: videoSink) { [weak self] metrics in
            self?.latestMetrics = metrics
        }

        let dcConfig = LKRTCDataChannelConfiguration()
        dcConfig.isOrdered = true
        if let dc = pc.dataChannel(forLabel: "ClientDataChannel", configuration: dcConfig) {
            inputChannel = dc
            dc.delegate = self
        }

        let offerConstraints = LKRTCMediaConstraints(
            mandatoryConstraints: ["OfferToReceiveVideo": "true", "OfferToReceiveAudio": "true"],
            optionalConstraints: nil
        )
        let offer: LKRTCSessionDescription = try await withCheckedThrowingContinuation { cont in
            pc.offer(for: offerConstraints) { sdp, err in
                if let err { cont.resume(throwing: err) }
                else if let sdp { cont.resume(returning: sdp) }
                else { cont.resume(throwing: ProviderError.sessionFailed("No WebRTC offer generated.")) }
            }
        }
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            pc.setLocalDescription(offer) { err in
                if let err { cont.resume(throwing: err) } else { cont.resume() }
            }
        }

        let answerSDP = try await webRTC.sendOfferAndGetAnswer(offerSDP: offer.sdp)
        let remoteDesc = LKRTCSessionDescription(type: .answer, sdp: answerSDP)
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            pc.setRemoteDescription(remoteDesc) { err in
                if let err { cont.resume(throwing: err) } else { cont.resume() }
            }
        }

        startRemoteICEPolling(webRTC: webRTC, peerConnection: pc)
    }

    public func stopSession() async {
        statsPoller.stop()
        icePollingTask?.cancel()
        icePollingTask = nil
        if let source = activeInputSource {
            if let g = inputTokenIDs.0 { source.removeGamepadHandler(g) }
            if let m = inputTokenIDs.1 { source.removeMouseHandler(m) }
            if let k = inputTokenIDs.2 { source.removeKeyboardHandler(k) }
        }
        inputTokenIDs = (nil, nil, nil)

        if let adapter = videoAdapter, let track = videoTrack {
            track.remove(adapter)
        }
        videoAdapter = nil
        videoTrack = nil
        inputChannel?.close()
        inputChannel = nil
        peerConnection?.close()
        peerConnection = nil

        await signalingClient?.hangup()
        signalingClient = nil

        if let details = activeDetails, let tokens {
            await client.dequeueSession(sessionId: details.sessionId, accessToken: tokens.accessToken)
        }
        activeDetails = nil
        activeVideoSink?.resetVideoSurface()
        await MainActor.run {
            StreamAudioCoordinator.shared.deactivate()
            sessionState = .ended
        }
    }

    private func startRemoteICEPolling(webRTC: BoosteroidWebRTCClient, peerConnection: LKRTCPeerConnection) {
        icePollingTask?.cancel()
        icePollingTask = Task { [weak peerConnection] in
            var seen = Set<String>()
            for _ in 0 ..< 20 {
                if Task.isCancelled { return }
                let candidates = await webRTC.fetchRemoteIceCandidates()
                for c in candidates where seen.insert(c.sdp).inserted {
                    try? await peerConnection?.add(c)
                }
                try? await Task.sleep(for: .milliseconds(750))
            }
        }
    }

    private func attachInputBridge() {
        guard let source = activeInputSource else { return }
        if let dc = inputChannel, dc.readyState == .open {
            _ = dc.sendData(LKRTCDataBuffer(data: BoosteroidInputCodec.encodeControllerConnected(id: 0, name: "PrismPlay Controller"), isBinary: false))
        }
        let gId = source.addGamepadHandler { [weak self] state in
            guard let dc = self?.inputChannel, dc.readyState == .open else { return }
            _ = dc.sendData(LKRTCDataBuffer(data: BoosteroidInputCodec.encodeGamepad(state), isBinary: false))
        }
        let mId = source.addMouseHandler { [weak self] event in
            guard let dc = self?.inputChannel, dc.readyState == .open else { return }
            _ = dc.sendData(LKRTCDataBuffer(data: BoosteroidInputCodec.encodeMouse(event), isBinary: false))
        }
        let kId = source.addKeyboardHandler { [weak self] event in
            guard let dc = self?.inputChannel, dc.readyState == .open else { return }
            _ = dc.sendData(LKRTCDataBuffer(data: BoosteroidInputCodec.encodeKeyboard(event), isBinary: false))
        }
        inputTokenIDs = (gId, mId, kId)
    }
}

extension BoosteroidProvider: LKRTCPeerConnectionDelegate, LKRTCDataChannelDelegate {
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
        boosteroidLog.info("Boosteroid ICE state: \(newState.rawValue)")
        if newState == .connected || newState == .completed {
            Task { @MainActor in sessionState = .streaming }
        }
    }

    public nonisolated func peerConnection(_ peerConnection: LKRTCPeerConnection, didChange newState: LKRTCIceGatheringState) {}

    public nonisolated func peerConnection(_ peerConnection: LKRTCPeerConnection, didGenerate candidate: LKRTCIceCandidate) {
        Task {
            await signalingClient?.addLocalIceCandidate(candidate)
        }
    }

    public nonisolated func peerConnection(_ peerConnection: LKRTCPeerConnection, didRemove candidates: [LKRTCIceCandidate]) {}

    public nonisolated func peerConnection(_ peerConnection: LKRTCPeerConnection, didOpen dataChannel: LKRTCDataChannel) {
        dataChannel.delegate = self
    }

    public nonisolated func dataChannelDidChangeState(_ dataChannel: LKRTCDataChannel) {
        if dataChannel.label == "ClientDataChannel", dataChannel.readyState == .open {
            attachInputBridge()
        }
    }

    public nonisolated func dataChannel(_ dataChannel: LKRTCDataChannel, didReceiveMessageWith buffer: LKRTCDataBuffer) {
        if let haptic = BoosteroidInputCodec.decodeHaptics(buffer.data) {
            activeInputSource?.triggerHaptics(haptic)
        }
    }
}
