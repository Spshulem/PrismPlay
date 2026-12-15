import Foundation
import PrismCore

public nonisolated enum XboxInputCodec {
    public static func encodeGamepadReport(
        _ state: GamepadInputState,
        sequence: UInt32,
        timestampMs: Double
    ) -> Data {
        var data = Data()
        append(UInt16(2), to: &data) // gamepad report flag
        append(sequence, to: &data)
        append(timestampMs.bitPattern, to: &data)
        append(UInt8(1), to: &data) // 1 gamepad entry
        append(UInt8(state.controllerIndex & 3), to: &data)

        let rawButtons = mapButtons(state.buttons)
        append(rawButtons, to: &data)
        append(scaleAxis(state.leftStickX), to: &data)
        append(scaleAxis(state.leftStickY), to: &data)
        append(scaleAxis(state.rightStickX), to: &data)
        append(scaleAxis(state.rightStickY), to: &data)
        append(UInt16((max(0, min(1, state.leftTrigger)) * 65535).rounded(.towardZero)), to: &data)
        append(UInt16((max(0, min(1, state.rightTrigger)) * 65535).rounded(.towardZero)), to: &data)
        append(UInt32(0), to: &data) // physicality physical
        append(UInt32(0), to: &data) // physicality virtual
        return data
    }

    public static func decodeVibrationPacket(_ data: Data) -> HapticCommand? {
        guard data.count >= 2 else { return nil }
        var offset = 0
        let flags = readUInt16(data, &offset)
        if flags & 16 != 0 {
            offset += 8 // skip videoSize metadata (height + width)
        }
        guard flags & 128 != 0, offset + 11 <= data.count else { return nil }
        offset += 1 // report subtype
        let index = Int(data[offset]); offset += 1
        let left = Float(min(data[offset], 100)) / 100.0; offset += 1
        let right = Float(min(data[offset], 100)) / 100.0; offset += 1
        let leftTrigger = Float(min(data[offset], 100)) / 100.0; offset += 1
        let rightTrigger = Float(min(data[offset], 100)) / 100.0; offset += 1
        let durationMs = readUInt16(data, &offset)
        return HapticCommand(
            controllerIndex: index,
            leftMotor: left,
            rightMotor: right,
            leftTrigger: leftTrigger,
            rightTrigger: rightTrigger,
            durationSeconds: max(0.05, Double(durationMs) / 1000.0)
        )
    }

    public static func controlAuthorizationJSON() -> Data {
        let obj: [String: Any] = [
            "message": "authorizationRequest",
            "accessKey": "4BDB3609-C1F1-4195-9B37-FEFF45DA8B8E",
        ]
        return (try? JSONSerialization.data(withJSONObject: obj)) ?? Data()
    }

    public static func gamepadChangedJSON(index: Int, isAdded: Bool) -> Data {
        let obj: [String: Any] = [
            "message": "gamepadChanged",
            "gamepadIndex": index,
            "wasAdded": isAdded,
        ]
        return (try? JSONSerialization.data(withJSONObject: obj)) ?? Data()
    }

    private static func mapButtons(_ mask: GamepadButtonMask) -> UInt16 {
        var out: UInt16 = 0
        if mask.contains(.guide) { out |= 0x0002 }
        if mask.contains(.start) { out |= 0x0004 }
        if mask.contains(.back) { out |= 0x0008 }
        if mask.contains(.south) { out |= 0x0010 }
        if mask.contains(.east) { out |= 0x0020 }
        if mask.contains(.west) { out |= 0x0040 }
        if mask.contains(.north) { out |= 0x0080 }
        if mask.contains(.dpadUp) { out |= 0x0100 }
        if mask.contains(.dpadDown) { out |= 0x0200 }
        if mask.contains(.dpadLeft) { out |= 0x0400 }
        if mask.contains(.dpadRight) { out |= 0x0800 }
        if mask.contains(.leftShoulder) { out |= 0x1000 }
        if mask.contains(.rightShoulder) { out |= 0x2000 }
        if mask.contains(.leftThumb) { out |= 0x4000 }
        if mask.contains(.rightThumb) { out |= 0x8000 }
        return out
    }

    private static func scaleAxis(_ value: Float) -> Int16 {
        Int16((max(-1, min(1, value)) * 32767.0).rounded(.towardZero))
    }

    private static func append<T: FixedWidthInteger>(_ val: T, to data: inout Data) {
        var le = val.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    private static func readUInt16(_ data: Data, _ offset: inout Int) -> UInt16 {
        let lo = UInt16(data[offset])
        let hi = UInt16(data[offset + 1])
        offset += 2
        return lo | (hi << 8)
    }
}
