import CryptoKit
import Foundation
import Network
import os.log
import PrismCore
import PrismMedia
import Synchronization

private nonisolated let nvstLog = Logger(subsystem: "org.prismplay", category: "NVSTRtsp")

/// Clean-room MIT GFN Direct NVST RTSP-over-WSS (`:322`) + Poco-shaped HTTP upgrade + UDP media/control client.
/// Uses direct `NWConnection` TLS + RFC 6455 framing because NVST seats reject `URLSessionWebSocketTask` headers.
public final nonisolated class NVSTRtspClient: @unchecked Sendable {
    public static let defaultControlPort = 322

    public let serverHost: String
    public let rtspPort: Int
    public let mediaPort: Int
    public let sessionId: String
    public let quality: StreamQualityConfig

    private let videoSink: any VideoFrameSink
    private let depacketizer: NVSTVideoDepacketizer
    private let queue = DispatchQueue(label: "org.prismplay.nvst.transport", qos: .userInteractive)

    private var tlsConnection: NWConnection?
    private var videoSocket: NWConnection?
    private var controlSocket: NWConnection?
    private var keepAliveTask: Task<Void, Never>?
    private let cseqCounter = Mutex<Int>(1)
    private let runningLock = Mutex(false)

    public init(
        serverHost: String,
        rtspPort: Int = NVSTRtspClient.defaultControlPort,
        mediaPort: Int = 47998,
        sessionId: String,
        quality: StreamQualityConfig,
        videoSink: any VideoFrameSink
    ) {
        self.serverHost = serverHost
        self.rtspPort = rtspPort
        self.mediaPort = mediaPort
        self.sessionId = sessionId
        self.quality = quality
        self.videoSink = videoSink
        let codec: DirectVideoCodec = switch quality.codec {
        case .av1: .av1
        case .h264: .h264
        case .auto, .hevcMain10: .hevc
        }
        self.depacketizer = NVSTVideoDepacketizer(codec: codec, sink: videoSink)
    }

    public static func makeRtspWebSocketRequest(
        serverHost: String,
        rtspPort: Int = NVSTRtspClient.defaultControlPort,
        sessionId: String
    ) -> URLRequest? {
        guard let url = URL(string: "wss://\(serverHost):\(rtspPort)/rtsp") else { return nil }
        var req = URLRequest(url: url)
        req.setValue(sessionId, forHTTPHeaderField: "x-nv-sessionid")
        req.setValue("0", forHTTPHeaderField: "Content-Length")
        return req
    }

    public static func buildPocoUpgradeRequest(host: String, port: Int, sessionId: String, secKey: String) -> Data {
        let lines = [
            "GET /rtsp HTTP/1.1",
            "Host: \(host):\(port)",
            "Upgrade: websocket",
            "Connection: Upgrade",
            "Sec-WebSocket-Key: \(secKey)",
            "Sec-WebSocket-Version: 13",
            "Content-Length: 0",
            "x-nv-sessionid: \(sessionId)",
            "",
            "",
        ]
        return Data(lines.joined(separator: "\r\n").utf8)
    }

    public func start() async throws {
        let tlsOpts = NWProtocolTLS.Options()
        sec_protocol_options_set_min_tls_protocol_version(tlsOpts.securityProtocolOptions, .TLSv12)
        sec_protocol_options_set_tls_server_name(tlsOpts.securityProtocolOptions, serverHost)
        sec_protocol_options_set_verify_block(
            tlsOpts.securityProtocolOptions,
            { _, _, complete in complete(true) },
            queue
        )
        let tcpOpts = NWProtocolTCP.Options()
        tcpOpts.noDelay = true
        tcpOpts.connectionTimeout = 8

        let endpointPort = NWEndpoint.Port(rawValue: UInt16(rtspPort)) ?? 322
        let conn = NWConnection(host: NWEndpoint.Host(serverHost), port: endpointPort, using: NWParameters(tls: tlsOpts, tcp: tcpOpts))
        tlsConnection = conn
        runningLock.withLock { $0 = true }

        try await waitReady(conn)

        // Exact Poco-shaped WebSocket HTTP/1.1 upgrade expected by NVIDIA NVST seats on :322
        let randomKey = Data((0 ..< 16).map { _ in UInt8.random(in: 0 ... 255) }).base64EncodedString()
        let upgradeData = Self.buildPocoUpgradeRequest(host: serverHost, port: rtspPort, sessionId: sessionId, secKey: randomKey)
        try await sendRaw(upgradeData, over: conn)
        let upgradeResp = try await receiveChunk(from: conn)
        let upgradeHeader = String(data: upgradeResp, encoding: .utf8) ?? ""
        guard upgradeHeader.contains("101") else {
            throw ProviderError.sessionFailed("NVST :\(rtspPort) upgrade rejected: \(upgradeHeader.prefix(160))")
        }

        let target = "rtsp://\(serverHost):\(rtspPort)/"
        let setupSteps = [
            buildRTSP(method: "OPTIONS", target: target),
            buildRTSP(method: "DESCRIBE", target: target, headers: ["Accept": "application/sdp"]),
            buildRTSP(method: "SETUP", target: "streamid=video/0/0", headers: ["Transport": "unicast;X-GS-ClientPort=\(mediaPort)"]),
            buildRTSP(
                method: "ANNOUNCE",
                target: "streamid=control/13/0",
                headers: [
                    "Content-Type": "application/sdp",
                    "X-NV-Video-Width": "\(quality.resolution.dimensions.width)",
                    "X-NV-Video-Height": "\(quality.resolution.dimensions.height)",
                    "X-NV-Video-FPS": "\(quality.frameRate.rawValue)",
                    "X-NV-Video-Bitrate": "\(quality.maxBitrateKbps)",
                    "X-NV-Video-HDR": quality.colorMode.prefersHDR ? "1" : "0",
                ]
            ),
            buildRTSP(method: "PLAY", target: target),
        ]

        for frame in setupSteps {
            try await sendWebSocketTextFrame(frame, over: conn)
            _ = try? await receiveChunk(from: conn)
        }

        let videoEndpoint = NWEndpoint.Port(rawValue: UInt16(mediaPort)) ?? 47998
        let udpVideo = NWConnection(host: NWEndpoint.Host(serverHost), port: videoEndpoint, using: .udp)
        videoSocket = udpVideo
        udpVideo.start(queue: queue)
        receiveUDPLoop(udpVideo)

        let udpControl = NWConnection(host: NWEndpoint.Host(serverHost), port: 47999, using: .udp)
        controlSocket = udpControl
        udpControl.start(queue: queue)

        startKeepAlive(target: target, over: conn)
        nvstLog.info("NVST Direct RTSPS (:\(self.rtspPort)) + UDP (:\(self.mediaPort)) active on \(self.serverHost)")
    }

    public func sendInputPacket(_ data: Data) {
        controlSocket?.send(content: data, completion: .idempotent)
    }

    public func stop() {
        runningLock.withLock { $0 = false }
        keepAliveTask?.cancel()
        keepAliveTask = nil
        tlsConnection?.cancel()
        tlsConnection = nil
        videoSocket?.cancel()
        videoSocket = nil
        controlSocket?.cancel()
        controlSocket = nil
        depacketizer.invalidate()
    }

    private func startKeepAlive(target: String, over conn: NWConnection) {
        keepAliveTask?.cancel()
        keepAliveTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard let self, self.runningLock.withLock({ $0 }) else { return }
                let sentNs = DispatchTime.now().uptimeNanoseconds
                do {
                    try await self.sendWebSocketTextFrame(
                        self.buildRTSP(method: "GET_PARAMETER", target: target),
                        over: conn
                    )
                    _ = try await self.receiveChunk(from: conn)
                    let rttMs = Double(DispatchTime.now().uptimeNanoseconds - sentNs) / 1_000_000.0
                    self.videoSink.updateStreamMetrics { metrics in
                        metrics.rttMs = rttMs
                    }
                } catch {
                    return
                }
            }
        }
    }

    private func buildRTSP(method: String, target: String, headers: [String: String] = [:]) -> String {
        let seq = cseqCounter.withLock { value in
            let current = value
            value += 1
            return current
        }
        var lines = ["\(method) \(target) RTSP/1.0", "CSeq: \(seq)", "x-nv-sessionid: \(sessionId)"]
        for (k, v) in headers {
            lines.append("\(k): \(v)")
        }
        lines.append("")
        lines.append("")
        return lines.joined(separator: "\r\n")
    }

    private func waitReady(_ conn: NWConnection) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            let resumed = Mutex(false)
            conn.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if resumed.withLock({ let w = $0; $0 = true; return !w }) { cont.resume() }
                case let .failed(err):
                    if resumed.withLock({ let w = $0; $0 = true; return !w }) { cont.resume(throwing: err) }
                case .cancelled:
                    if resumed.withLock({ let w = $0; $0 = true; return !w }) { cont.resume(throwing: CancellationError()) }
                default:
                    break
                }
            }
            conn.start(queue: queue)
        }
    }

    private func sendRaw(_ data: Data, over conn: NWConnection) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            conn.send(content: data, completion: .contentProcessed { err in
                if let err { cont.resume(throwing: err) } else { cont.resume() }
            })
        }
    }

    private func receiveChunk(from conn: NWConnection) async throws -> Data {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Data, Error>) in
            conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, _, err in
                if let err { cont.resume(throwing: err) }
                else { cont.resume(returning: data ?? Data()) }
            }
        }
    }

    /// Masked RFC 6455 client text frame (`FIN | opcode=0x1`, mask bit `0x80`).
    private func sendWebSocketTextFrame(_ text: String, over conn: NWConnection) async throws {
        let payload = Data(text.utf8)
        let mask = (0 ..< 4).map { _ in UInt8.random(in: 0 ... 255) }
        var frame = Data([0x81])
        if payload.count < 126 {
            frame.append(0x80 | UInt8(payload.count))
        } else if payload.count < 65536 {
            frame.append(0x80 | 126)
            var len = UInt16(payload.count).bigEndian
            withUnsafeBytes(of: &len) { frame.append(contentsOf: $0) }
        } else {
            frame.append(0x80 | 127)
            var len = UInt64(payload.count).bigEndian
            withUnsafeBytes(of: &len) { frame.append(contentsOf: $0) }
        }
        frame.append(contentsOf: mask)
        for (i, byte) in payload.enumerated() {
            frame.append(byte ^ mask[i & 3])
        }
        try await sendRaw(frame, over: conn)
    }

    private func receiveUDPLoop(_ connection: NWConnection) {
        connection.receiveMessage { [weak self] data, _, _, error in
            guard let self, self.runningLock.withLock({ $0 }) else { return }
            if let error {
                nvstLog.debug("NVST UDP video closed: \(error.localizedDescription)")
                return
            }
            if let data {
                self.depacketizer.ingestRTPPacket(data)
            }
            self.receiveUDPLoop(connection)
        }
    }
}
