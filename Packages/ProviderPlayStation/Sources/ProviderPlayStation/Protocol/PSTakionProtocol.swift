import CryptoKit
import Darwin
import Foundation
import Network
import os.log
import PrismCore
import Synchronization

private nonisolated let takionLog = Logger(subsystem: "org.prismplay", category: "Takion")

// MARK: - Minimal Proto2 Wire Codec (takion.proto)

public enum PSTakionPayloadType: Int32, Sendable {
    case big = 0
    case bang = 1
    case info = 2
    case heartbeat = 3
    case packetLoss = 4
    case corruptFrame = 5
    case cursor = 6
    case timer = 7
    case disconnect = 8
    case log = 9
    case headerRequest = 10
    case debug = 11
    case senkusha = 12
    case streamInfo = 13
    case streamInfoAck = 14
    case xmbCommand = 15
    case connectionQuality = 16
    case clientMetric = 17
    case playtimeLeft = 18
    case serverMessage = 19
    case fpsChange = 20
    case controllerConnection = 21
    case clientInfo = 22
    case videoCapture = 23
    case audioCapture = 24
    case idrRequest = 25
    case gkTrace = 26
    case periodicTimestamp = 27
    case serverSettings = 28
    case directMessage = 29
    case micConnection = 30
    case takionProtocolRequest = 31
    case takionProtocolRequestAck = 32
}

public enum PSProtoControllerType: Int32, Sendable {
    case notSet = 0
    case dualShock3 = 1
    case dualShock4 = 2
    case vita = 3
    case xinput = 4
    case mobile = 5
    case dualSense = 6
    case vr2Sense = 7
}

public struct PSBigPayload: Equatable, Sendable {
    public var clientVersion: UInt32
    public var sessionKey: String
    public var launchSpec: String
    public var encryptedKey: Data
    public var ecdhPubKey: Data?
    public var ecdhSig: Data?

    public init(
        clientVersion: UInt32,
        sessionKey: String,
        launchSpec: String,
        encryptedKey: Data,
        ecdhPubKey: Data? = nil,
        ecdhSig: Data? = nil
    ) {
        self.clientVersion = clientVersion
        self.sessionKey = sessionKey
        self.launchSpec = launchSpec
        self.encryptedKey = encryptedKey
        self.ecdhPubKey = ecdhPubKey
        self.ecdhSig = ecdhSig
    }
}

public struct PSEventCode: Equatable, Sendable {
    public var eventCode: String = ""
    public var name: String?
    public var description: String?
}

public struct PSBangPayload: Equatable, Sendable {
    public var serverVersion: UInt32 = 0
    public var token: UInt32 = 0
    public var encryptedKeyAccepted: Bool = false
    public var versionAccepted: Bool = false
    public var sessionKey: String = ""
    public var extendedInfo: PSEventCode?
    public var serverVersionString: String?
    public var ecdhPubKey: Data?
    public var ecdhSig: Data?
}

public struct PSResolutionPayload: Equatable, Sendable {
    public var width: UInt32 = 0
    public var height: UInt32 = 0
    public var videoHeader: Data = Data()
}

public struct PSAudioChannelPayload: Equatable, Sendable {
    public var audioChannelType: UInt32 = 0
    public var audioHeader: Data = Data()
    public var isRawPCM: Bool?
}

public struct PSStreamInfoPayload: Equatable, Sendable {
    public var resolutions: [PSResolutionPayload] = []
    public var audioHeader: Data = Data()
    public var startTimeout: UInt32?
    public var afkTimeout: UInt32?
    public var afkTimeoutDisconnect: UInt32?
    public var congestionControlInterval: UInt32?
    public var audioChannels: [PSAudioChannelPayload] = []
}

public struct PSDisconnectPayload: Equatable, Sendable {
    public var reason: String = ""
    public var extendedInfo: PSEventCode?
}

public struct PSCorruptFramePayload: Equatable, Sendable {
    public var start: UInt32
    public var end: UInt32
    public init(start: UInt32, end: UInt32) {
        self.start = start
        self.end = end
    }
}

public struct PSControllerConnectionPayload: Equatable, Sendable {
    public var controllerID: Int32?
    public var connected: Bool?
    public var controllerType: PSProtoControllerType?

    public init(controllerID: Int32? = nil, connected: Bool? = nil, controllerType: PSProtoControllerType? = nil) {
        self.controllerID = controllerID
        self.connected = connected
        self.controllerType = controllerType
    }
}

public struct PSTakionMessage: Equatable, Sendable {
    public var type: Int32
    public var bigPayload: PSBigPayload?
    public var bangPayload: PSBangPayload?
    public var corruptPayload: PSCorruptFramePayload?
    public var disconnectPayload: PSDisconnectPayload?
    public var streamInfoPayload: PSStreamInfoPayload?
    public var controllerConnectionPayload: PSControllerConnectionPayload?

    public init(
        type: PSTakionPayloadType,
        bigPayload: PSBigPayload? = nil,
        bangPayload: PSBangPayload? = nil,
        corruptPayload: PSCorruptFramePayload? = nil,
        disconnectPayload: PSDisconnectPayload? = nil,
        streamInfoPayload: PSStreamInfoPayload? = nil,
        controllerConnectionPayload: PSControllerConnectionPayload? = nil
    ) {
        self.type = type.rawValue
        self.bigPayload = bigPayload
        self.bangPayload = bangPayload
        self.corruptPayload = corruptPayload
        self.disconnectPayload = disconnectPayload
        self.streamInfoPayload = streamInfoPayload
        self.controllerConnectionPayload = controllerConnectionPayload
    }

    private init(rawType: Int32) {
        self.type = rawType
    }

    public func encode() -> Data {
        var w = PSProtoWriter()
        w.writeVarintField(1, UInt64(bitPattern: Int64(type)))
        if let big = bigPayload {
            var sub = PSProtoWriter()
            sub.writeVarintField(1, UInt64(big.clientVersion))
            sub.writeStringField(2, big.sessionKey)
            sub.writeStringField(3, big.launchSpec)
            sub.writeBytesField(4, big.encryptedKey)
            if let pub = big.ecdhPubKey { sub.writeBytesField(5, pub) }
            if let sig = big.ecdhSig { sub.writeBytesField(6, sig) }
            w.writeBytesField(2, sub.data)
        }
        if let corrupt = corruptPayload {
            var sub = PSProtoWriter()
            sub.writeVarintField(1, UInt64(corrupt.start))
            sub.writeVarintField(2, UInt64(corrupt.end))
            w.writeBytesField(6, sub.data)
        }
        if let disc = disconnectPayload {
            var sub = PSProtoWriter()
            sub.writeStringField(1, disc.reason)
            w.writeBytesField(10, sub.data)
        }
        if let ctrl = controllerConnectionPayload {
            var sub = PSProtoWriter()
            if let id = ctrl.controllerID { sub.writeVarintField(1, UInt64(bitPattern: Int64(id))) }
            if let connected = ctrl.connected { sub.writeVarintField(2, connected ? 1 : 0) }
            if let ctype = ctrl.controllerType { sub.writeVarintField(3, UInt64(ctype.rawValue)) }
            w.writeBytesField(22, sub.data)
        }
        return w.data
    }

    public static func decode(from data: Data) throws -> PSTakionMessage {
        var r = PSProtoReader(data: data)
        var msg = PSTakionMessage(rawType: -1)
        while let (field, wire) = try r.nextTag() {
            switch (field, wire) {
            case (1, 0):
                msg.type = Int32(truncatingIfNeeded: try r.readVarint())
            case (3, 2):
                msg.bangPayload = try decodeBang(try r.readBytes())
            case (10, 2):
                msg.disconnectPayload = try decodeDisconnect(try r.readBytes())
            case (15, 2):
                msg.streamInfoPayload = try decodeStreamInfo(try r.readBytes())
            default:
                try r.skipField(wireType: wire)
            }
        }
        return msg
    }

    private static func decodeEventCode(_ data: Data) throws -> PSEventCode {
        var r = PSProtoReader(data: data)
        var out = PSEventCode()
        while let (field, wire) = try r.nextTag() {
            switch (field, wire) {
            case (1, 2): out.eventCode = try r.readString()
            case (2, 2): out.name = try r.readString()
            case (3, 2): out.description = try r.readString()
            default: try r.skipField(wireType: wire)
            }
        }
        return out
    }

    private static func decodeBang(_ data: Data) throws -> PSBangPayload {
        var r = PSProtoReader(data: data)
        var out = PSBangPayload()
        while let (field, wire) = try r.nextTag() {
            switch (field, wire) {
            case (1, 0): out.serverVersion = UInt32(truncatingIfNeeded: try r.readVarint())
            case (2, 0): out.token = UInt32(truncatingIfNeeded: try r.readVarint())
            case (3, 0): out.encryptedKeyAccepted = try r.readVarint() != 0
            case (4, 0): out.versionAccepted = try r.readVarint() != 0
            case (5, 2): out.sessionKey = try r.readString()
            case (6, 2): out.extendedInfo = try decodeEventCode(try r.readBytes())
            case (7, 2): out.serverVersionString = try r.readString()
            case (8, 2): out.ecdhPubKey = try r.readBytes()
            case (9, 2): out.ecdhSig = try r.readBytes()
            default: try r.skipField(wireType: wire)
            }
        }
        return out
    }

    private static func decodeResolution(_ data: Data) throws -> PSResolutionPayload {
        var r = PSProtoReader(data: data)
        var out = PSResolutionPayload()
        while let (field, wire) = try r.nextTag() {
            switch (field, wire) {
            case (1, 0): out.width = UInt32(truncatingIfNeeded: try r.readVarint())
            case (2, 0): out.height = UInt32(truncatingIfNeeded: try r.readVarint())
            case (3, 2): out.videoHeader = try r.readBytes()
            default: try r.skipField(wireType: wire)
            }
        }
        return out
    }

    private static func decodeAudioChannel(_ data: Data) throws -> PSAudioChannelPayload {
        var r = PSProtoReader(data: data)
        var out = PSAudioChannelPayload()
        while let (field, wire) = try r.nextTag() {
            switch (field, wire) {
            case (1, 0): out.audioChannelType = UInt32(truncatingIfNeeded: try r.readVarint())
            case (2, 2): out.audioHeader = try r.readBytes()
            case (3, 0): out.isRawPCM = try r.readVarint() != 0
            default: try r.skipField(wireType: wire)
            }
        }
        return out
    }

    private static func decodeStreamInfo(_ data: Data) throws -> PSStreamInfoPayload {
        var r = PSProtoReader(data: data)
        var out = PSStreamInfoPayload()
        while let (field, wire) = try r.nextTag() {
            switch (field, wire) {
            case (1, 2): out.resolutions.append(try decodeResolution(try r.readBytes()))
            case (2, 2): out.audioHeader = try r.readBytes()
            case (3, 0): out.startTimeout = UInt32(truncatingIfNeeded: try r.readVarint())
            case (4, 0): out.afkTimeout = UInt32(truncatingIfNeeded: try r.readVarint())
            case (5, 0): out.afkTimeoutDisconnect = UInt32(truncatingIfNeeded: try r.readVarint())
            case (6, 0): out.congestionControlInterval = UInt32(truncatingIfNeeded: try r.readVarint())
            case (7, 2): out.audioChannels.append(try decodeAudioChannel(try r.readBytes()))
            default: try r.skipField(wireType: wire)
            }
        }
        return out
    }

    private static func decodeDisconnect(_ data: Data) throws -> PSDisconnectPayload {
        var r = PSProtoReader(data: data)
        var out = PSDisconnectPayload()
        while let (field, wire) = try r.nextTag() {
            switch (field, wire) {
            case (1, 2): out.reason = try r.readString()
            case (2, 2): out.extendedInfo = try decodeEventCode(try r.readBytes())
            default: try r.skipField(wireType: wire)
            }
        }
        return out
    }
}

private struct PSProtoWriter {
    var data = Data()

    mutating func writeVarint(_ value: UInt64) {
        var v = value
        while v >= 0x80 {
            data.append(UInt8((v & 0x7F) | 0x80))
            v >>= 7
        }
        data.append(UInt8(v))
    }

    mutating func writeVarintField(_ field: Int, _ value: UInt64) {
        writeVarint(UInt64(field << 3))
        writeVarint(value)
    }

    mutating func writeBytesField(_ field: Int, _ bytes: Data) {
        writeVarint(UInt64((field << 3) | 2))
        writeVarint(UInt64(bytes.count))
        data.append(bytes)
    }

    mutating func writeStringField(_ field: Int, _ string: String) {
        writeBytesField(field, Data(string.utf8))
    }
}

private struct PSProtoReader {
    let data: Data
    var offset: Int = 0

    mutating func nextTag() throws -> (field: Int, wireType: Int)? {
        guard offset < data.count else { return nil }
        let tag = try readVarint()
        return (Int(tag >> 3), Int(tag & 0x07))
    }

    mutating func readVarint() throws -> UInt64 {
        var result: UInt64 = 0
        var shift: UInt64 = 0
        while offset < data.count {
            let byte = data[data.startIndex + offset]
            offset += 1
            result |= UInt64(byte & 0x7F) << shift
            if (byte & 0x80) == 0 {
                return result
            }
            shift += 7
            if shift >= 64 {
                throw ProviderError.sessionFailed("Malformed Takion protobuf varint.")
            }
        }
        throw ProviderError.sessionFailed("Truncated Takion protobuf varint.")
    }

    mutating func readBytes() throws -> Data {
        let length = Int(try readVarint())
        guard length >= 0, offset + length <= data.count else {
            throw ProviderError.sessionFailed("Truncated Takion protobuf bytes.")
        }
        let sub = data.subdata(in: (data.startIndex + offset) ..< (data.startIndex + offset + length))
        offset += length
        return sub
    }

    mutating func readString() throws -> String {
        let bytes = try readBytes()
        return String(data: bytes, encoding: .utf8) ?? ""
    }

    mutating func skipField(wireType: Int) throws {
        switch wireType {
        case 0:
            _ = try readVarint()
        case 1:
            guard offset + 8 <= data.count else { throw ProviderError.sessionFailed("Truncated 64-bit field.") }
            offset += 8
        case 2:
            _ = try readBytes()
        case 5:
            guard offset + 4 <= data.count else { throw ProviderError.sessionFailed("Truncated 32-bit field.") }
            offset += 4
        default:
            throw ProviderError.sessionFailed("Unsupported Takion protobuf wire type \(wireType).")
        }
    }
}

// MARK: - Launch Spec Builder (`09-stream-connection.md#launch-spec`)

public enum PSLaunchSpec {
    /// PS5 Remote Play rejects capture resolutions above 1920x1080.
    public static func clampStreamOptions(for quality: StreamQualityConfig) -> (width: Int, height: Int, fps: Int, bitrateKbps: Int, codec: PSRPStreamingCodec) {
        let req = quality.effectiveDimensions
        let (w, h): (Int, Int) = if req.width >= 1920 && req.height >= 1080 {
            (1920, 1080)
        } else if req.width >= 1280 && req.height >= 720 {
            (1280, 720)
        } else {
            (960, 540)
        }
        let fps = quality.frameRate.rawValue >= 60 ? 60 : 30
        let bitrateKbps = min(max(quality.maxBitrateKbps, 6_000), 100_000)
        let codec: PSRPStreamingCodec = if quality.codec == .h264 {
            .avc
        } else if quality.effectivePrefersHDR {
            .hevcHDR
        } else {
            .hevc
        }
        return (w, h, fps, bitrateKbps, codec)
    }

    public static func buildJSON(
        width: Int,
        height: Int,
        maxFPS: Int,
        bitrateKbps: Int,
        codec: PSRPStreamingCodec,
        mtu: Int = 1454,
        rttMs: Int = 2,
        handshakeKey: Data
    ) -> String {
        let videoCodecStr = (codec == .avc) ? "avc" : "hevc"
        let dynamicRangeStr = (codec == .hevcHDR) ? "HDR" : "SDR"
        let obj: [String: Any] = [
            "sessionId": "sessionId4321",
            "streamResolutions": [
                [
                    "resolution": ["width": width, "height": height],
                    "maxFps": maxFPS,
                    "score": 10,
                ]
            ],
            "network": [
                "bwKbpsSent": bitrateKbps,
                "bwLoss": 0.001,
                "mtu": mtu,
                "rtt": rttMs,
                "ports": [53, 2053],
            ],
            "slotId": 1,
            "appSpecification": [
                "minFps": 30,
                "minBandwidth": 0,
                "extTitleId": "ps3",
                "version": 1,
                "timeLimit": 1,
                "startTimeout": 100,
                "afkTimeout": 100,
                "afkTimeoutDisconnect": 100,
            ],
            "konan": [
                "ps3AccessToken": "accessToken",
                "ps3RefreshToken": "refreshToken",
            ],
            "requestGameSpecification": [
                "model": "bravia_tv",
                "platform": "android",
                "audioChannels": "5.1",
                "language": "sp",
                "acceptButton": "X",
                "connectedControllers": ["xinput", "ds3", "ds4"],
                "yuvCoefficient": "bt601",
                "videoEncoderProfile": "hw4.1",
                "audioEncoderProfile": "audio1",
                "adaptiveStreamMode": "resize",
            ],
            "userProfile": [
                "onlineId": "psnId",
                "npId": "npId",
                "region": "US",
                "languagesUsed": ["en", "jp"],
            ],
            "videoCodec": videoCodecStr,
            "dynamicRange": dynamicRangeStr,
            "handshakeKey": handshakeKey.base64EncodedString(),
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: obj),
              let json = String(data: data, encoding: .utf8)
        else { return "{}" }
        return json
    }

    /// XORs UTF-8 JSON + trailing NUL with `cipher.encrypt(counter: 0, zeros)` and Base64-encodes.
    public static func encrypt(json: String, cipher: PSRpCipher) -> String {
        var plain = [UInt8](json.utf8)
        plain.append(0)
        let mask = [UInt8](cipher.encrypt(counter: 0, plaintext: Data(repeating: 0, count: plain.count)))
        for i in 0 ..< plain.count {
            plain[i] ^= mask[i]
        }
        return Data(plain).base64EncodedString()
    }
}

// MARK: - Takion Wire Packets (`07-takion.md`)

public enum PSTakionPacketType: UInt8, Sendable {
    case control = 0
    case feedbackHistory = 1
    case video = 2
    case audio = 3
    case handshake = 4
    case congestion = 5
    case feedbackState = 6
    case clientInfo = 8
}

public enum PSTakionChunkType: UInt8, Sendable {
    case data = 0x00
    case initChunk = 0x01
    case initAck = 0x02
    case dataAck = 0x03
    case cookie = 0x0A
    case cookieAck = 0x0B
}

public enum PSTakionDataType: UInt8, Sendable {
    case protobuf = 0
    case rumble = 7
    case padInfo = 9
    case triggerEffects = 11
}

public struct PSTakionControlChunk: Sendable {
    public let tag: UInt32
    public let keyPosLow: UInt32
    public let type: PSTakionChunkType
    public let flags: UInt8
    public let payload: Data
}

public struct PSTakionInitParams: Equatable, Sendable {
    public let tag: UInt32
    public let receiveWindow: UInt32
    public let outboundStreams: UInt16
    public let inboundStreams: UInt16
    public let initialSequenceNumber: UInt32
}

public enum PSTakionPackets {
    public static let controlHeaderSize = 17
    public static let initPayloadSize = 16
    public static let cookieSize = 32
    public static let dataHeaderSize = 9
    public static let dataContinuationHeaderSize = 8
    public static let dataAckPayloadSize = 12
    public static let congestionPacketSize = 15
    public static let feedbackHeaderSize = 12

    public static func packetType(of datagram: [UInt8]) -> PSTakionPacketType? {
        guard !datagram.isEmpty else { return nil }
        return PSTakionPacketType(rawValue: datagram[0] & 0x0F)
    }

    public static func buildControl(tag: UInt32, type: PSTakionChunkType, flags: UInt8, payload: Data) -> [UInt8] {
        var packet = [UInt8](repeating: 0, count: controlHeaderSize + payload.count)
        packet[0] = PSTakionPacketType.control.rawValue
        writeU32BE(&packet, offset: 1, tag)
        packet[0x0D] = type.rawValue
        packet[0x0E] = flags
        writeU16BE(&packet, offset: 0x0F, UInt16(payload.count + 4))
        for i in 0 ..< payload.count {
            packet[controlHeaderSize + i] = payload[payload.startIndex + i]
        }
        return packet
    }

    public static func tryParseControl(_ datagram: [UInt8]) -> PSTakionControlChunk? {
        guard datagram.count >= controlHeaderSize,
              packetType(of: datagram) == .control
        else { return nil }
        let chunkLen = Int(readU16BE(datagram, offset: 0x0F))
        guard chunkLen >= 4, datagram.count == chunkLen + 13,
              let ctype = PSTakionChunkType(rawValue: datagram[0x0D])
        else { return nil }
        return PSTakionControlChunk(
            tag: readU32BE(datagram, offset: 1),
            keyPosLow: readU32BE(datagram, offset: 9),
            type: ctype,
            flags: datagram[0x0E],
            payload: Data(datagram[controlHeaderSize...])
        )
    }

    public static func buildInit(_ p: PSTakionInitParams) -> Data {
        var d = Data(capacity: initPayloadSize)
        d.appendUInt32BE(p.tag)
        d.appendUInt32BE(p.receiveWindow)
        d.appendUInt16BE(p.outboundStreams)
        d.appendUInt16BE(p.inboundStreams)
        d.appendUInt32BE(p.initialSequenceNumber)
        return d
    }

    public static func readInit(_ payload: Data) -> PSTakionInitParams? {
        guard payload.count >= initPayloadSize else { return nil }
        return PSTakionInitParams(
            tag: payload.readUInt32BE(at: 0),
            receiveWindow: payload.readUInt32BE(at: 4),
            outboundStreams: payload.readUInt16BE(at: 8),
            inboundStreams: payload.readUInt16BE(at: 10),
            initialSequenceNumber: payload.readUInt32BE(at: 12)
        )
    }

    public static func buildData(sequenceNumber: UInt32, channel: UInt16, dataType: PSTakionDataType?, data: Data) -> Data {
        var out = Data(capacity: (dataType == nil ? dataContinuationHeaderSize : dataHeaderSize) + data.count)
        out.appendUInt32BE(sequenceNumber)
        out.appendUInt16BE(channel)
        out.appendUInt16BE(0)
        if let dataType {
            out.append(dataType.rawValue)
        }
        out.append(data)
        return out
    }

    public static func buildDataAck(cumulativeSequenceNumber: UInt32, receiveWindow: UInt32) -> Data {
        var out = Data(capacity: dataAckPayloadSize)
        out.appendUInt32BE(cumulativeSequenceNumber)
        out.appendUInt32BE(receiveWindow)
        out.appendUInt32BE(0)
        return out
    }

    public static func authLayout(for type: PSTakionPacketType) -> (gmacOffset: Int, keyPosOffset: Int, zeroKeyPos: Bool)? {
        switch type {
        case .control: (0x05, 0x09, true)
        case .video, .audio: (0x0A, 0x0E, false)
        case .congestion: (0x07, 0x0B, true)
        case .feedbackState, .feedbackHistory: (0x08, 0x04, false)
        default: nil
        }
    }

    public static func sign(crypt: PSGkCrypt, datagram: inout [UInt8], keyPos: UInt64) {
        guard let type = packetType(of: datagram),
              let layout = authLayout(for: type),
              datagram.count >= max(layout.gmacOffset + PSGkCrypt.gmacSize, layout.keyPosOffset + 4)
        else { return }

        for i in 0 ..< PSGkCrypt.gmacSize { datagram[layout.gmacOffset + i] = 0 }
        if layout.zeroKeyPos {
            for i in 0 ..< 4 { datagram[layout.keyPosOffset + i] = 0 }
        } else {
            writeU32BE(&datagram, offset: layout.keyPosOffset, UInt32(truncatingIfNeeded: keyPos))
        }

        let gmac = crypt.computeGmac(keyPos: keyPos, datagram: datagram)
        for i in 0 ..< PSGkCrypt.gmacSize { datagram[layout.gmacOffset + i] = gmac[i] }
        writeU32BE(&datagram, offset: layout.keyPosOffset, UInt32(truncatingIfNeeded: keyPos))
    }

    public static func verify(crypt: PSGkCrypt, datagram: inout [UInt8], keyPos: UInt64) -> Bool {
        guard let type = packetType(of: datagram),
              let layout = authLayout(for: type),
              datagram.count >= max(layout.gmacOffset + PSGkCrypt.gmacSize, layout.keyPosOffset + 4)
        else { return false }

        let receivedGmac = Array(datagram[layout.gmacOffset ..< (layout.gmacOffset + PSGkCrypt.gmacSize)])
        let savedKeyPos = Array(datagram[layout.keyPosOffset ..< (layout.keyPosOffset + 4)])

        for i in 0 ..< PSGkCrypt.gmacSize { datagram[layout.gmacOffset + i] = 0 }
        if layout.zeroKeyPos {
            for i in 0 ..< 4 { datagram[layout.keyPosOffset + i] = 0 }
        }

        let expectedGmac = crypt.computeGmac(keyPos: keyPos, datagram: datagram)

        for i in 0 ..< 4 { datagram[layout.keyPosOffset + i] = savedKeyPos[i] }
        for i in 0 ..< PSGkCrypt.gmacSize { datagram[layout.gmacOffset + i] = receivedGmac[i] }
        return expectedGmac == receivedGmac
    }

    public static func readKeyPosLow(_ datagram: [UInt8]) -> UInt32? {
        guard let type = packetType(of: datagram),
              let layout = authLayout(for: type),
              datagram.count >= layout.keyPosOffset + 4
        else { return nil }
        return readU32BE(datagram, offset: layout.keyPosOffset)
    }

    @inline(__always)
    static func readU16BE(_ buf: [UInt8], offset: Int) -> UInt16 {
        (UInt16(buf[offset]) << 8) | UInt16(buf[offset + 1])
    }

    @inline(__always)
    static func readU32BE(_ buf: [UInt8], offset: Int) -> UInt32 {
        (UInt32(buf[offset]) << 24)
            | (UInt32(buf[offset + 1]) << 16)
            | (UInt32(buf[offset + 2]) << 8)
            | UInt32(buf[offset + 3])
    }

    @inline(__always)
    static func writeU16BE(_ buf: inout [UInt8], offset: Int, _ val: UInt16) {
        buf[offset] = UInt8((val >> 8) & 0xFF)
        buf[offset + 1] = UInt8(val & 0xFF)
    }

    @inline(__always)
    static func writeU32BE(_ buf: inout [UInt8], offset: Int, _ val: UInt32) {
        buf[offset] = UInt8((val >> 24) & 0xFF)
        buf[offset + 1] = UInt8((val >> 16) & 0xFF)
        buf[offset + 2] = UInt8((val >> 8) & 0xFF)
        buf[offset + 3] = UInt8(val & 0xFF)
    }
}

// MARK: - Takion UDP Connection (`07-takion.md` & `09-stream-connection.md`)

public protocol PSTakionDelegate: AnyObject, Sendable {
    func takionDidReceiveData(type: PSTakionDataType, data: Data)
    func takionDidReceiveAVPacket(_ datagram: [UInt8], keyPos: UInt64)
    func takionDidClose(reason: String?)
}

public final class PSTakionConnection: @unchecked Sendable {
    public static let receiveWindow: UInt32 = 0x19000
    public static let streamCount: UInt16 = 0x64
    public static let messageChannel: UInt16 = 1

    private let connection: NWConnection?
    private let queue = DispatchQueue(label: "org.prismplay.playstation.takion", qos: .userInteractive)
    private weak var delegate: (any PSTakionDelegate)?

    private struct PendingSend {
        var packet: [UInt8]
        var sentAtMs: UInt64
        var attempts: Int
    }

    private struct State {
        var localTag: UInt32
        var remoteTag: UInt32 = 0
        var nextLocalSeq: UInt32
        var nextRemoteSeq: UInt32 = 0
        var localCrypt: PSGkCrypt?
        var remoteCrypt: PSGkCrypt?
        var localKeyPos: UInt64 = 0
        var unacknowledged: [UInt32: PendingSend] = [:]
        var reorder: [UInt32: Data] = [:]
        var postponed: [[UInt8]] = []
        var gapSinceMs: UInt64 = 0
        var lastReceivedMs: UInt64 = 0
        var socketFD: Int32 = -1
        var readSourceOwned: Bool = false
        var closed: Bool = false
    }

    private let stateLock: Mutex<State>
    private let remoteKeyPosTracker = PSKeyPosTracker()
    private var retransmitTask: Task<Void, Never>?
    private var readSource: DispatchSourceRead?
    public var silenceTimeoutSeconds: TimeInterval?

    public init(host: String, port: Int = 9296, delegate: any PSTakionDelegate) {
        self.connection = NWConnection(
            host: NWEndpoint.Host(host),
            port: NWEndpoint.Port(integerLiteral: UInt16(port)),
            using: .udp
        )
        self.delegate = delegate
        let tag = UInt32.random(in: 1 ... UInt32(Int32.max))
        self.stateLock = Mutex(State(localTag: tag, nextLocalSeq: tag))
    }

    /// Initializes Takion over an already-connected hole-punched BSD UDP socket (`fd`), taking ownership of `fd`.
    public init(connectedUDPFD: Int32, delegate: any PSTakionDelegate) {
        self.connection = nil
        self.delegate = delegate
        let tag = UInt32.random(in: 1 ... UInt32(Int32.max))
        self.stateLock = Mutex(State(localTag: tag, nextLocalSeq: tag, socketFD: connectedUDPFD))
    }

    deinit {
        close()
    }

    public func connectAndHandshake() async throws {
        try await waitReady(timeoutSeconds: 4)
        let localTag = stateLock.withLock { $0.localTag }
        let initParams = PSTakionInitParams(
            tag: localTag,
            receiveWindow: Self.receiveWindow,
            outboundStreams: Self.streamCount,
            inboundStreams: Self.streamCount,
            initialSequenceNumber: localTag
        )
        let initPacket = PSTakionPackets.buildControl(tag: 0, type: .initChunk, flags: 0, payload: PSTakionPackets.buildInit(initParams))
        let initAckPayload = try await exchangeControl(request: initPacket, expected: .initAck)
        guard initAckPayload.count == PSTakionPackets.initPayloadSize + PSTakionPackets.cookieSize,
              let params = PSTakionPackets.readInit(initAckPayload),
              params.tag != 0,
              params.outboundStreams > 0, params.inboundStreams > 0,
              params.outboundStreams <= Self.streamCount, params.inboundStreams >= Self.streamCount
        else {
            throw ProviderError.sessionFailed("PS5 returned invalid Takion INIT_ACK parameters.")
        }

        stateLock.withLock {
            $0.remoteTag = params.tag
            $0.nextRemoteSeq = params.tag
            $0.lastReceivedMs = Self.nowMs()
        }

        let cookieData = initAckPayload.subdata(in: PSTakionPackets.initPayloadSize ..< initAckPayload.count)
        let cookiePacket = PSTakionPackets.buildControl(tag: params.tag, type: .cookie, flags: 0, payload: cookieData)
        _ = try await exchangeControl(request: cookiePacket, expected: .cookieAck)

        startReceiveLoop()
        startRetransmitLoop()
    }

    public func setCrypt(local: PSGkCrypt, remote: PSGkCrypt) {
        let postponedPackets: [[UInt8]] = stateLock.withLock { state in
            state.localCrypt = local
            state.remoteCrypt = remote
            let copy = state.postponed
            state.postponed.removeAll(keepingCapacity: true)
            return copy
        }
        for var pkt in postponedPackets {
            processIncomingDatagram(&pkt)
        }
    }

    public func sendMessage(type: PSTakionDataType, data: Data, maxChunkData: Int = 1200) async {
        var offset = 0
        var first = true
        repeat {
            let limit = first ? maxChunkData : maxChunkData + 1
            let len = min(limit, max(0, data.count - offset))
            let last = (offset + len) >= data.count
            let chunk = data.subdata(in: offset ..< (offset + len))
            let packet: [UInt8] = stateLock.withLock { state in
                let seq = state.nextLocalSeq
                state.nextLocalSeq &+= 1
                var built = PSTakionPackets.buildControl(
                    tag: state.remoteTag,
                    type: .data,
                    flags: last ? 1 : 0,
                    payload: PSTakionPackets.buildData(
                        sequenceNumber: seq,
                        channel: Self.messageChannel,
                        dataType: first ? type : nil,
                        data: chunk
                    )
                )
                Self.signPacketLocked(&state, packet: &built, keyPosAdvanceSize: len)
                state.unacknowledged[seq] = PendingSend(packet: built, sentAtMs: Self.nowMs(), attempts: 0)
                return built
            }
            sendRaw(packet)
            offset += len
            first = false
        } while offset < data.count
    }

    public func sendFeedback(type: PSTakionPacketType, sequenceNumber: UInt16, countMinusOne: UInt8, payload: Data) {
        var packet = [UInt8](repeating: 0, count: PSTakionPackets.feedbackHeaderSize + payload.count)
        packet[0] = type.rawValue
        PSTakionPackets.writeU16BE(&packet, offset: 1, sequenceNumber)
        packet[3] = countMinusOne
        for i in 0 ..< payload.count {
            packet[PSTakionPackets.feedbackHeaderSize + i] = payload[payload.startIndex + i]
        }

        let built: [UInt8]? = stateLock.withLock { state in
            guard let local = state.localCrypt else { return nil }
            let keyPos = state.localKeyPos
            let advanceSize = payload.count + PSGkCrypt.blockSize
            state.localKeyPos &+= UInt64(advanceSize + (advanceSize % PSGkCrypt.blockSize))
            local.transform(keyPos: keyPos + UInt64(PSGkCrypt.blockSize), data: &packet, range: PSTakionPackets.feedbackHeaderSize ..< packet.count)
            PSTakionPackets.sign(crypt: local, datagram: &packet, keyPos: keyPos)
            return packet
        }
        if let built {
            sendRaw(built)
        }
    }

    public func sendCongestion(received: UInt16, lost: UInt16) {
        var packet = [UInt8](repeating: 0, count: PSTakionPackets.congestionPacketSize)
        packet[0] = PSTakionPacketType.congestion.rawValue
        PSTakionPackets.writeU16BE(&packet, offset: 3, received)
        PSTakionPackets.writeU16BE(&packet, offset: 5, lost)
        stateLock.withLock { state in
            Self.signPacketLocked(&state, packet: &packet, keyPosAdvanceSize: PSTakionPackets.congestionPacketSize)
        }
        sendRaw(packet)
    }

    public func close() {
        let (shouldNotify, directCloseFD) = stateLock.withLock { state -> (Bool, Int32) in
            let was = state.closed
            state.closed = true
            let fd = state.readSourceOwned ? -1 : state.socketFD
            state.socketFD = -1
            return (!was, fd)
        }
        retransmitTask?.cancel()
        retransmitTask = nil
        readSource?.cancel()
        readSource = nil
        connection?.cancel()
        if directCloseFD >= 0 {
            Darwin.close(directCloseFD)
        }
        if shouldNotify {
            delegate?.takionDidClose(reason: nil)
        }
    }

    // MARK: - Private Transport Mechanics

    private func waitReady(timeoutSeconds: TimeInterval) async throws {
        guard let connection else { return }
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            let settled = Mutex(false)
            let timeoutTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(timeoutSeconds))
                if settled.withLock({ let ok = !$0; $0 = true; return ok }) {
                    self?.connection?.cancel()
                    cont.resume(throwing: ProviderError.networkError("Timed out opening UDP 9296 Takion connection."))
                }
            }
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if settled.withLock({ let ok = !$0; $0 = true; return ok }) {
                        timeoutTask.cancel()
                        cont.resume()
                    }
                case let .failed(err):
                    if settled.withLock({ let ok = !$0; $0 = true; return ok }) {
                        timeoutTask.cancel()
                        cont.resume(throwing: ProviderError.networkError("Takion UDP failed: \(err.localizedDescription)"))
                    }
                case .cancelled:
                    if settled.withLock({ let ok = !$0; $0 = true; return ok }) {
                        timeoutTask.cancel()
                        cont.resume(throwing: CancellationError())
                    }
                default:
                    break
                }
            }
            connection.start(queue: queue)
        }
    }

    private func exchangeControl(request: [UInt8], expected: PSTakionChunkType) async throws -> Data {
        for _ in 0 ..< 3 {
            sendRaw(request)
            let deadline = Date().addingTimeInterval(2.0)
            while Date() < deadline {
                let remaining = max(0.05, deadline.timeIntervalSinceNow)
                if let dgram = try? await receiveSingleDatagram(timeoutSeconds: remaining),
                   let chunk = PSTakionPackets.tryParseControl([UInt8](dgram)),
                   chunk.type == expected
                {
                    return chunk.payload
                }
            }
        }
        throw ProviderError.sessionFailed("No Takion handshake response from PlayStation console.")
    }

    private func receiveSingleDatagram(timeoutSeconds: TimeInterval) async throws -> Data {
        guard let connection else {
            let fd = stateLock.withLock { $0.socketFD }
            guard fd >= 0 else {
                throw ProviderError.networkError("Takion UDP socket closed.")
            }
            return try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Data, Error>) in
                DispatchQueue.global(qos: .userInteractive).async {
                    let ms = max(1, Int32(timeoutSeconds * 1000))
                    var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                    let ready = poll(&pfd, 1, ms)
                    if ready <= 0 || (pfd.revents & Int16(POLLIN)) == 0 {
                        cont.resume(throwing: ProviderError.networkError("Takion handshake step timed out."))
                        return
                    }
                    var buf = [UInt8](repeating: 0, count: 4096)
                    let n = recv(fd, &buf, buf.count, 0)
                    if n > 0 {
                        cont.resume(returning: Data(buf[0 ..< n]))
                    } else {
                        cont.resume(throwing: ProviderError.networkError("Takion UDP receive failed."))
                    }
                }
            }
        }
        return try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Data, Error>) in
            let settled = Mutex(false)
            let timeoutTask = Task {
                try? await Task.sleep(for: .seconds(timeoutSeconds))
                if settled.withLock({ let ok = !$0; $0 = true; return ok }) {
                    cont.resume(throwing: ProviderError.networkError("Takion handshake step timed out."))
                }
            }
            connection.receiveMessage { data, _, _, error in
                if settled.withLock({ let ok = !$0; $0 = true; return ok }) {
                    timeoutTask.cancel()
                    if let error { cont.resume(throwing: error) }
                    else { cont.resume(returning: data ?? Data()) }
                }
            }
        }
    }

    private func startReceiveLoop() {
        guard let connection else {
            let fdToRead = stateLock.withLock { st -> Int32 in
                guard !st.closed, st.socketFD >= 0 else { return -1 }
                st.readSourceOwned = true
                return st.socketFD
            }
            guard fdToRead >= 0 else { return }

            let flags = fcntl(fdToRead, F_GETFL, 0)
            if flags >= 0 {
                _ = fcntl(fdToRead, F_SETFL, flags | O_NONBLOCK)
            }

            let src = DispatchSource.makeReadSource(fileDescriptor: fdToRead, queue: queue)
            src.setEventHandler { [weak self] in
                guard let self else { return }
                var buf = [UInt8](repeating: 0, count: 4096)
                while true {
                    let isClosed = self.stateLock.withLock { $0.closed }
                    if isClosed { return }
                    let n = recv(fdToRead, &buf, buf.count, 0)
                    if n > 0 {
                        self.stateLock.withLock { $0.lastReceivedMs = Self.nowMs() }
                        var bytes = Array(buf[0 ..< n])
                        self.processIncomingDatagram(&bytes)
                    } else if n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK) {
                        break
                    } else {
                        self.handleFatalError("Takion UDP receive ended.")
                        return
                    }
                }
            }
            src.setCancelHandler {
                Darwin.close(fdToRead)
            }
            self.readSource = src
            src.resume()
            return
        }
        connection.receiveMessage { [weak self] data, _, _, error in
            guard let self else { return }
            let isClosed = self.stateLock.withLock { $0.closed }
            guard !isClosed else { return }
            if let error {
                self.handleFatalError("Takion receive failed: \(error.localizedDescription)")
                return
            }
            if let data, !data.isEmpty {
                self.stateLock.withLock { $0.lastReceivedMs = Self.nowMs() }
                var bytes = [UInt8](data)
                self.processIncomingDatagram(&bytes)
            }
            self.startReceiveLoop()
        }
    }

    private func startRetransmitLoop() {
        retransmitTask?.cancel()
        retransmitTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(200))
                guard let self else { return }
                let (isClosed, silenceMs, resends) = self.stateLock.withLock { state -> (Bool, UInt64, [[UInt8]]) in
                    if state.closed { return (true, 0, []) }
                    let now = Self.nowMs()
                    let silence = now >= state.lastReceivedMs ? (now - state.lastReceivedMs) : 0
                    var toResend: [[UInt8]] = []
                    for seq in Array(state.unacknowledged.keys) {
                        guard var pending = state.unacknowledged[seq] else { continue }
                        if now &- pending.sentAtMs < 200 { continue }
                        if pending.attempts >= 10 {
                            state.unacknowledged.removeValue(forKey: seq)
                            continue
                        }
                        pending.attempts += 1
                        pending.sentAtMs = now
                        state.unacknowledged[seq] = pending
                        toResend.append(pending.packet)
                    }
                    return (false, silence, toResend)
                }
                if isClosed { return }
                if let timeoutSec = self.silenceTimeoutSeconds,
                   TimeInterval(silenceMs) / 1000.0 >= timeoutSec
                {
                    self.handleFatalError("Lost UDP connection to PlayStation console.")
                    return
                }
                for pkt in resends {
                    self.sendRaw(pkt)
                }
            }
        }
    }

    private func processIncomingDatagram(_ datagram: inout [UInt8]) {
        guard let type = PSTakionPackets.packetType(of: datagram),
              type == .control || type == .video || type == .audio
        else { return }

        var resolvedKeyPos: UInt64 = 0
        enum Disposition { case postponed, reject, proceed(keyPos: UInt64) }
        let disp: Disposition = stateLock.withLock { state in
            guard let remote = state.remoteCrypt else {
                if type != .control {
                    if state.postponed.count < 32 {
                        state.postponed.append(datagram)
                    }
                    return .postponed
                }
                return .proceed(keyPos: 0)
            }
            guard datagram.count >= 0x12,
                  let low = PSTakionPackets.readKeyPosLow(datagram)
            else { return .reject }
            let kp = remoteKeyPosTracker.resolve(low: low)
            guard PSTakionPackets.verify(crypt: remote, datagram: &datagram, keyPos: kp) else {
                return .reject
            }
            remoteKeyPosTracker.commit(kp)
            return .proceed(keyPos: kp)
        }

        switch disp {
        case .postponed, .reject:
            return
        case let .proceed(kp):
            resolvedKeyPos = kp
        }

        if type == .control {
            handleControl(datagram)
        } else {
            delegate?.takionDidReceiveAVPacket(datagram, keyPos: resolvedKeyPos)
        }
    }

    private func handleControl(_ datagram: [UInt8]) {
        guard let chunk = PSTakionPackets.tryParseControl(datagram) else { return }
        switch chunk.type {
        case .data where chunk.payload.count >= PSTakionPackets.dataHeaderSize:
            let seq = chunk.payload.readUInt32BE(at: 0)
            var delivered: [(PSTakionDataType, Data)] = []
            var ackSeqToSend: UInt32?

            stateLock.withLock { state in
                let distance = Int32(bitPattern: seq &- state.nextRemoteSeq)
                if distance < 0 {
                    ackSeqToSend = state.nextRemoteSeq &- 1
                    return
                }
                if distance < 16 {
                    if state.reorder[seq] == nil {
                        state.reorder[seq] = chunk.payload
                    }
                } else {
                    state.reorder.removeAll(keepingCapacity: true)
                    state.nextRemoteSeq = seq
                    state.reorder[seq] = chunk.payload
                }

                func drainOrdered() {
                    while let nextPayload = state.reorder.removeValue(forKey: state.nextRemoteSeq) {
                        if let dtype = PSTakionDataType(rawValue: nextPayload[nextPayload.startIndex + 8]) {
                            delivered.append((dtype, Data(nextPayload.dropFirst(PSTakionPackets.dataHeaderSize))))
                        }
                        state.nextRemoteSeq &+= 1
                        ackSeqToSend = state.nextRemoteSeq &- 1
                        state.gapSinceMs = 0
                    }
                }

                drainOrdered()
                if ackSeqToSend == nil, !state.reorder.isEmpty {
                    let now = Self.nowMs()
                    if state.gapSinceMs == 0 {
                        state.gapSinceMs = now
                    } else if now &- state.gapSinceMs > 500,
                              let earliest = state.reorder.keys.min(by: { Int32(bitPattern: $0 &- $1) < 0 })
                    {
                        state.nextRemoteSeq = earliest
                        state.gapSinceMs = 0
                        drainOrdered()
                    }
                }
            }

            for (dtype, body) in delivered {
                delegate?.takionDidReceiveData(type: dtype, data: body)
            }
            if let ackSeq = ackSeqToSend {
                sendAck(sequence: ackSeq)
            }

        case .dataAck where chunk.payload.count >= PSTakionPackets.dataAckPayloadSize:
            let cumulative = chunk.payload.readUInt32BE(at: 0)
            stateLock.withLock { state in
                for seq in Array(state.unacknowledged.keys) where Int32(bitPattern: cumulative &- seq) >= 0 {
                    state.unacknowledged.removeValue(forKey: seq)
                }
            }

        default:
            break
        }
    }

    private func sendAck(sequence: UInt32) {
        let packet: [UInt8] = stateLock.withLock { state in
            var built = PSTakionPackets.buildControl(
                tag: state.remoteTag,
                type: .dataAck,
                flags: 0,
                payload: PSTakionPackets.buildDataAck(cumulativeSequenceNumber: sequence, receiveWindow: Self.receiveWindow)
            )
            Self.signPacketLocked(&state, packet: &built, keyPosAdvanceSize: built.count)
            return built
        }
        sendRaw(packet)
    }

    private func sendRaw(_ bytes: [UInt8]) {
        if let connection {
            connection.send(content: Data(bytes), completion: .idempotent)
            return
        }
        stateLock.withLock { st in
            guard !st.closed, st.socketFD >= 0 else { return }
            bytes.withUnsafeBytes { raw in
                if let base = raw.baseAddress {
                    _ = Darwin.send(st.socketFD, base, raw.count, 0)
                }
            }
        }
    }

    private func handleFatalError(_ reason: String) {
        let (shouldNotify, directCloseFD) = stateLock.withLock { state -> (Bool, Int32) in
            let was = state.closed
            state.closed = true
            let fd = state.readSourceOwned ? -1 : state.socketFD
            state.socketFD = -1
            return (!was, fd)
        }
        retransmitTask?.cancel()
        retransmitTask = nil
        readSource?.cancel()
        readSource = nil
        connection?.cancel()
        if directCloseFD >= 0 {
            Darwin.close(directCloseFD)
        }
        if shouldNotify {
            takionLog.error("Takion closed: \(reason)")
            delegate?.takionDidClose(reason: reason)
        }
    }

    private static func signPacketLocked(_ state: inout State, packet: inout [UInt8], keyPosAdvanceSize: Int) {
        guard let local = state.localCrypt else {
            if let type = PSTakionPackets.packetType(of: packet),
               let layout = PSTakionPackets.authLayout(for: type)
            {
                PSTakionPackets.writeU32BE(&packet, offset: layout.keyPosOffset, 0)
            }
            return
        }
        let keyPos = state.localKeyPos
        state.localKeyPos &+= UInt64(keyPosAdvanceSize + (keyPosAdvanceSize % PSGkCrypt.blockSize))
        PSTakionPackets.sign(crypt: local, datagram: &packet, keyPos: keyPos)
    }

    private static func nowMs() -> UInt64 {
        DispatchTime.now().uptimeNanoseconds / 1_000_000
    }
}
