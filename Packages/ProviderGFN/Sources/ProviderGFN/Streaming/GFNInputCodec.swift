import Foundation
import PrismCore

public nonisolated enum GFNInputCodec {
    public static func parseHandshakeProtocolVersion(_ data: Data) -> Int? {
        guard data.count >= 2 else { return nil }
        let b0 = data[data.startIndex]
        let b1 = data[data.startIndex + 1]
        let firstWord = UInt16(b0) | (UInt16(b1) << 8)
        if firstWord == 526 {
            guard data.count >= 4 else { return 2 }
            let v0 = data[data.startIndex + 2]
            let v1 = data[data.startIndex + 3]
            return Int(UInt16(v0) | (UInt16(v1) << 8))
        }
        if b0 == 0x0E {
            return Int(firstWord)
        }
        return nil
    }

    public static func encodeHeartbeat() -> Data {
        var data = Data(count: 4)
        var val = UInt32(2).littleEndian
        withUnsafeBytes(of: &val) { data.replaceSubrange(0 ..< 4, with: $0) }
        return data
    }

    public static func encodeHapticsEnabled(
        _ enabled: Bool,
        protocolVersion: Int = 2,
        timestampUs: UInt64 = UInt64(Date().timeIntervalSince1970 * 1_000_000)
    ) -> Data {
        let offset = protocolVersion >= 3 ? 10 : 0
        var data = Data(count: offset + 6)
        if protocolVersion >= 3 {
            writeSingleEventHeader(into: &data, timestampUs: timestampUs)
        }
        writeUInt32LE(13, into: &data, at: offset)
        writeUInt16BE(enabled ? 1 : 0, into: &data, at: offset + 4)
        return data
    }

    public static func encodeGamepad(
        _ state: GamepadInputState,
        sequence: UInt16 = 1,
        protocolVersion: Int = 2,
        timestampUs: UInt64 = UInt64(Date().timeIntervalSince1970 * 1_000_000)
    ) -> Data {
        let payloadSize = 38
        let offset = protocolVersion >= 3 ? 16 : 0
        var data = Data(count: offset + payloadSize)
        if protocolVersion >= 3 {
            data[0] = 0x23
            writeUInt64BE(timestampUs, into: &data, at: 1)
            data[9] = 0x26
            data[10] = UInt8(state.controllerIndex & 0xFF)
            data[11] = UInt8((sequence >> 8) & 0xFF)
            data[12] = UInt8(sequence & 0xFF)
            data[13] = 0x21
            data[14] = UInt8((payloadSize >> 8) & 0xFF)
            data[15] = UInt8(payloadSize & 0xFF)
        }
        writeUInt32LE(12, into: &data, at: offset)
        writeUInt16LE(26, into: &data, at: offset + 4)
        writeUInt16LE(UInt16(state.controllerIndex & 3), into: &data, at: offset + 6)
        let bitmap: UInt16 = (1 << (state.controllerIndex & 3)) | (1 << ((state.controllerIndex & 3) + 8))
        writeUInt16LE(bitmap, into: &data, at: offset + 8)
        writeUInt16LE(20, into: &data, at: offset + 10)
        writeUInt16LE(state.buttons.rawValue, into: &data, at: offset + 12)
        data[offset + 14] = UInt8(clamping: Int(state.leftTrigger * 255))
        data[offset + 15] = UInt8(clamping: Int(state.rightTrigger * 255))
        writeInt16LE(scaleAxis(state.leftStickX), into: &data, at: offset + 16)
        writeInt16LE(scaleAxis(state.leftStickY), into: &data, at: offset + 18)
        writeInt16LE(scaleAxis(state.rightStickX), into: &data, at: offset + 20)
        writeInt16LE(scaleAxis(state.rightStickY), into: &data, at: offset + 22)
        data[offset + 26] = 0x55
        writeUInt64LE(timestampUs, into: &data, at: offset + 30)
        return data
    }

    public static func encodeMouseEvent(
        _ event: MouseInputEvent,
        protocolVersion: Int = 2,
        timestampUs: UInt64 = UInt64(Date().timeIntervalSince1970 * 1_000_000)
    ) -> Data {
        switch event {
        case let .relativeMove(dx, dy):
            let payloadSize = 22
            let offset = protocolVersion >= 3 ? 12 : 0
            var data = Data(count: offset + payloadSize)
            if protocolVersion >= 3 {
                data[0] = 0x23
                writeUInt64BE(timestampUs, into: &data, at: 1)
                data[9] = 0x21
                data[10] = UInt8((payloadSize >> 8) & 0xFF)
                data[11] = UInt8(payloadSize & 0xFF)
            }
            writeUInt32LE(7, into: &data, at: offset)
            writeInt16BE(dx, into: &data, at: offset + 4)
            writeInt16BE(dy, into: &data, at: offset + 6)
            writeUInt64BE(timestampUs, into: &data, at: offset + 14)
            return data
        case let .button(index, isDown):
            let offset = protocolVersion >= 3 ? 10 : 0
            var data = Data(count: offset + 18)
            if protocolVersion >= 3 {
                writeSingleEventHeader(into: &data, timestampUs: timestampUs)
            }
            writeUInt32LE(isDown ? 8 : 9, into: &data, at: offset)
            data[offset + 4] = index
            writeUInt64BE(timestampUs, into: &data, at: offset + 10)
            return data
        case let .wheel(deltaY):
            let offset = protocolVersion >= 3 ? 10 : 0
            var data = Data(count: offset + 22)
            if protocolVersion >= 3 {
                writeSingleEventHeader(into: &data, timestampUs: timestampUs)
            }
            writeUInt32LE(10, into: &data, at: offset)
            writeInt16BE(deltaY, into: &data, at: offset + 6)
            writeUInt64BE(timestampUs, into: &data, at: offset + 14)
            return data
        }
    }

    public static func encodeKeyboardEvent(
        _ event: KeyboardInputEvent,
        protocolVersion: Int = 2,
        timestampUs: UInt64 = UInt64(Date().timeIntervalSince1970 * 1_000_000)
    ) -> Data {
        let offset = protocolVersion >= 3 ? 10 : 0
        var data = Data(count: offset + 18)
        if protocolVersion >= 3 {
            writeSingleEventHeader(into: &data, timestampUs: timestampUs)
        }
        writeUInt32LE(event.isDown ? 3 : 4, into: &data, at: offset)
        var mods: UInt16 = 0
        if event.shift { mods |= 0x01 }
        if event.control { mods |= 0x02 }
        if event.alt { mods |= 0x04 }
        let mapped = windowsKeyMapping(forHID: event.hidUsageCode)
        writeUInt16BE(mapped.vk, into: &data, at: offset + 4)
        writeUInt16BE(mods, into: &data, at: offset + 6)
        writeUInt16BE(mapped.scancode, into: &data, at: offset + 8)
        writeUInt64BE(timestampUs, into: &data, at: offset + 10)
        return data
    }

    public static func windowsKeyMapping(forHID hid: UInt16) -> (vk: UInt16, scancode: UInt16) {
        if let hit = hidToWindowsMap[hid] {
            return hit
        }
        return (hid, hid)
    }

    private static let hidToWindowsMap: [UInt16: (vk: UInt16, scancode: UInt16)] = [
        // Letters A (0x04) .. Z (0x1D)
        0x04: (0x41, 0x1E), 0x05: (0x42, 0x30), 0x06: (0x43, 0x2E), 0x07: (0x44, 0x20),
        0x08: (0x45, 0x12), 0x09: (0x46, 0x21), 0x0A: (0x47, 0x22), 0x0B: (0x48, 0x23),
        0x0C: (0x49, 0x17), 0x0D: (0x4A, 0x24), 0x0E: (0x4B, 0x25), 0x0F: (0x4C, 0x26),
        0x10: (0x4D, 0x32), 0x11: (0x4E, 0x31), 0x12: (0x4F, 0x18), 0x13: (0x50, 0x19),
        0x14: (0x51, 0x10), 0x15: (0x52, 0x13), 0x16: (0x53, 0x1F), 0x17: (0x54, 0x14),
        0x18: (0x55, 0x16), 0x19: (0x56, 0x2F), 0x1A: (0x57, 0x11), 0x1B: (0x58, 0x2D),
        0x1C: (0x59, 0x15), 0x1D: (0x5A, 0x2C),
        // Digits 1 (0x1E) .. 0 (0x27)
        0x1E: (0x31, 0x02), 0x1F: (0x32, 0x03), 0x20: (0x33, 0x04), 0x21: (0x34, 0x05),
        0x22: (0x35, 0x06), 0x23: (0x36, 0x07), 0x24: (0x37, 0x08), 0x25: (0x38, 0x09),
        0x26: (0x39, 0x0A), 0x27: (0x30, 0x0B),
        // Control & punctuation keys
        0x28: (0x0D, 0x1C), // Return
        0x29: (0x1B, 0x01), // Escape
        0x2A: (0x08, 0x0E), // Backspace
        0x2B: (0x09, 0x0F), // Tab
        0x2C: (0x20, 0x39), // Space
        0x2D: (0xBD, 0x0C), // -
        0x2E: (0xBB, 0x0D), // =
        0x2F: (0xDB, 0x1A), // [
        0x30: (0xDD, 0x1B), // ]
        0x31: (0xDC, 0x2B), // \
        0x33: (0xBA, 0x27), // ;
        0x34: (0xDE, 0x28), // '
        0x35: (0xC0, 0x29), // `
        0x36: (0xBC, 0x33), // ,
        0x37: (0xBE, 0x34), // .
        0x38: (0xBF, 0x35), // /
        0x39: (0x14, 0x3A), // CapsLock
        // Function keys F1 (0x3A) .. F12 (0x45)
        0x3A: (0x70, 0x3B), 0x3B: (0x71, 0x3C), 0x3C: (0x72, 0x3D), 0x3D: (0x73, 0x3E),
        0x3E: (0x74, 0x3F), 0x3F: (0x75, 0x40), 0x40: (0x76, 0x41), 0x41: (0x77, 0x42),
        0x42: (0x78, 0x43), 0x43: (0x79, 0x44), 0x44: (0x7A, 0x57), 0x45: (0x7B, 0x58),
        // Navigation cluster
        0x49: (0x2D, 0x52), // Insert
        0x4A: (0x24, 0x47), // Home
        0x4B: (0x21, 0x49), // PageUp
        0x4C: (0x2E, 0x53), // Delete
        0x4D: (0x23, 0x4F), // End
        0x4E: (0x22, 0x51), // PageDown
        0x4F: (0x27, 0x4D), // RightArrow
        0x50: (0x25, 0x4B), // LeftArrow
        0x51: (0x28, 0x50), // DownArrow
        0x52: (0x26, 0x48), // UpArrow
        // Modifiers
        0xE0: (0xA2, 0x1D), // LeftCtrl
        0xE1: (0xA0, 0x2A), // LeftShift
        0xE2: (0xA4, 0x38), // LeftAlt
        0xE3: (0x5B, 0x5B), // LeftGUI
        0xE4: (0xA3, 0x1D), // RightCtrl
        0xE5: (0xA1, 0x36), // RightShift
        0xE6: (0xA5, 0x38), // RightAlt
        0xE7: (0x5C, 0x5C), // RightGUI
    ]

    private static func writeSingleEventHeader(into data: inout Data, timestampUs: UInt64) {
        data[0] = 0x23
        writeUInt64BE(timestampUs, into: &data, at: 1)
        data[9] = 0x22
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
