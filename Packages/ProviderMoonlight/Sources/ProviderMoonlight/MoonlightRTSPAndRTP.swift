import CommonCrypto
import Foundation
import Network
import os.log
import PrismCore
import PrismMedia
import Synchronization

private nonisolated let moonlightTransportLog = Logger(subsystem: "org.prismplay", category: "MoonlightTransport")

/// Clean-room MIT binary serializer for Moonlight UDP ENet input packets.
public enum MoonlightInputPacket {
    public static func encodeGamepad(_ state: GamepadInputState) -> Data {
        var packet = Data(capacity: 22)
        // Type 0x0C (Multi-controller), length 18
        appendLE(UInt16(0x000C), to: &packet)
        appendLE(UInt16(18), to: &packet)
        appendLE(UInt16(state.controllerIndex), to: &packet)
        appendLE(UInt16(0x000F), to: &packet) // Active controller mask
        appendLE(state.buttons.rawValue, to: &packet)
        packet.append(UInt8(min(max(state.leftTrigger * 255.0, 0), 255)))
        packet.append(UInt8(min(max(state.rightTrigger * 255.0, 0), 255)))
        appendLE(Int16(clamping: Int(state.leftStickX * 32767.0)), to: &packet)
        appendLE(Int16(clamping: Int(state.leftStickY * 32767.0)), to: &packet)
        appendLE(Int16(clamping: Int(state.rightStickX * 32767.0)), to: &packet)
        appendLE(Int16(clamping: Int(state.rightStickY * 32767.0)), to: &packet)
        return packet
    }

    public static func encodeMouse(_ event: MouseInputEvent) -> Data {
        var packet = Data(capacity: 12)
        switch event {
        case let .relativeMove(dx, dy):
            appendLE(UInt16(0x0007), to: &packet)
            appendLE(Int16(dx), to: &packet)
            appendLE(Int16(dy), to: &packet)
        case let .button(index, isDown):
            appendLE(UInt16(0x0008), to: &packet)
            packet.append(isDown ? 0x01 : 0x02)
            packet.append(index &+ 1)
        case let .wheel(deltaY):
            appendLE(UInt16(0x000A), to: &packet)
            appendLE(Int16(deltaY), to: &packet)
        }
        return packet
    }

    public static func encodeKeyboard(_ event: KeyboardInputEvent) -> Data {
        var packet = Data(capacity: 8)
        appendLE(UInt16(event.isDown ? 0x0003 : 0x0004), to: &packet)
        appendLE(event.hidUsageCode, to: &packet)
        var mods: UInt8 = 0
        if event.shift { mods |= 0x01 }
        if event.control { mods |= 0x02 }
        if event.alt { mods |= 0x04 }
        if event.command { mods |= 0x08 }
        packet.append(mods)
        return packet
    }

    private static func appendLE<T: FixedWidthInteger>(_ value: T, to data: inout Data) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }
}

/// Clean-room MIT Moonlight RTP/UDP + RTSP streaming transport into `PrismDirectVideoDecoder`.
public final nonisolated class MoonlightStreamTransport: @unchecked Sendable {
    private let host: String
    private let rtspURL: URL
    private let quality: StreamQualityConfig
    private let decoder: PrismDirectVideoDecoder
    private let aesKey: Data

    private let queue = DispatchQueue(label: "org.prismplay.moonlight.stream", qos: .userInteractive)
    private var rtspConnection: NWConnection?
    private var videoConnection: NWConnection?
    private var inputConnection: NWConnection?
    private let frameLock = Mutex<FrameAssembler>(FrameAssembler())

    private struct FrameAssembler: Sendable {
        var currentFrameIndex: UInt32 = 0
        var buffer = Data()
    }

    public init(
        host: String,
        rtspURL: URL,
        aesKey: Data,
        quality: StreamQualityConfig,
        videoSink: any VideoFrameSink
    ) {
        self.host = host
        self.rtspURL = rtspURL
        self.aesKey = aesKey
        self.quality = quality
        let directCodec: DirectVideoCodec = switch quality.codec {
        case .av1: .av1
        case .h264: .h264
        case .auto, .hevcMain10: .hevc
        }
        self.decoder = PrismDirectVideoDecoder(codec: directCodec, sink: videoSink)
    }

    public func start() async throws {
        let rtspPort = NWEndpoint.Port(rawValue: UInt16(rtspURL.port ?? 48010)) ?? 48010
        let endpointHost = NWEndpoint.Host(host)

        let rtspConn = NWConnection(host: endpointHost, port: rtspPort, using: .tcp)
        rtspConnection = rtspConn
        try await waitReady(rtspConn)

        // Minimal clean-room RTSP control sequence
        let target = rtspURL.absoluteString
        let requests = [
            "OPTIONS \(target) RTSP/1.0\r\nCSeq: 1\r\n\r\n",
            "DESCRIBE \(target) RTSP/1.0\r\nCSeq: 2\r\nAccept: application/sdp\r\n\r\n",
            "SETUP streamid=video/0/0 RTSP/1.0\r\nCSeq: 3\r\nTransport: unicast;X-GS-ClientPort=47998\r\n\r\n",
            "ANNOUNCE streamid=control/13/0 RTSP/1.0\r\nCSeq: 4\r\nContent-Type: application/sdp\r\nX-Prism-FPS: \(quality.frameRate.rawValue)\r\nX-Prism-Bitrate: \(quality.maxBitrateKbps)\r\n\r\n",
            "PLAY / RTSP/1.0\r\nCSeq: 5\r\n\r\n",
        ]
        for msg in requests {
            try await sendRTSP(msg, over: rtspConn)
        }

        let udpVideo = NWConnection(host: endpointHost, port: 47998, using: .udp)
        videoConnection = udpVideo
        udpVideo.start(queue: queue)
        receiveVideoLoop(udpVideo)

        let udpInput = NWConnection(host: endpointHost, port: 47999, using: .udp)
        inputConnection = udpInput
        udpInput.start(queue: queue)
    }

    public func sendInput(_ payload: Data) {
        inputConnection?.send(content: payload, completion: .idempotent)
    }

    public func stop() {
        rtspConnection?.cancel()
        rtspConnection = nil
        videoConnection?.cancel()
        videoConnection = nil
        inputConnection?.cancel()
        inputConnection = nil
        decoder.invalidate()
    }

    private func waitReady(_ connection: NWConnection) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            let resumed = Mutex(false)
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if resumed.withLock({ let was = $0; $0 = true; return !was }) {
                        cont.resume()
                    }
                case let .failed(error):
                    if resumed.withLock({ let was = $0; $0 = true; return !was }) {
                        cont.resume(throwing: error)
                    }
                default:
                    break
                }
            }
            connection.start(queue: queue)
        }
    }

    private func sendRTSP(_ command: String, over connection: NWConnection) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            connection.send(content: Data(command.utf8), completion: .contentProcessed { err in
                if let err { cont.resume(throwing: err) } else { cont.resume() }
            })
        }
        _ = try? await withCheckedThrowingContinuation { (cont: CheckedContinuation<Data?, Error>) in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { data, _, _, err in
                if let err { cont.resume(throwing: err) } else { cont.resume(returning: data) }
            }
        }
    }

    private func receiveVideoLoop(_ connection: NWConnection) {
        connection.receiveMessage { [weak self] data, _, _, error in
            guard let self else { return }
            if let error {
                moonlightTransportLog.debug("Moonlight video UDP ended: \(error.localizedDescription)")
                return
            }
            if let data {
                self.ingestRTPVideoPacket(data)
            }
            self.receiveVideoLoop(connection)
        }
    }

    /// Parses standard 12-byte RTP header + Moonlight 16-byte NV_VIDEO_PACKET header and dispatches complete frames.
    public func ingestRTPVideoPacket(_ packet: Data) {
        guard packet.count > 28 else { return }
        let frameIndex = packet.withUnsafeBytes { raw -> UInt32 in
            raw.loadUnaligned(fromByteOffset: 16, as: UInt32.self).littleEndian
        }
        let flags = packet[20]
        let isSOF = (flags & 0x04) != 0
        let isEOF = (flags & 0x02) != 0
        let isEncrypted = (flags & 0x80) != 0
        var payload = packet.subdata(in: 28 ..< packet.count)
        if isEncrypted, aesKey.count == kCCKeySizeAES128, !payload.isEmpty {
            if let decrypted = decryptCBCFrameChunk(payload, frameIndex: frameIndex) {
                payload = decrypted
            }
        }

        let completeFrame: Data? = frameLock.withLock { assembler in
            if isSOF || assembler.currentFrameIndex != frameIndex {
                assembler.currentFrameIndex = frameIndex
                assembler.buffer.removeAll(keepingCapacity: true)
            }
            assembler.buffer.append(payload)
            if isEOF {
                let frame = assembler.buffer
                assembler.buffer.removeAll(keepingCapacity: true)
                return frame
            }
            return nil
        }

        if let completeFrame, !completeFrame.isEmpty {
            decoder.decodeAccessUnit(completeFrame, timestampNs: Int64(frameIndex) &* 8_333_333)
        }
    }

    private func decryptCBCFrameChunk(_ ciphertext: Data, frameIndex: UInt32) -> Data? {
        var iv = Data(count: kCCBlockSizeAES128)
        var leIndex = frameIndex.littleEndian
        iv.replaceSubrange(0 ..< 4, with: withUnsafeBytes(of: &leIndex) { Data($0) })
        let outLength = ciphertext.count + kCCBlockSizeAES128
        var output = Data(count: outLength)
        var bytesMoved = 0
        let status: CCCryptorStatus = output.withUnsafeMutableBytes { outBytes in
            ciphertext.withUnsafeBytes { inBytes in
                aesKey.withUnsafeBytes { keyBytes in
                    iv.withUnsafeBytes { ivBytes in
                        CCCrypt(
                            CCOperation(kCCDecrypt),
                            CCAlgorithm(kCCAlgorithmAES),
                            CCOptions(0),
                            keyBytes.baseAddress,
                            aesKey.count,
                            ivBytes.baseAddress,
                            inBytes.baseAddress,
                            ciphertext.count,
                            outBytes.baseAddress,
                            outLength,
                            &bytesMoved
                        )
                    }
                }
            }
        }
        return status == kCCSuccess ? output.prefix(bytesMoved) : nil
    }
}
