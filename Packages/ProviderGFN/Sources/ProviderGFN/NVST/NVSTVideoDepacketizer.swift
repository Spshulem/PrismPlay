import Foundation
import os.log
import PrismCore
import PrismMedia
import Synchronization

private nonisolated let nvstVideoLog = Logger(subsystem: "org.prismplay", category: "NVSTVideo")

/// Clean-room MIT GFN Direct NVST RTP + `0x4753` ("GS") extension depacketizer
/// assembling complete H.265 Main10 / H.264 / AV1 frames into `PrismDirectVideoDecoder`.
public final nonisolated class NVSTVideoDepacketizer: @unchecked Sendable {
    public static let gsExtensionMagic: UInt16 = 0x4753

    public struct GSPacketHeader: Equatable, Sendable {
        public let streamSequence: UInt32
        public let frameIndex: UInt32
        public let flags: UInt8
        public let isStartOfFrame: Bool
        public let isEndOfFrame: Bool
        public let payloadOffset: Int
    }

    private let decoder: PrismDirectVideoDecoder
    private let stateLock = Mutex<AssemblyState>(AssemblyState())

    private struct AssemblyState: Sendable {
        var currentFrameIndex: UInt32 = 0
        var frameBuffer = Data()
        var completedFrames: UInt64 = 0
    }

    public init(codec: DirectVideoCodec, sink: any VideoFrameSink) {
        self.decoder = PrismDirectVideoDecoder(codec: codec, sink: sink)
    }

    public var completedFrameCount: UInt64 {
        stateLock.withLock { $0.completedFrames }
    }

    public func invalidate() {
        decoder.invalidate()
    }

    /// Parses standard 12-byte RTP header plus optional RFC 3550 `0x4753` ("GS") 16-byte extension.
    public static func parsePacketHeader(_ packet: Data) -> GSPacketHeader? {
        guard packet.count >= 12 else { return nil }
        let version = (packet[0] >> 6) & 0x03
        guard version == 2 else { return nil }
        let hasExtension = (packet[0] & 0x10) != 0
        let csrcCount = Int(packet[0] & 0x0F)
        var offset = 12 + csrcCount * 4
        guard packet.count >= offset else { return nil }

        if hasExtension, packet.count >= offset + 4 {
            let profile = (UInt16(packet[offset]) << 8) | UInt16(packet[offset + 1])
            let extWords = (UInt16(packet[offset + 2]) << 8) | UInt16(packet[offset + 3])
            let extByteLen = Int(extWords) * 4

            if profile == gsExtensionMagic, packet.count >= offset + 4 + 16 {
                let extStart = offset + 4
                let seq24 = (UInt32(packet[extStart]) << 16)
                    | (UInt32(packet[extStart + 1]) << 8)
                    | UInt32(packet[extStart + 2])
                let flags = packet[extStart + 3]
                let frameIndex = packet.withUnsafeBytes { raw in
                    raw.loadUnaligned(fromByteOffset: extStart + 4, as: UInt32.self).bigEndian
                }
                let payloadOffset = offset + 4 + max(extByteLen, 16)
                guard payloadOffset <= packet.count else { return nil }
                return GSPacketHeader(
                    streamSequence: seq24,
                    frameIndex: frameIndex,
                    flags: flags,
                    isStartOfFrame: (flags & 0x04) != 0,
                    isEndOfFrame: (flags & 0x02) != 0,
                    payloadOffset: payloadOffset
                )
            }
            offset += 4 + extByteLen
        }

        guard offset <= packet.count else { return nil }
        let rtpSeq = (UInt32(packet[2]) << 8) | UInt32(packet[3])
        let marker = (packet[1] & 0x80) != 0
        let timestamp = packet.withUnsafeBytes { raw in
            raw.loadUnaligned(fromByteOffset: 4, as: UInt32.self).bigEndian
        }
        return GSPacketHeader(
            streamSequence: rtpSeq,
            frameIndex: timestamp,
            flags: marker ? 0x02 : 0x00,
            isStartOfFrame: false,
            isEndOfFrame: marker,
            payloadOffset: offset
        )
    }

    @discardableResult
    public func ingestRTPPacket(_ packet: Data) -> Data? {
        guard let header = Self.parsePacketHeader(packet),
              header.payloadOffset < packet.count
        else { return nil }
        let chunk = packet.subdata(in: header.payloadOffset ..< packet.count)

        let completeAU: Data? = stateLock.withLock { state in
            if header.isStartOfFrame || (state.currentFrameIndex != header.frameIndex && !state.frameBuffer.isEmpty) {
                state.frameBuffer.removeAll(keepingCapacity: true)
            }
            state.currentFrameIndex = header.frameIndex
            state.frameBuffer.append(chunk)

            if header.isEndOfFrame {
                let assembled = state.frameBuffer
                state.frameBuffer.removeAll(keepingCapacity: true)
                state.completedFrames &+= 1
                return assembled
            }
            return nil
        }

        if let completeAU, !completeAU.isEmpty {
            _ = decoder.decodeAccessUnit(completeAU, timestampNs: Int64(header.frameIndex) &* 8_333_333)
            nvstVideoLog.debug("Dispatched NVST frame \(header.frameIndex) (\(completeAU.count) bytes)")
        }
        return completeAU
    }
}
