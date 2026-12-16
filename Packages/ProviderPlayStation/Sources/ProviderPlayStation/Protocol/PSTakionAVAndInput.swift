import Foundation
import PrismCore
import Synchronization

// MARK: - AV Packet Parser (Takion v12, 11-video.md / 12-audio.md)

public struct PSAvPacket: Equatable, Sendable {
    public static let opusCodec: UInt8 = 5
    private static let naluInfoSize = 3

    public let isVideo: Bool
    public let packetIndex: UInt16
    public let frameIndex: UInt16
    public let unitIndex: Int
    public let unitsTotal: Int
    public let fecUnits: Int
    public let sourceUnits: Int
    public let unitSize: Int
    public let codec: UInt8
    public let adaptiveStreamIndex: Int
    public let isHaptics: Bool
    public let payloadOffset: Int

    public static func parse(datagram: [UInt8]) -> PSAvPacket? {
        guard datagram.count >= 0x14,
              let type = PSTakionPackets.packetType(of: datagram),
              type == .video || type == .audio
        else { return nil }

        let isVideo = (type == .video)
        let hasNaluInfo = (datagram[0] & 0x10) != 0
        let units = PSTakionPackets.readU32BE(datagram, offset: 5)

        let unitIndex: Int
        let total: Int
        let fec: Int
        var source = 0
        var unitSize = 0
        var adaptive = 0
        var isHaptics = false
        let payloadOffset: Int

        if isVideo {
            unitIndex = Int((units >> 21) & 0x7FF)
            total = Int((units >> 10) & 0x7FF) + 1
            fec = Int(units & 0x3FF)
            guard datagram.count > 0x14 else { return nil }
            adaptive = Int(datagram[0x14] >> 5)
            payloadOffset = 0x15 + (hasNaluInfo ? naluInfoSize : 0)
            source = total - fec
        } else {
            unitIndex = Int((units >> 24) & 0xFF)
            total = Int((units >> 16) & 0xFF) + 1
            unitSize = Int((units >> 8) & 0xFF)
            fec = Int((units >> 4) & 0x0F)
            source = Int(units & 0x0F)
            let hapticsOffset = 0x13 + (hasNaluInfo ? naluInfoSize : 0)
            guard datagram.count > hapticsOffset else { return nil }
            isHaptics = (datagram[hapticsOffset] == 0x02)
            payloadOffset = hapticsOffset + 1
        }

        guard payloadOffset <= datagram.count, source > 0 else { return nil }
        return PSAvPacket(
            isVideo: isVideo,
            packetIndex: PSTakionPackets.readU16BE(datagram, offset: 1),
            frameIndex: PSTakionPackets.readU16BE(datagram, offset: 3),
            unitIndex: unitIndex,
            unitsTotal: total,
            fecUnits: fec,
            sourceUnits: source,
            unitSize: unitSize,
            codec: datagram[9],
            adaptiveStreamIndex: adaptive,
            isHaptics: isHaptics,
            payloadOffset: payloadOffset
        )
    }
}

// MARK: - GF(2^8) & Cauchy Reed-Solomon FEC

public enum PSGF256 {
    private static let polynomial = 0x11D

    private static let tables: (exp: [UInt8], log: [UInt8]) = {
        var exp = [UInt8](repeating: 0, count: 512)
        var log = [UInt8](repeating: 0, count: 256)
        var x = 1
        for i in 0 ..< 255 {
            exp[i] = UInt8(x)
            log[x] = UInt8(i)
            x <<= 1
            if x >= 256 { x ^= polynomial }
        }
        for i in 255 ..< 512 {
            exp[i] = exp[i - 255]
        }
        return (exp, log)
    }()

    public static func multiply(_ a: UInt8, _ b: UInt8) -> UInt8 {
        if a == 0 || b == 0 { return 0 }
        return tables.exp[Int(tables.log[Int(a)]) + Int(tables.log[Int(b)])]
    }

    public static func inverse(_ a: UInt8) -> UInt8 {
        precondition(a != 0, "Division by zero in GF(2^8)")
        return tables.exp[255 - Int(tables.log[Int(a)])]
    }

    public static func divide(_ a: UInt8, _ b: UInt8) -> UInt8 {
        multiply(a, inverse(b))
    }

    public static func multiplyAdd(destination: inout [UInt8], source: [UInt8], factor: UInt8) {
        guard factor != 0 else { return }
        let logFactor = Int(tables.log[Int(factor)])
        let exp = tables.exp
        let log = tables.log
        let n = min(destination.count, source.count)
        for i in 0 ..< n {
            let v = source[i]
            if v != 0 {
                destination[i] ^= exp[Int(log[Int(v)]) + logFactor]
            }
        }
    }
}

public enum PSCauchyFEC {
    public static func coefficient(row i: Int, column j: Int, codingUnits m: Int) -> UInt8 {
        PSGF256.inverse(UInt8(i ^ (m + j)))
    }

    public static func encode(units: inout [[UInt8]], sourceCount k: Int, codingCount m: Int) {
        for i in 0 ..< m {
            let len = units[k + i].count
            units[k + i] = [UInt8](repeating: 0, count: len)
            for j in 0 ..< k {
                PSGF256.multiplyAdd(destination: &units[k + i], source: units[j], factor: coefficient(row: i, column: j, codingUnits: m))
            }
        }
    }

    public static func decode(units: inout [[UInt8]], present: [Bool], sourceCount k: Int, codingCount m: Int) -> Bool {
        let missing = (0 ..< k).filter { !present[$0] }
        if missing.isEmpty { return true }

        let available = (0 ..< (k + m)).filter { present[$0] }
        guard available.count >= k else { return false }
        let chosen = Array(available.prefix(k))

        var matrix = Array(repeating: Array(repeating: UInt8(0), count: k), count: k)
        for row in 0 ..< k {
            let unit = chosen[row]
            for col in 0 ..< k {
                matrix[row][col] = unit < k
                    ? (unit == col ? 1 : 0)
                    : coefficient(row: unit - k, column: col, codingUnits: m)
            }
        }

        guard let inv = invert(matrix: matrix, size: k) else { return false }
        let unitSize = units[0].count
        for j in missing {
            var recovered = [UInt8](repeating: 0, count: unitSize)
            for row in 0 ..< k {
                PSGF256.multiplyAdd(destination: &recovered, source: units[chosen[row]], factor: inv[j][row])
            }
            units[j] = recovered
        }
        return true
    }

    private static func invert(matrix: [[UInt8]], size: Int) -> [[UInt8]]? {
        var a = matrix
        var inverse = Array(repeating: Array(repeating: UInt8(0), count: size), count: size)
        for i in 0 ..< size { inverse[i][i] = 1 }

        for col in 0 ..< size {
            var pivot = col
            while pivot < size && a[pivot][col] == 0 {
                pivot += 1
            }
            guard pivot < size else { return nil }
            if pivot != col {
                a.swapAt(pivot, col)
                inverse.swapAt(pivot, col)
            }
            let scale = PSGF256.inverse(a[col][col])
            for c in 0 ..< size {
                a[col][c] = PSGF256.multiply(a[col][c], scale)
                inverse[col][c] = PSGF256.multiply(inverse[col][c], scale)
            }
            for row in 0 ..< size where row != col {
                let factor = a[row][col]
                guard factor != 0 else { continue }
                for c in 0 ..< size {
                    a[row][c] ^= PSGF256.multiply(a[col][c], factor)
                    inverse[row][c] ^= PSGF256.multiply(inverse[col][c], factor)
                }
            }
        }
        return inverse
    }
}

// MARK: - Video Frame Reassembly (`11-video.md`)

public final class PSVideoReceiver {
    public struct StreamProfile: Sendable {
        public let width: Int
        public let height: Int
        public let videoHeader: Data

        public init(width: Int, height: Int, videoHeader: Data) {
            self.width = width
            self.height = height
            self.videoHeader = videoHeader
        }
    }

    public typealias FrameHandler = (_ frame: Data, _ profile: StreamProfile, _ recoveredWithFEC: Bool) -> Void
    public typealias CorruptHandler = (_ first: UInt16, _ last: UInt16) -> Void

    private static let paddingFieldSize = 2
    private let profiles: [StreamProfile]
    private let onFrame: FrameHandler
    private let onCorrupt: CorruptHandler

    private var slots: [[UInt8]] = []
    private var lengths: [Int] = []
    private var present: [Bool] = []
    private var active = false
    private var currentFrame: Int = -1
    private var lastHandled: UInt16 = 0
    private var flushedCurrent = false
    private var sourceUnits = 0
    private var fecUnits = 0
    private var count = 0
    private var unitSize = 0
    private var sourceReceived = 0
    private var currentProfile = -1
    private var headerPending = false

    public private(set) var framesLost: Int = 0
    public private(set) var receivedPacketCount: Int = 0
    public private(set) var lostPacketCount: Int = 0
    private var lastPacketSeq: UInt16?

    public init(profiles: [StreamProfile], onFrame: @escaping FrameHandler, onCorrupt: @escaping CorruptHandler) {
        self.profiles = profiles
        self.onFrame = onFrame
        self.onCorrupt = onCorrupt
    }

    public func takePacketStatsSnapshot() -> (received: UInt16, lost: UInt16) {
        let r = receivedPacketCount
        let l = lostPacketCount
        receivedPacketCount = 0
        lostPacketCount = 0
        let total = r + l
        if total > 0 && Double(l) / Double(total) > 0.05 {
            let cappedLost = Int(Double(total) * 0.05)
            return (UInt16(min(total - cappedLost, Int(UInt16.max))), UInt16(min(cappedLost, Int(UInt16.max))))
        }
        return (UInt16(min(r, Int(UInt16.max))), UInt16(min(l, Int(UInt16.max))))
    }

    public func onPacket(_ packet: PSAvPacket, unitData: [UInt8]) {
        receivedPacketCount += 1
        if let prev = lastPacketSeq {
            let gap = Int(Int16(bitPattern: packet.packetIndex &- prev)) - 1
            if gap > 0 { lostPacketCount += gap }
        }
        lastPacketSeq = packet.packetIndex

        let frame = packet.frameIndex
        if currentFrame >= 0 && Self.isBefore(frame, UInt16(currentFrame)) {
            return
        }
        if packet.adaptiveStreamIndex != currentProfile {
            guard packet.adaptiveStreamIndex < profiles.count else { return }
            currentProfile = packet.adaptiveStreamIndex
            headerPending = true
        }
        if currentFrame < 0 || Self.isBefore(UInt16(currentFrame), frame) {
            startFrame(frame: frame, packet: packet, unitData: unitData)
        }
        addUnit(packet: packet, unitData: unitData)

        if !flushedCurrent && (sourceReceived == sourceUnits || packet.unitIndex == packet.unitsTotal - 1) {
            flushCurrent()
        }
    }

    private func startFrame(frame: UInt16, packet: PSAvPacket, unitData: [UInt8]) {
        if currentFrame >= 0 && !flushedCurrent {
            flushCurrent()
        }
        let first = currentFrame < 0
        let expected = lastHandled &+ 1
        if !first && Self.isBefore(expected, frame) {
            framesLost += Int(frame &- expected)
            onCorrupt(expected, frame &- 1)
            lastHandled = frame &- 1
        }
        currentFrame = Int(frame)
        flushedCurrent = false
        if first {
            lastHandled = frame &- 1
        }

        var uSize = unitData.count
        if packet.unitIndex < packet.sourceUnits && unitData.count >= Self.paddingFieldSize {
            uSize += Int(PSTakionPackets.readU16BE(unitData, offset: 0))
        }
        sourceUnits = packet.sourceUnits
        fecUnits = packet.fecUnits
        count = packet.sourceUnits + packet.fecUnits
        unitSize = max(uSize, 1)
        sourceReceived = 0
        if slots.count < count {
            slots = Array(repeating: [], count: count)
            lengths = Array(repeating: 0, count: count)
            present = Array(repeating: false, count: count)
        } else {
            for i in 0 ..< count { present[i] = false }
        }
        active = true
    }

    private func addUnit(packet: PSAvPacket, unitData: [UInt8]) {
        let index = packet.unitIndex
        guard active, index < count, !present[index], !unitData.isEmpty, unitData.count <= unitSize else { return }
        if slots[index].count < unitSize {
            slots[index] = [UInt8](repeating: 0, count: unitSize)
        }
        for i in 0 ..< unitData.count {
            slots[index][i] = unitData[i]
        }
        if unitData.count < unitSize {
            for i in unitData.count ..< unitSize {
                slots[index][i] = 0
            }
        }
        lengths[index] = unitData.count
        present[index] = true
        if index < sourceUnits {
            sourceReceived += 1
        }
    }

    private func flushCurrent() {
        flushedCurrent = true
        guard active else { return }
        active = false
        let firstUnreported = lastHandled &+ 1
        lastHandled = UInt16(currentFrame)

        var recovered = false
        if sourceReceived < sourceUnits {
            guard tryRecover() else {
                framesLost += 1
                onCorrupt(firstUnreported, UInt16(currentFrame))
                return
            }
            recovered = true
        }

        var accessUnit = Data()
        if headerPending, currentProfile >= 0, currentProfile < profiles.count {
            accessUnit.append(profiles[currentProfile].videoHeader)
            headerPending = false
        }
        for i in 0 ..< sourceUnits {
            let len = lengths[i] - Self.paddingFieldSize
            if len > 0 {
                accessUnit.append(contentsOf: slots[i][Self.paddingFieldSize ..< (Self.paddingFieldSize + len)])
            }
        }
        let profile = (currentProfile >= 0 && currentProfile < profiles.count)
            ? profiles[currentProfile]
            : StreamProfile(width: 1920, height: 1080, videoHeader: Data())
        onFrame(accessUnit, profile, recovered)
    }

    private func tryRecover() -> Bool {
        var unitSlice = Array(slots[0 ..< count].map { Array($0.prefix(unitSize)) })
        let presentSlice = Array(present[0 ..< count])
        guard PSCauchyFEC.decode(units: &unitSlice, present: presentSlice, sourceCount: sourceUnits, codingCount: fecUnits) else {
            return false
        }
        for i in 0 ..< sourceUnits where !present[i] {
            slots[i] = unitSlice[i]
            let padding = Int(PSTakionPackets.readU16BE(unitSlice[i], offset: 0))
            guard padding < unitSize else { return false }
            lengths[i] = unitSize - padding
        }
        return true
    }

    private static func isBefore(_ a: UInt16, _ b: UInt16) -> Bool {
        Int16(bitPattern: a &- b) < 0
    }
}

// MARK: - Audio Receiver (`12-audio.md`)

public struct PSAudioFormat: Equatable, Sendable {
    public let channels: Int
    public let bitsPerSample: Int
    public let sampleRate: Int
    public let frameSize: Int

    public static func parse(_ header: Data) -> PSAudioFormat? {
        guard header.count >= 14 else { return nil }
        return PSAudioFormat(
            channels: Int(header[header.startIndex]),
            bitsPerSample: Int(header[header.startIndex + 1]),
            sampleRate: Int(header.readUInt32BE(at: 2)),
            frameSize: Int(header.readUInt32BE(at: 6))
        )
    }
}

public final class PSAudioReceiver {
    private var audioStarted = false
    private var audioLast: UInt16 = 0
    private var hapticsStarted = false
    private var hapticsLast: UInt16 = 0

    public init() {}

    public func processPacket(
        _ packet: PSAvPacket,
        payload: [UInt8],
        onAudioFrame: (_ frameIndex: UInt16, _ opusUnit: Data) -> Void
    ) {
        guard packet.codec == PSAvPacket.opusCodec,
              packet.unitSize > 0,
              packet.unitsTotal <= 64,
              packet.sourceUnits + packet.fecUnits == packet.unitsTotal,
              payload.count == packet.unitSize * packet.unitsTotal
        else { return }

        let started = packet.isHaptics ? hapticsStarted : audioStarted
        let last = packet.isHaptics ? hapticsLast : audioLast

        var entries: [(index: UInt16, unit: Int)] = []
        entries.reserveCapacity(packet.unitsTotal)
        for unit in 0 ..< packet.unitsTotal {
            let signedIndex: Int = if unit < packet.sourceUnits {
                Int(packet.frameIndex) + unit
            } else {
                Int(packet.frameIndex) - packet.fecUnits + (unit - packet.sourceUnits)
            }
            if !started && signedIndex < 0 {
                continue
            }
            entries.append((UInt16(truncatingIfNeeded: signedIndex), unit))
        }

        entries.sort { Int16(bitPattern: $0.index &- $1.index) < 0 }

        var curStarted = started
        var curLast = last
        for (idx, unit) in entries {
            if curStarted && Int16(bitPattern: idx &- curLast) <= 0 {
                continue
            }
            curStarted = true
            curLast = idx
            if !packet.isHaptics {
                let start = unit * packet.unitSize
                onAudioFrame(idx, Data(payload[start ..< (start + packet.unitSize)]))
            }
        }

        if packet.isHaptics {
            hapticsStarted = curStarted
            hapticsLast = curLast
        } else {
            audioStarted = curStarted
            audioLast = curLast
        }
    }
}

// MARK: - Takion Controller Input & Feedback (`13-input.md`)

public enum PSFeedbackEncoder {
    public static let stateSize = 0x1C
    private static let gyroRange: Float = 30.0
    private static let accelRange: Float = 5.0
    private static let quatLimit: Float = 0.70710677

    public static func compressQuaternion(x: Float, y: Float, z: Float, w: Float) -> UInt32 {
        let q = [x, y, z, w]
        var largest = 0
        for i in 1 ..< 4 where abs(q[i]) > abs(q[largest]) {
            largest = i
        }
        var result: UInt32 = (q[largest] < 0 ? 1 : 0) | (UInt32(largest) << 1)
        var field = 0
        for i in 0 ..< 4 where i != largest {
            let clamped = min(max(q[i], -quatLimit), quatLimit) + quatLimit
            let quantized = UInt32(clamped * (Float(0x1FF) / (2.0 * quatLimit)))
            result |= quantized << (3 + field * 9)
            field += 1
        }
        return result
    }

    public static func encodeState(from state: GamepadInputState) -> Data {
        var out = [UInt8](repeating: 0, count: stateSize)
        out[0] = 0xA0
        if state.hasMotionData {
            writeScaledLE(&out, offset: 0x01, value: state.gyroX, range: gyroRange)
            writeScaledLE(&out, offset: 0x03, value: state.gyroY, range: gyroRange)
            writeScaledLE(&out, offset: 0x05, value: state.gyroZ, range: gyroRange)
            writeScaledLE(&out, offset: 0x07, value: state.accelX, range: accelRange)
            writeScaledLE(&out, offset: 0x09, value: state.accelY, range: accelRange)
            writeScaledLE(&out, offset: 0x0B, value: state.accelZ, range: accelRange)
            let qBits = compressQuaternion(x: state.quatX, y: state.quatY, z: state.quatZ, w: state.quatW).littleEndian
            withUnsafeBytes(of: qBits) { raw in
                for i in 0 ..< 4 { out[0x0D + i] = raw[i] }
            }
        } else {
            writeScaledLE(&out, offset: 0x01, value: 0, range: gyroRange)
            writeScaledLE(&out, offset: 0x03, value: 0, range: gyroRange)
            writeScaledLE(&out, offset: 0x05, value: 0, range: gyroRange)
            writeScaledLE(&out, offset: 0x07, value: 0, range: accelRange)
            writeScaledLE(&out, offset: 0x09, value: 1, range: accelRange)
            writeScaledLE(&out, offset: 0x0B, value: 0, range: accelRange)
            let qBits = compressQuaternion(x: 0, y: 0, z: 0, w: 1).littleEndian
            withUnsafeBytes(of: qBits) { raw in
                for i in 0 ..< 4 { out[0x0D + i] = raw[i] }
            }
        }

        writeInt16BE(&out, offset: 0x11, toSignedAxis(state.leftStickX))
        writeInt16BE(&out, offset: 0x13, toSignedAxis(-state.leftStickY))
        writeInt16BE(&out, offset: 0x15, toSignedAxis(state.rightStickX))
        writeInt16BE(&out, offset: 0x17, toSignedAxis(-state.rightStickY))
        out[0x19] = 0
        out[0x1A] = 0
        out[0x1B] = 1
        return Data(out)
    }

    public static func diffHistoryEvents(from previous: GamepadInputState, to current: GamepadInputState) -> [Data] {
        var events: [Data] = []
        let mappings: [(mask: GamepadButtonMask, pressed: [UInt8], released: [UInt8])] = [
            (.dpadUp, [0x80, 0x80, 0xFF], [0x80, 0x80, 0x00]),
            (.dpadDown, [0x80, 0x81, 0xFF], [0x80, 0x81, 0x00]),
            (.dpadLeft, [0x80, 0x82, 0xFF], [0x80, 0x82, 0x00]),
            (.dpadRight, [0x80, 0x83, 0xFF], [0x80, 0x83, 0x00]),
            (.leftShoulder, [0x80, 0x84, 0xFF], [0x80, 0x84, 0x00]),
            (.rightShoulder, [0x80, 0x85, 0xFF], [0x80, 0x85, 0x00]),
            (.south, [0x80, 0x88, 0xFF], [0x80, 0x88, 0x00]),
            (.east, [0x80, 0x89, 0xFF], [0x80, 0x89, 0x00]),
            (.west, [0x80, 0x8A, 0xFF], [0x80, 0x8A, 0x00]),
            (.north, [0x80, 0x8B, 0xFF], [0x80, 0x8B, 0x00]),
            (.start, [0x80, 0xAC], [0x80, 0x8C]),
            (.back, [0x80, 0xAD], [0x80, 0x8D]),
            (.guide, [0x80, 0xAE], [0x80, 0x8E]),
            (.leftThumb, [0x80, 0xAF], [0x80, 0x8F]),
            (.rightThumb, [0x80, 0xB0], [0x80, 0x90]),
            (.touchpad, [0x80, 0xB1], [0x80, 0x91]),
        ]

        // Releases first
        for m in mappings where previous.buttons.contains(m.mask) && !current.buttons.contains(m.mask) {
            events.append(Data(m.released))
        }
        // Presses
        for m in mappings where !previous.buttons.contains(m.mask) && current.buttons.contains(m.mask) {
            events.append(Data(m.pressed))
        }
        // Analog triggers
        let prevL2 = UInt8(min(max(previous.leftTrigger * 255.0, 0), 255))
        let currL2 = UInt8(min(max(current.leftTrigger * 255.0, 0), 255))
        if prevL2 != currL2 {
            events.append(Data([0x80, 0x86, currL2]))
        }
        let prevR2 = UInt8(min(max(previous.rightTrigger * 255.0, 0), 255))
        let currR2 = UInt8(min(max(current.rightTrigger * 255.0, 0), 255))
        if prevR2 != currR2 {
            events.append(Data([0x80, 0x87, currR2]))
        }
        return events
    }

    public static func decodeTakionRumble(_ data: Data) -> HapticCommand? {
        guard data.count >= 3 else { return nil }
        return HapticCommand(
            controllerIndex: 0,
            leftMotor: Float(data[data.startIndex + 1]) / 255.0,
            rightMotor: Float(data[data.startIndex + 2]) / 255.0
        )
    }

    private static func toSignedAxis(_ normalized: Float) -> Int16 {
        let clamped = min(max(normalized, -1.0), 1.0)
        return Int16(clamping: Int((clamped * 32767.0).rounded()))
    }

    private static func writeScaledLE(_ out: inout [UInt8], offset: Int, value: Float, range: Float) {
        let normalized = (min(max(value, -range), range) + range) / (2.0 * range)
        let encoded = UInt16(normalized * Float(UInt16.max)).littleEndian
        out[offset] = UInt8(encoded & 0xFF)
        out[offset + 1] = UInt8((encoded >> 8) & 0xFF)
    }

    private static func writeInt16BE(_ out: inout [UInt8], offset: Int, _ val: Int16) {
        let u = UInt16(bitPattern: val)
        out[offset] = UInt8((u >> 8) & 0xFF)
        out[offset + 1] = UInt8(u & 0xFF)
    }
}

public final class PSFeedbackSender: @unchecked Sendable {
    private static let tailResendDelaysMs: [UInt64] = [20, 50, 100, 200]
    private weak var takion: PSTakionConnection?

    private struct State {
        var current = GamepadInputState()
        var previous = GamepadInputState()
        var stateSeq: UInt16 = 0
        var historySeq: UInt16 = 0
        var lastStateSentMs: UInt64 = 0
        var historyRing: [(seq: UInt16, event: Data)] = []
        var lastHistoryPayload: Data?
        var lastHistoryHeader: (seq: UInt16, countMinusOne: UInt8) = (0, 0)
        var lastHistorySentMs: UInt64 = 0
        var tailResendIndex: Int = 4
        var dirtyState = false
    }

    private let stateLock = Mutex(State())
    private var senderTask: Task<Void, Never>?

    public init(takion: PSTakionConnection) {
        self.takion = takion
    }

    public func start() {
        senderTask?.cancel()
        senderTask = Task { [weak self] in
            while !Task.isCancelled {
                self?.tick()
                try? await Task.sleep(for: .milliseconds(8))
            }
        }
    }

    public func stop() {
        senderTask?.cancel()
        senderTask = nil
    }

    public func update(_ newState: GamepadInputState) {
        stateLock.withLock { st in
            let prev = st.current
            st.current = newState
            if abs(newState.leftStickX - prev.leftStickX) > 0.002
                || abs(newState.leftStickY - prev.leftStickY) > 0.002
                || abs(newState.rightStickX - prev.rightStickX) > 0.002
                || abs(newState.rightStickY - prev.rightStickY) > 0.002
            {
                st.dirtyState = true
            }

            let events = PSFeedbackEncoder.diffHistoryEvents(from: prev, to: newState)
            if !events.isEmpty {
                for ev in events {
                    let seq = st.historySeq
                    st.historySeq &+= 1
                    st.historyRing.insert((seq, ev), at: 0)
                    if st.historyRing.count > 16 {
                        st.historyRing.removeLast(st.historyRing.count - 16)
                    }
                }
                let newest = Array(st.historyRing.prefix(8))
                var payload = Data()
                for item in newest { payload.append(item.event) }
                st.lastHistoryPayload = payload
                st.lastHistoryHeader = (newest[0].seq, UInt8(newest.count - 1))
                st.lastHistorySentMs = 0
                st.tailResendIndex = -1 // Trigger immediate send + 4 tail resends
            }
        }
    }

    private func tick() {
        guard let takion else { return }
        let now = DispatchTime.now().uptimeNanoseconds / 1_000_000

        var stateToSend: (seq: UInt16, payload: Data)?
        var historyToSend: (seq: UInt16, countMinusOne: UInt8, payload: Data)?

        stateLock.withLock { st in
            let sinceState = now >= st.lastStateSentMs ? (now - st.lastStateSentMs) : 0
            if (st.dirtyState && sinceState >= 8) || sinceState >= 200 {
                stateToSend = (st.stateSeq, PSFeedbackEncoder.encodeState(from: st.current))
                st.stateSeq &+= 1
                st.dirtyState = false
                st.lastStateSentMs = now
            }

            if let histPayload = st.lastHistoryPayload {
                if st.tailResendIndex == -1 {
                    historyToSend = (st.lastHistoryHeader.seq, st.lastHistoryHeader.countMinusOne, histPayload)
                    st.lastHistorySentMs = now
                    st.tailResendIndex = 0
                } else if st.tailResendIndex < Self.tailResendDelaysMs.count {
                    let sinceHist = now >= st.lastHistorySentMs ? (now - st.lastHistorySentMs) : 0
                    if sinceHist >= Self.tailResendDelaysMs[st.tailResendIndex] {
                        historyToSend = (st.lastHistoryHeader.seq, st.lastHistoryHeader.countMinusOne, histPayload)
                        st.tailResendIndex += 1
                    }
                }
            }
        }

        if let s = stateToSend {
            takion.sendFeedback(type: .feedbackState, sequenceNumber: s.seq, countMinusOne: 0, payload: s.payload)
        }
        if let h = historyToSend {
            takion.sendFeedback(type: .feedbackHistory, sequenceNumber: h.seq, countMinusOne: h.countMinusOne, payload: h.payload)
        }
    }
}
