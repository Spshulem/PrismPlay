import Foundation
import PrismCore

public nonisolated enum GFNInputCodec {
    public static func encodeHeartbeat() -> Data {
        var data = Data(count: 4)
        var val = UInt32(2).littleEndian
        withUnsafeBytes(of: &val) { data.replaceSubrange(0 ..< 4, with: $0) }
        return data
    }

    public static func encodeHapticsEnabled(_ enabled: Bool) -> Data {
        var data = Data(count: 6)
        writeUInt32LE(13, into: &data, at: 0)
        writeUInt16BE(enabled ? 1 : 0, into: &data, at: 4)
        return data
    }

    public static func encodeGamepad(_ state: GamepadInputState, timestampUs: UInt64 = UInt64(Date().timeIntervalSince1970 * 1_000_000)) -> Data {
        var data = Data(count: 38)
        writeUInt32LE(12, into: &data, at: 0)
        writeUInt16LE(26, into: &data, at: 4)
        writeUInt16LE(UInt16(state.controllerIndex & 3), into: &data, at: 6)
        let bitmap: UInt16 = (1 << (state.controllerIndex & 3)) | (1 << ((state.controllerIndex & 3) + 8))
        writeUInt16LE(bitmap, into: &data, at: 8)
        writeUInt16LE(20, into: &data, at: 10)
        writeUInt16LE(state.buttons.rawValue, into: &data, at: 12)
        data[14] = UInt8(clamping: Int(state.leftTrigger * 255))
        data[15] = UInt8(clamping: Int(state.rightTrigger * 255))
        writeInt16LE(scaleAxis(state.leftStickX), into: &data, at: 16)
        writeInt16LE(scaleAxis(state.leftStickY), into: &data, at: 18)
        writeInt16LE(scaleAxis(state.rightStickX), into: &data, at: 20)
        writeInt16LE(scaleAxis(state.rightStickY), into: &data, at: 22)
        data[26] = 0x55
        writeUInt64LE(timestampUs, into: &data, at: 30)
        return data
    }

    public static func encodeMouseEvent(_ event: MouseInputEvent, timestampUs: UInt64 = UInt64(Date().timeIntervalSince1970 * 1_000_000)) -> Data {
        switch event {
        case let .relativeMove(dx, dy):
            var data = Data(count: 22)
            writeUInt32LE(7, into: &data, at: 0)
            writeInt16BE(dx, into: &data, at: 4)
            writeInt16BE(dy, into: &data, at: 6)
            writeUInt64BE(timestampUs, into: &data, at: 14)
            return data
        case let .button(index, isDown):
            var data = Data(count: 18)
            writeUInt32LE(isDown ? 8 : 9, into: &data, at: 0)
            data[4] = index
            writeUInt64BE(timestampUs, into: &data, at: 10)
            return data
        case let .wheel(deltaY):
            var data = Data(count: 22)
            writeUInt32LE(10, into: &data, at: 0)
            writeInt16BE(deltaY, into: &data, at: 6)
            writeUInt64BE(timestampUs, into: &data, at: 14)
            return data
        }
    }

    public static func encodeKeyboardEvent(_ event: KeyboardInputEvent, timestampUs: UInt64 = UInt64(Date().timeIntervalSince1970 * 1_000_000)) -> Data {
        var data = Data(count: 18)
        writeUInt32LE(event.isDown ? 3 : 4, into: &data, at: 0)
        var mods: UInt16 = 0
        if event.shift { mods |= 0x01 }
        if event.control { mods |= 0x02 }
        if event.alt { mods |= 0x04 }
        writeUInt16BE(event.hidUsageCode, into: &data, at: 4)
        writeUInt16BE(mods, into: &data, at: 6)
        writeUInt16BE(event.hidUsageCode, into: &data, at: 8)
        writeUInt64BE(timestampUs, into: &data, at: 10)
        return data
    }

    public static func decodeRumble(_ data: Data) -> HapticCommand? {
        let b = [UInt8](data)
        guard b.count >= 10 else { return nil }
        let firstWord = UInt16(b[0]) | (UInt16(b[1]) << 8)
        let offset = firstWord == 267 ? 2 : ((firstWord & 0xFF) == 0x22 ? 5 : 0)
        guard b.count >= offset + 10 else { return nil }
        let kind = UInt16(b[offset]) | (UInt16(b[offset + 1]) << 8)
        let length = UInt16(b[offset + 2]) | (UInt16(b[offset + 3]) << 8)
        guard kind == 1, length >= 6 else { return nil }
        let controllerId = Int(UInt16(b[offset + 4]) | (UInt16(b[offset + 5]) << 8))
        let weak = UInt16(b[offset + 6]) | (UInt16(b[offset + 7]) << 8)
        let strong = UInt16(b[offset + 8]) | (UInt16(b[offset + 9]) << 8)
        return HapticCommand(
            controllerIndex: controllerId,
            leftMotor: Float(strong) / 65535.0,
            rightMotor: Float(weak) / 65535.0
        )
    }

    private static func scaleAxis(_ value: Float) -> Int16 {
        let clamped = max(-1, min(1, value))
        return Int16((clamped * 32767.0).rounded(.towardZero))
    }

    private static func writeUInt16LE(_ v: UInt16, into d: inout Data, at i: Int) {
        d[i] = UInt8(v & 0xFF)
        d[i + 1] = UInt8(v >> 8)
    }

    private static func writeInt16LE(_ v: Int16, into d: inout Data, at i: Int) {
        writeUInt16LE(UInt16(bitPattern: v), into: &d, at: i)
    }

    private static func writeUInt32LE(_ v: UInt32, into d: inout Data, at i: Int) {
        d[i] = UInt8(v & 0xFF)
        d[i + 1] = UInt8((v >> 8) & 0xFF)
        d[i + 2] = UInt8((v >> 16) & 0xFF)
        d[i + 3] = UInt8((v >> 24) & 0xFF)
    }

    private static func writeUInt64LE(_ v: UInt64, into d: inout Data, at i: Int) {
        for shift in 0 ..< 8 {
            d[i + shift] = UInt8((v >> (shift * 8)) & 0xFF)
        }
    }

    private static func writeUInt16BE(_ v: UInt16, into d: inout Data, at i: Int) {
        d[i] = UInt8(v >> 8)
        d[i + 1] = UInt8(v & 0xFF)
    }

    private static func writeInt16BE(_ v: Int16, into d: inout Data, at i: Int) {
        writeUInt16BE(UInt16(bitPattern: v), into: &d, at: i)
    }

    private static func writeUInt64BE(_ v: UInt64, into d: inout Data, at i: Int) {
        for shift in 0 ..< 8 {
            d[i + shift] = UInt8((v >> ((7 - shift) * 8)) & 0xFF)
        }
    }
}
