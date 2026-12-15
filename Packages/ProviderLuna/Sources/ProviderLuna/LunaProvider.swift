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
        shortTag: "1080p–4K · 60Hz",
        subtitle: "Clean-room MIT LWA PKCE/Device-Code + WebRTC streaming",
        sfSymbolName: "waveform.path.ecg.rectangle",
        accentHex: 0x9146FF,
        maturity: .ready,
        supportsWebOAuth: true,
        supportsDeviceCodeAuth: true,
        supportsCatalog: true,
        supportsConsoleTargets: false,
        supportsHDR10Bit: false,
        supports120Hz: false,
        maxResolutionLabel: "4K 60Hz"
    )

    @MainActor public private(set) var authState: ProviderAuthState = .signedOut
    @MainActor public private(set) var sessionState: StreamSessionState = .idle
    @MainActor public private(set) var latestMetrics = StreamMetrics()

    private let client = LunaAuthAndClient()
    private var tokens: LunaSessionTokens?
    private var peerConnection: LKRTCPeerConnection?
    private var inputChannel: LKRTCDataChannel?
    private var signalingSocket: URLSessionWebSocketTask?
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
            await MainActor.run { authState = .error(error.localizedDescription) }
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
            await MainActor.run { authState = .error(error.localizedDescription) }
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
        let constraints = LKRTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
        guard let pc = Self.peerConnectionFactory.peerConnection(with: config, constraints: constraints, delegate: self) else {
            throw ProviderError.sessionFailed("Unable to allocate Luna WebRTC peer connection.")
        }
        peerConnection = pc

        let dcConfig = LKRTCDataChannelConfiguration()
        dcConfig.isOrdered = true
        if let dc = pc.dataChannel(forLabel: "input", configuration: dcConfig) {
            inputChannel = dc
            dc.delegate = self
        }

        let ws = URLSession.shared.webSocketTask(with: allocation.signalingURL)
        signalingSocket = ws
        ws.resume()
    }

    public func stopSession() async {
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
    public nonisolated func peerConnection(_ peerConnection: LKRTCPeerConnection, didGenerate candidate: LKRTCIceCandidate) {}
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
