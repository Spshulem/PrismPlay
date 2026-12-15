import Foundation
import Network
import os.log
import PrismCore
import PrismMedia
import Synchronization

private nonisolated let psStreamLog = Logger(subsystem: "org.prismplay", category: "PlayStationStream")

/// Clean-room MIT DualSense / DualShock HID controller wire codec & adaptive feedback decoder.
public enum PSRemoteInputCodec {
    public static func encodeControllerState(_ state: GamepadInputState) -> Data {
        var packet = Data(capacity: 24)
        packet.append(0x01) // Report ID
        packet.append(UInt8(state.controllerIndex & 0x03))
        var buttons = state.buttons.rawValue.littleEndian
        withUnsafeBytes(of: &buttons) { packet.append(contentsOf: $0) }
        packet.append(UInt8(min(max((state.leftStickX + 1.0) * 127.5, 0), 255)))
        packet.append(UInt8(min(max((1.0 - state.leftStickY) * 127.5, 0), 255)))
        packet.append(UInt8(min(max((state.rightStickX + 1.0) * 127.5, 0), 255)))
        packet.append(UInt8(min(max((1.0 - state.rightStickY) * 127.5, 0), 255)))
        packet.append(UInt8(min(max(state.leftTrigger * 255.0, 0), 255)))
        packet.append(UInt8(min(max(state.rightTrigger * 255.0, 0), 255)))
        packet.append(state.isSonyController ? 0x01 : 0x00)
        return packet
    }

    public static func decodeRumbleFeedback(_ data: Data) -> HapticCommand? {
        guard data.count >= 6, data[0] == 0x52 else { return nil }
        let left = Float(data[1]) / 255.0
        let right = Float(data[2]) / 255.0
        let lTrig = Float(data[3]) / 255.0
        let rTrig = Float(data[4]) / 255.0
        return HapticCommand(
            controllerIndex: Int(data[5] & 0x03),
            leftMotor: left,
            rightMotor: right,
            leftTrigger: lTrig,
            rightTrigger: rTrig
        )
    }
}

/// Clean-room MIT PlayStation Remote Play `/sce/rp/session` + UDP media transport feeding `PrismDirectVideoDecoder`.
public final nonisolated class PlayStationStreamTransport: @unchecked Sendable {
    private let hostAddress: String
    private let port: Int
    private let registKey: String
    private let quality: StreamQualityConfig
    private let decoder: PrismDirectVideoDecoder
    private let queue = DispatchQueue(label: "org.prismplay.playstation.stream", qos: .userInteractive)
    private var mediaConn: NWConnection?
    private let timestampCounter = Mutex<Int64>(0)

    public init(
        hostAddress: String,
        port: Int,
        registKey: String,
        quality: StreamQualityConfig,
        videoSink: any VideoFrameSink
    ) {
        self.hostAddress = hostAddress
        self.port = port
        self.registKey = registKey
        self.quality = quality
        let directCodec: DirectVideoCodec = (quality.codec == .h264) ? .h264 : .hevc
        self.decoder = PrismDirectVideoDecoder(codec: directCodec, sink: videoSink)
    }

    public func start(hapticsHandler: @escaping @Sendable (HapticCommand) -> Void) async throws {
        // Initiate clean-room `/sce/rp/session` HTTP control request over TCP port 9295
        guard let url = URL(string: "http://\(hostAddress):\(port)/sce/rp/session") else {
            throw ProviderError.sessionFailed("Invalid PS Remote Play session URL.")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 12
        request.setValue("RP-Ctrl", forHTTPHeaderField: "User-Agent")
        request.setValue(registKey, forHTTPHeaderField: "RP-RegistKey")
        request.setValue(quality.resolution.wireResolutionString, forHTTPHeaderField: "RP-Resolution")
        request.setValue("\(quality.frameRate.rawValue)", forHTTPHeaderField: "RP-FPS")
        request.setValue(quality.colorMode.prefersHDR ? "1" : "0", forHTTPHeaderField: "RP-HDR")

        let (_, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, http.statusCode >= 400 {
            throw ProviderError.sessionFailed("Console refused Remote Play session (HTTP \(http.statusCode)).")
        }

        let udp = NWConnection(host: NWEndpoint.Host(hostAddress), port: 9296, using: .udp)
        mediaConn = udp
        udp.start(queue: queue)
        receiveLoop(udp, hapticsHandler: hapticsHandler)
    }

    public func sendControllerReport(_ state: GamepadInputState) {
        mediaConn?.send(content: PSRemoteInputCodec.encodeControllerState(state), completion: .idempotent)
    }

    public func stop() {
        mediaConn?.cancel()
        mediaConn = nil
        decoder.invalidate()
    }

    private func receiveLoop(_ connection: NWConnection, hapticsHandler: @escaping @Sendable (HapticCommand) -> Void) {
        connection.receiveMessage { [weak self] data, _, _, error in
            guard let self else { return }
            if let error {
                psStreamLog.debug("PlayStation UDP transport closed: \(error.localizedDescription)")
                return
            }
            if let data, !data.isEmpty {
                if let haptic = PSRemoteInputCodec.decodeRumbleFeedback(data) {
                    hapticsHandler(haptic)
                } else {
                    let ts = self.timestampCounter.withLock { v in
                        v += 16_666_667
                        return v
                    }
                    self.decoder.decodeAccessUnit(data, timestampNs: ts)
                }
            }
            self.receiveLoop(connection, hapticsHandler: hapticsHandler)
        }
    }
}
