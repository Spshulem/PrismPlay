import Foundation
@preconcurrency import LiveKitWebRTC
import Observation
import os.log
import PrismCore
import PrismMedia

private nonisolated let lunaLog = Logger(subsystem: "org.prismplay", category: "LunaProvider")

@Observable
public final class LunaProvider: NSObject, StreamingProvider, @unchecked Sendable {
    public let descriptor = ProviderDescriptor(
        id: .amazonLuna,
        displayName: "Cloud Library (Luna)",
        shortTag: "1080p · 60Hz",
        subtitle: "Stream Amazon Luna & Prime Gaming directly in PrismPlay's full-screen Web Portal",
        sfSymbolName: "waveform.path.ecg.rectangle",
        accentHex: 0x9146FF,
        maturity: .ready,
        supportsWebOAuth: false,
        supportsDeviceCodeAuth: false,
        supportsCatalog: false,
        supportsConsoleTargets: false,
        supportsHDR10Bit: false,
        supports120Hz: false,
        maxResolutionLabel: "Web Portal"
    )

    @MainActor public private(set) var authState: ProviderAuthState = .signedOut
    @MainActor public private(set) var sessionState: StreamSessionState = .idle
    @MainActor public private(set) var latestMetrics = StreamMetrics()

    private let client = LunaAuthAndClient()
    private let statsPoller = PrismRTCStatsPoller()
    private var tokens: LunaSessionTokens?
    private var peerConnection: LKRTCPeerConnection?
    private var inputChannel: LKRTCDataChannel?
    private var signalingSocket: URLSessionWebSocketTask?
    private var receiveTask: Task<Void, Never>?
    private var videoAdapter: PrismRTCVideoRendererAdapter?
    private var videoTrack: LKRTCVideoTrack?
    private var inputTokenIDs: (UUID?, UUID?, UUID?) = (nil, nil, nil)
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
                authState = .signedIn(accountName: saved.accountName, tier: "Prime / Luna+")
            }
        }
    }

    public func signInInteractive(authenticate: @escaping InteractiveAuthCallback) async throws {
        await MainActor.run { authState = .signingIn("Opening Amazon LWA sign-in…") }
        let pkce = LunaAuthAndClient.makePKCEPair()
        guard let url = LunaAuthAndClient.buildAuthorizeURL(codeChallenge: pkce.challenge) else {
            throw ProviderError.sessionFailed("Unable to build Amazon authorize URL.")
        }
        do {
            let callbackURL = try await authenticate(url, "prismplay")
            guard let comps = URLComponents(url: callbackURL, resolvingAgainstBaseURL: false),
                  let code = comps.queryItems?.first(where: { $0.name == "code" })?.value
            else {
                throw ProviderError.sessionFailed("Authorization code missing from Amazon callback.")
            }
            let newTokens = try await client.exchangeCode(code, verifier: pkce.verifier)
            try await client.saveTokens(newTokens)
            tokens = newTokens
            await MainActor.run {
                authState = .signedIn(accountName: newTokens.accountName, tier: "Prime / Luna+")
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

    public func startDeviceCodeSignIn() async throws -> DeviceCodePromptInfo {
        await MainActor.run { authState = .signingIn("Requesting Amazon activation code…") }
        return try await client.startDeviceCodeAuthorization()
    }

    public func completeDeviceCodeSignIn(prompt: DeviceCodePromptInfo) async throws {
        do {
            let newTokens = try await client.pollDeviceCode(prompt: prompt)
            try await client.saveTokens(newTokens)
            tokens = newTokens
            await MainActor.run {
                authState = .signedIn(accountName: newTokens.accountName, tier: "Prime / Luna+")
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
            sessionState = .allocating(status: "Allocating Amazon Luna instance for \(item.title)…")
            StreamAudioCoordinator.shared.configureForStreaming(enableMicrophone: quality.enableMicrophone)
        }

        let launchId = item.metadata["launchId"] ?? item.id
        let allocation = try await client.allocateSession(
            gameId: launchId,
            quality: quality,
            accessToken: tokens.accessToken
        )

        await MainActor.run { sessionState = .connecting }
        let config = LKRTCConfiguration()
        config.iceServers = [LKRTCIceServer(urlStrings: allocation.iceURLs)]
        config.sdpSemantics = .unifiedPlan
        config.continualGatheringPolicy = .gatherContinually

        let constraints = LKRTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
        guard let pc = Self.peerConnectionFactory.peerConnection(with: config, constraints: constraints, delegate: self) else {
            throw ProviderError.sessionFailed("Unable to allocate Luna WebRTC peer connection.")
        }
        peerConnection = pc
        statsPoller.start(peerConnection: pc, sink: videoSink) { [weak self] metrics in
            self?.latestMetrics = metrics
        }

        let dcConfig = LKRTCDataChannelConfiguration()
        dcConfig.isOrdered = true
        if let dc = pc.dataChannel(forLabel: "input", configuration: dcConfig) {
            inputChannel = dc
            dc.delegate = self
        }

        let ws = URLSession.shared.webSocketTask(with: allocation.signalingURL)
        signalingSocket = ws
        ws.resume()
        startSignalingReceiveLoop(ws: ws, peerConnection: pc)

        let offerConstraints = LKRTCMediaConstraints(
            mandatoryConstraints: ["OfferToReceiveVideo": "true", "OfferToReceiveAudio": "true"],
            optionalConstraints: nil
        )
        let offer: LKRTCSessionDescription = try await withCheckedThrowingContinuation { cont in
            pc.offer(for: offerConstraints) { sdp, err in
                if let err { cont.resume(throwing: err) }
                else if let sdp { cont.resume(returning: sdp) }
                else { cont.resume(throwing: ProviderError.sessionFailed("No Luna WebRTC offer generated.")) }
            }
        }
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            pc.setLocalDescription(offer) { err in
                if let err { cont.resume(throwing: err) } else { cont.resume() }
            }
        }

        if let offerData = try? JSONSerialization.data(withJSONObject: [
            "type": "offer",
            "sessionId": allocation.sessionId,
            "sdp": offer.sdp,
        ]), let text = String(data: offerData, encoding: .utf8) {
            try? await ws.send(.string(text))
        }
    }

    public func stopSession() async {
        statsPoller.stop()
        receiveTask?.cancel()
        receiveTask = nil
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
        signalingSocket?.cancel(with: .normalClosure, reason: nil)
        signalingSocket = nil
        activeVideoSink?.resetVideoSurface()
        await MainActor.run {
            StreamAudioCoordinator.shared.deactivate()
            sessionState = .ended
        }
    }

    private func startSignalingReceiveLoop(ws: URLSessionWebSocketTask, peerConnection: LKRTCPeerConnection) {
        receiveTask?.cancel()
        receiveTask = Task { [weak self, weak peerConnection] in
            while !Task.isCancelled {
                do {
                    let message = try await ws.receive()
                    guard !Task.isCancelled, let pc = peerConnection else { return }
                    let rawData: Data? = switch message {
                    case let .string(text): Data(text.utf8)
                    case let .data(data): data
                    @unknown default: nil
                    }
                    guard let rawData,
                          let json = try? JSONSerialization.jsonObject(with: rawData) as? [String: Any]
                    else { continue }

                    let kind = json["type"] as? String
                    if kind == "answer", let sdp = json["sdp"] as? String {
                        let remoteDesc = LKRTCSessionDescription(type: .answer, sdp: sdp)
                        try? await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                            pc.setRemoteDescription(remoteDesc) { err in
                                if let err { cont.resume(throwing: err) } else { cont.resume() }
                            }
                        }
                    } else if (kind == "iceCandidate" || json["candidate"] != nil),
                              let cand = json["candidate"] as? String
                    {
                        let mid = json["sdpMid"] as? String
                        let idx = (json["sdpMLineIndex"] as? Int32) ?? 0
                        try? await pc.add(LKRTCIceCandidate(sdp: cand, sdpMLineIndex: idx, sdpMid: mid))
                    } else if kind == "error", let msg = json["message"] as? String {
                        await MainActor.run {
                            self?.sessionState = .failed(msg)
                        }
                        return
                    }
                } catch {
                    return
                }
            }
        }
    }

    private func attachInputBridge() {
        guard let source = activeInputSource else { return }
        let g = source.addGamepadHandler { [weak self] state in
            guard let dc = self?.inputChannel, dc.readyState == .open else { return }
            _ = dc.sendData(LKRTCDataBuffer(data: LunaInputCodec.encodeGamepad(state), isBinary: false))
        }
        let m = source.addMouseHandler { [weak self] ev in
            guard let dc = self?.inputChannel, dc.readyState == .open else { return }
            _ = dc.sendData(LKRTCDataBuffer(data: LunaInputCodec.encodeMouse(ev), isBinary: false))
        }
        let k = source.addKeyboardHandler { [weak self] ev in
            guard let dc = self?.inputChannel, dc.readyState == .open else { return }
            _ = dc.sendData(LKRTCDataBuffer(data: LunaInputCodec.encodeKeyboard(ev), isBinary: false))
        }
        inputTokenIDs = (g, m, k)
    }
}

extension LunaProvider: LKRTCPeerConnectionDelegate, LKRTCDataChannelDelegate {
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
        lunaLog.info("Luna ICE state: \(newState.rawValue)")
        if newState == .connected || newState == .completed {
            Task { @MainActor in sessionState = .streaming }
        }
    }

    public nonisolated func peerConnection(_ peerConnection: LKRTCPeerConnection, didChange newState: LKRTCIceGatheringState) {}

    public nonisolated func peerConnection(_ peerConnection: LKRTCPeerConnection, didGenerate candidate: LKRTCIceCandidate) {
        guard let ws = signalingSocket,
              let data = try? JSONSerialization.data(withJSONObject: [
                  "type": "iceCandidate",
                  "candidate": candidate.sdp,
                  "sdpMid": candidate.sdpMid ?? "0",
                  "sdpMLineIndex": candidate.sdpMLineIndex,
              ]),
              let text = String(data: data, encoding: .utf8)
        else { return }
        Task {
            try? await ws.send(.string(text))
        }
    }

    public nonisolated func peerConnection(_ peerConnection: LKRTCPeerConnection, didRemove candidates: [LKRTCIceCandidate]) {}

    public nonisolated func peerConnection(_ peerConnection: LKRTCPeerConnection, didOpen dataChannel: LKRTCDataChannel) {
        dataChannel.delegate = self
    }

    public nonisolated func dataChannelDidChangeState(_ dataChannel: LKRTCDataChannel) {
        if dataChannel.readyState == .open {
            attachInputBridge()
        }
    }

    public nonisolated func dataChannel(_ dataChannel: LKRTCDataChannel, didReceiveMessageWith buffer: LKRTCDataBuffer) {}
}
