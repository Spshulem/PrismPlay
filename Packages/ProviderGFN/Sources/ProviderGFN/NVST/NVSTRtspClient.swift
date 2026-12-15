import Foundation
import Network
import os.log
import PrismCore
import PrismMedia
import Synchronization

private nonisolated let nvstLog = Logger(subsystem: "org.prismplay", category: "NVSTRtsp")

/// Clean-room MIT GFN Direct NVST WebSocket-RTSP + UDP media/control client (`GET /rtsp` with `x-nv-sessionid`).
public final nonisolated class NVSTRtspClient: @unchecked Sendable {
    public let serverHost: String
    public let rtspPort: Int
    public let mediaPort: Int
    public let sessionId: String
    public let quality: StreamQualityConfig

    private let urlSession: URLSession
    private let depacketizer: NVSTVideoDepacketizer
    private let queue = DispatchQueue(label: "org.prismplay.nvst.transport", qos: .userInteractive)

    private var rtspSocket: URLSessionWebSocketTask?
    private var videoSocket: NWConnection?
    private var controlSocket: NWConnection?
    private let cseqCounter = Mutex<Int>(1)
    private let runningLock = Mutex(false)

    public init(
        serverHost: String,
        rtspPort: Int = 48010,
        mediaPort: Int = 47998,
        sessionId: String,
        quality: StreamQualityConfig,
        videoSink: any VideoFrameSink,
        urlSession: URLSession = .shared
    ) {
        self.serverHost = serverHost
        self.rtspPort = rtspPort
        self.mediaPort = mediaPort
        self.sessionId = sessionId
        self.quality = quality
        self.urlSession = urlSession
        let codec: DirectVideoCodec = switch quality.codec {
        case .av1: .av1
        case .h264: .h264
        case .auto, .hevcMain10: .hevc
        }
        self.depacketizer = NVSTVideoDepacketizer(codec: codec, sink: videoSink)
    }

    public static func makeRtspWebSocketRequest(serverHost: String, rtspPort: Int, sessionId: String) -> URLRequest? {
        guard let url = URL(string: "wss://\(serverHost):\(rtspPort)/rtsp") else { return nil }
        var req = URLRequest(url: url)
        req.setValue(sessionId, forHTTPHeaderField: "x-nv-sessionid")
        req.setValue("0", forHTTPHeaderField: "Content-Length")
        return req
    }

    public func start() async throws {
        guard let req = Self.makeRtspWebSocketRequest(
            serverHost: serverHost,
            rtspPort: rtspPort,
            sessionId: sessionId
        ) else {
            throw ProviderError.sessionFailed("Unable to build NVST RTSP endpoint for \(serverHost).")
        }

        let ws = urlSession.webSocketTask(with: req)
        rtspSocket = ws
        runningLock.withLock { $0 = true }
        ws.resume()

        // Drive clean-room RTSP control sequence: OPTIONS -> DESCRIBE -> SETUP -> ANNOUNCE -> PLAY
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
            try await ws.send(.string(frame))
            _ = try? await ws.receive()
        }

        let videoEndpoint = NWEndpoint.Port(rawValue: UInt16(mediaPort)) ?? 47998
        let udpVideo = NWConnection(host: NWEndpoint.Host(serverHost), port: videoEndpoint, using: .udp)
        videoSocket = udpVideo
        udpVideo.start(queue: queue)
        receiveUDPLoop(udpVideo)

        let udpControl = NWConnection(host: NWEndpoint.Host(serverHost), port: 47999, using: .udp)
        controlSocket = udpControl
        udpControl.start(queue: queue)
        nvstLog.info("NVST Direct RTSP/UDP started against \(self.serverHost):\(self.mediaPort)")
    }

    public func sendInputPacket(_ data: Data) {
        controlSocket?.send(content: data, completion: .idempotent)
    }

    public func stop() {
        runningLock.withLock { $0 = false }
        rtspSocket?.cancel(with: .normalClosure, reason: nil)
        rtspSocket = nil
        videoSocket?.cancel()
        videoSocket = nil
        controlSocket?.cancel()
        controlSocket = nil
        depacketizer.invalidate()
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
