import Foundation
@preconcurrency import LiveKitWebRTC
import Observation
import os.log
import PrismCore
import PrismMedia

private nonisolated let xboxLog = Logger(subsystem: "org.prismplay", category: "XboxProvider")

@Observable
public final class XboxProvider: NSObject, StreamingProvider, @unchecked Sendable {
    public let descriptor: ProviderDescriptor

    @MainActor public private(set) var authState: ProviderAuthState = .signedOut
    @MainActor public private(set) var sessionState: StreamSessionState = .idle
    @MainActor public private(set) var latestMetrics = StreamMetrics()

    private let isRemotePlay: Bool
    private let authClient: XboxAuthClient
    private let gssvClient = XboxGSSVClient()
    private let statsPoller = PrismRTCStatsPoller()

    private var activeSessionURL: URL?
    private var activeContext: XboxStreamingSessionContext?
    private var peerConnection: LKRTCPeerConnection?
    private var dataChannels: [String: LKRTCDataChannel] = [:]
    private var localCandidates: [(candidate: String, sdpMid: String, sdpMLineIndex: Int32)] = []
    private var videoAdapter: PrismRTCVideoRendererAdapter?
    private var videoTrack: LKRTCVideoTrack?
    private var gamepadHandlerID: UUID?
    private weak var activeInputSource: (any InputEventSource)?
    private weak var activeVideoSink: (any VideoFrameSink)?
    private var inputSequence: UInt32 = 1
    private var keepAliveTask: Task<Void, Never>?

    private static let peerConnectionFactory: LKRTCPeerConnectionFactory = {
        LKRTCInitializeSSL()
        return LKRTCPeerConnectionFactory(
            encoderFactory: LKRTCDefaultVideoEncoderFactory(),
            decoderFactory: PrismVideoDecoderFactory()
        )
    }()

    public init(mode: ProviderID, authClient: XboxAuthClient = .shared) {
        self.isRemotePlay = (mode == .xboxRemote)
        self.authClient = authClient
        if mode == .xboxRemote {
            self.descriptor = ProviderDescriptor(
                id: .xboxRemote,
                displayName: "Xbox Remote Play",
                shortTag: "Your Xbox",
                subtitle: "Stream games directly from your Xbox Series X|S or Xbox One",
                sfSymbolName: "tv.and.mediabox",
                accentHex: 0x107C10,
                maturity: .ready,
                supportsDeviceCodeAuth: true,
                supportsCatalog: true,
                supportsConsoleTargets: true,
                supportsHDR10Bit: false,
                supports120Hz: false,
                maxResolutionLabel: "1080p 60Hz"
            )
        } else {
            self.descriptor = ProviderDescriptor(
                id: .xboxCloud,
                displayName: "Xbox Cloud Gaming",
                shortTag: "Game Pass",
                subtitle: "Play Xbox Game Pass games instantly from the cloud",
                sfSymbolName: "gamecontroller.fill",
                accentHex: 0x107C10,
                maturity: .ready,
                supportsDeviceCodeAuth: true,
                supportsCatalog: true,
                supportsConsoleTargets: false,
                supportsHDR10Bit: false,
                supports120Hz: false,
                maxResolutionLabel: "1080p 60Hz"
            )
        }
        super.init()
    }

    public func restoreSession() async {
        if let saved = await authClient.loadSavedAccount() {
            await MainActor.run {
                authState = .signedIn(accountName: saved.gamertag, tier: isRemotePlay ? "Console" : "Cloud")
            }
        }
    }

    public func exportSavedAccount() async -> XboxStoredAccount? {
        await authClient.loadSavedAccount()
    }

    public func importSavedAccount(_ account: XboxStoredAccount) async throws {
        try await authClient.saveAccount(account)
        await MainActor.run {
            authState = .signedIn(accountName: account.gamertag, tier: isRemotePlay ? "Console" : "Cloud")
        }
    }

    public func signInInteractive(authenticate: @escaping InteractiveAuthCallback) async throws {
        throw ProviderError.unsupportedAction("Use Device Code sign-in for Microsoft Xbox accounts.")
    }

    public func startDeviceCodeSignIn() async throws -> DeviceCodePromptInfo {
        await MainActor.run { authState = .signingIn("Requesting Microsoft login code…") }
        return try await authClient.startDeviceCodeSignIn(for: descriptor.id)
    }

    public func completeDeviceCodeSignIn(prompt: DeviceCodePromptInfo) async throws {
        do {
            let account = try await authClient.completeDeviceCodeSignIn(promptID: prompt.id)
            await MainActor.run {
                authState = .signedIn(accountName: account.gamertag, tier: isRemotePlay ? "Console" : "Cloud")
            }
        } catch {
            await MainActor.run { authState = .error(error.localizedDescription) }
            throw error
        }
    }

    public func signOut() async {
        await stopSession()
        await authClient.signOut()
        await MainActor.run { authState = .signedOut }
    }

    public func fetchCatalog(query: String?) async throws -> [CatalogItem] {
        let context = try await authClient.streamingContext(for: isRemotePlay ? .home : .cloud)
        if isRemotePlay {
            return try await gssvClient.fetchConsoles(context: context)
        } else {
            return try await gssvClient.fetchCloudCatalog(context: context, query: query)
        }
    }

    public func startSession(
        item: CatalogItem,
        quality: StreamQualityConfig,
        videoSink: any VideoFrameSink,
        inputSource: any InputEventSource
    ) async throws {
        await stopSession()
        activeVideoSink = videoSink
        activeInputSource = inputSource

        await MainActor.run { sessionState = .authenticating }
        let context = try await authClient.streamingContext(for: isRemotePlay ? .home : .cloud)
        activeContext = context

        await MainActor.run { sessionState = .allocating(status: isRemotePlay ? "Waking console…" : "Starting cloud session…") }
        let sessionURL = try await gssvClient.startSession(
            context: context,
            kind: isRemotePlay ? "home" : "cloud",
            titleId: isRemotePlay ? nil : item.id,
            consoleId: isRemotePlay ? item.id : nil
        )
        activeSessionURL = sessionURL

        try await gssvClient.waitUntilProvisioned(
            sessionURL: sessionURL,
            context: context,
            transferToken: { [authClient] in try await authClient.transferToken() }
        )

        await MainActor.run {
            sessionState = .connecting
            StreamAudioCoordinator.shared.configureForStreaming(enableMicrophone: quality.enableMicrophone)
        }

        try await connectWebRTC(sessionURL: sessionURL, context: context, maxBitrateKbps: quality.maxBitrateKbps)
    }

    public func stopSession() async {
        statsPoller.stop()
        keepAliveTask?.cancel()
        keepAliveTask = nil
        if let src = activeInputSource, let id = gamepadHandlerID {
            src.removeGamepadHandler(id)
        }
        gamepadHandlerID = nil
        if let adapter = videoAdapter {
            videoTrack?.remove(adapter)
        }
        videoAdapter = nil
        videoTrack = nil
        for ch in dataChannels.values { ch.close() }
        dataChannels.removeAll()
        peerConnection?.close()
        peerConnection = nil
        localCandidates.removeAll()

        if let url = activeSessionURL, let ctx = activeContext {
            await gssvClient.stopSession(sessionURL: url, context: ctx)
        }
        activeSessionURL = nil
        activeContext = nil
        activeVideoSink?.resetVideoSurface()
        await MainActor.run {
            StreamAudioCoordinator.shared.deactivate()
            sessionState = .ended
        }
    }

    private func connectWebRTC(sessionURL: URL, context: XboxStreamingSessionContext, maxBitrateKbps: Int) async throws {
        let config = LKRTCConfiguration()
        config.sdpSemantics = .unifiedPlan
        config.bundlePolicy = .maxBundle
        config.rtcpMuxPolicy = .require
        config.continualGatheringPolicy = .gatherOnce
        config.audioJitterBufferFastAccelerate = true
        config.iceServers = [LKRTCIceServer(urlStrings: ["stun:stun.l.google.com:19302"])]

        let constraints = LKRTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
        guard let pc = Self.peerConnectionFactory.peerConnection(with: config, constraints: constraints, delegate: self) else {
            throw ProviderError.sessionFailed("Unable to create WebRTC peer connection.")
        }
        peerConnection = pc
        if let sink = activeVideoSink {
            statsPoller.start(peerConnection: pc, sink: sink) { [weak self] metrics in
                self?.latestMetrics = metrics
            }
        }

        let audioInit = LKRTCRtpTransceiverInit()
        audioInit.direction = .sendRecv
        pc.addTransceiver(of: .audio, init: audioInit)

        let videoInit = LKRTCRtpTransceiverInit()
        videoInit.direction = .recvOnly
        pc.addTransceiver(of: .video, init: videoInit)

        let labels: [(String, String)] = [
            ("input", "1.0"),
            ("control", "controlV1"),
            ("message", "messageV1"),
            ("chat", "chatV1"),
        ]
        for (label, proto) in labels {
            let dcCfg = LKRTCDataChannelConfiguration()
            dcCfg.isOrdered = true
            dcCfg.protocol = proto
            if let dc = pc.dataChannel(forLabel: label, configuration: dcCfg) {
                dc.delegate = self
                dataChannels[label] = dc
            }
        }

        let offerConstraints = LKRTCMediaConstraints(
            mandatoryConstraints: ["OfferToReceiveVideo": "true", "OfferToReceiveAudio": "true"],
            optionalConstraints: nil
        )
        let offer: LKRTCSessionDescription = try await withCheckedThrowingContinuation { cont in
            pc.offer(for: offerConstraints) { desc, err in
                if let err { cont.resume(throwing: err) }
                else if let desc { cont.resume(returning: desc) }
                else { cont.resume(throwing: ProviderError.sessionFailed("No SDP offer created.")) }
            }
        }

        let mungedOfferSDP = mungeXboxOfferSDP(offer.sdp, maxBitrateKbps: maxBitrateKbps)
        let localDesc = LKRTCSessionDescription(type: .offer, sdp: mungedOfferSDP)
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            pc.setLocalDescription(localDesc) { err in
                if let err { cont.resume(throwing: err) } else { cont.resume() }
            }
        }

        let answerSDP = try await gssvClient.exchangeSDP(sessionURL: sessionURL, offerSDP: mungedOfferSDP, context: context)
        let remoteDesc = LKRTCSessionDescription(type: .answer, sdp: answerSDP)
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            pc.setRemoteDescription(remoteDesc) { err in
                if let err { cont.resume(throwing: err) } else { cont.resume() }
            }
        }

        try? await Task.sleep(for: .milliseconds(300))
        let remoteICE = try await gssvClient.exchangeICE(
            sessionURL: sessionURL,
            localCandidates: localCandidates,
            context: context
        )
        for c in remoteICE {
            let ice = LKRTCIceCandidate(sdp: c.candidate, sdpMLineIndex: c.sdpMLineIndex, sdpMid: c.sdpMid)
            try? await pc.add(ice)
        }

        keepAliveTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(15))
                guard let self, !Task.isCancelled, let url = self.activeSessionURL, let ctx = self.activeContext else { continue }
                await self.gssvClient.sendKeepAlive(sessionURL: url, context: ctx)
            }
        }
    }

    private func attachGamepadBridge() {
        guard let src = activeInputSource, gamepadHandlerID == nil else { return }
        if let control = dataChannels["control"], control.readyState == .open {
            _ = control.sendData(LKRTCDataBuffer(data: XboxInputCodec.controlAuthorizationJSON(), isBinary: false))
            _ = control.sendData(LKRTCDataBuffer(data: XboxInputCodec.gamepadChangedJSON(index: 0, isAdded: true), isBinary: false))
        }
        gamepadHandlerID = src.addGamepadHandler { [weak self] state in
            guard let self, let dc = self.dataChannels["input"], dc.readyState == .open else { return }
            self.inputSequence &+= 1
            let pkt = XboxInputCodec.encodeGamepadReport(
                state,
                sequence: self.inputSequence,
                timestampMs: Date().timeIntervalSince1970 * 1000.0
            )
            _ = dc.sendData(LKRTCDataBuffer(data: pkt, isBinary: true))
        }
    }

    private func mungeXboxOfferSDP(_ sdp: String, maxBitrateKbps: Int) -> String {
        let sep = sdp.contains("\r\n") ? "\r\n" : "\n"
        var lines = sdp.components(separatedBy: sep)
        var opusPTs = Set<String>()
        for line in lines where line.hasPrefix("a=rtpmap:") && line.lowercased().contains(" opus/") {
            if let pt = line.dropFirst("a=rtpmap:".count).split(separator: " ").first {
                opusPTs.insert(String(pt))
            }
        }
        for i in lines.indices {
            if lines[i].hasPrefix("a=fmtp:") {
                let rest = lines[i].dropFirst("a=fmtp:".count)
                if let sp = rest.firstIndex(of: " "), opusPTs.contains(String(rest[..<sp])), !lines[i].contains("stereo=1") {
                    lines[i] += ";stereo=1;minptime=10;useinbandfec=1"
                }
            }
        }
        if let vIdx = lines.firstIndex(where: { $0.hasPrefix("m=video") }) {
            let nextIdx = vIdx + 1
            if nextIdx < lines.count, !lines[nextIdx].hasPrefix("b=") {
                lines.insert("b=AS:\(maxBitrateKbps)", at: nextIdx)
            }
        }
        return lines.joined(separator: sep)
    }
}

extension XboxProvider: LKRTCPeerConnectionDelegate, LKRTCDataChannelDelegate {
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
        xboxLog.info("Xbox ICE state: \(newState.rawValue)")
        if newState == .connected || newState == .completed {
            Task { @MainActor in sessionState = .streaming }
        }
    }

    public nonisolated func peerConnection(_ peerConnection: LKRTCPeerConnection, didChange newState: LKRTCIceGatheringState) {}

    public nonisolated func peerConnection(_ peerConnection: LKRTCPeerConnection, didGenerate candidate: LKRTCIceCandidate) {
        localCandidates.append((candidate.sdp, candidate.sdpMid ?? "0", candidate.sdpMLineIndex))
    }

    public nonisolated func peerConnection(_ peerConnection: LKRTCPeerConnection, didRemove candidates: [LKRTCIceCandidate]) {}

    public nonisolated func peerConnection(_ peerConnection: LKRTCPeerConnection, didOpen dataChannel: LKRTCDataChannel) {
        dataChannel.delegate = self
        dataChannels[dataChannel.label] = dataChannel
    }

    public nonisolated func dataChannelDidChangeState(_ dataChannel: LKRTCDataChannel) {
        if dataChannel.readyState == .open, (dataChannel.label == "input" || dataChannel.label == "control") {
            attachGamepadBridge()
        }
    }

    public nonisolated func dataChannel(_ dataChannel: LKRTCDataChannel, didReceiveMessageWith buffer: LKRTCDataBuffer) {
        if dataChannel.label == "input", let rumble = XboxInputCodec.decodeVibrationPacket(buffer.data) {
            activeInputSource?.triggerHaptics(rumble)
        }
    }
}
