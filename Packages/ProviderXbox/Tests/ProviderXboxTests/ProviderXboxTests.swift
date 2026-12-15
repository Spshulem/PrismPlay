import Foundation
import Testing
@testable import ProviderXbox
@testable import PrismCore

@Suite("ProviderXbox Tests")
struct ProviderXboxTests {
    @Test("XboxInputCodec encodes InputReport header + gamepad payload and decodes rumble")
    func xboxInputAndVibration() {
        let state = GamepadInputState(
            controllerIndex: 0,
            buttons: [.south, .leftShoulder],
            leftTrigger: 1.0,
            rightTrigger: 0.5,
            leftStickX: 0.5,
            leftStickY: -0.5
        )
        let pkt = XboxInputCodec.encodeGamepadReport(state, sequence: 7, timestampMs: 1234.5)
        // Header (2+4+8 = 14) + count(1) + gamepad entry(1+2+8+4+8 = 23) = 38 bytes
        #expect(pkt.count == 38)
        #expect(pkt[0] == 2) // gamepad flag
        #expect(pkt[14] == 1) // 1 gamepad

        // Vibration packet: flags=128 (0x80, 0x00), subtype=0, idx=0, l=80, r=40, lt=20, rt=10, dur=250ms, delay=0, rep=0
        let vib = Data([0x80, 0x00, 0x00, 0x00, 80, 40, 20, 10, 0xFA, 0x00, 0x00, 0x00, 0x00])
        let cmd = XboxInputCodec.decodeVibrationPacket(vib)
        #expect(cmd != nil)
        #expect(cmd?.leftMotor == 0.8)
        #expect(cmd?.rightMotor == 0.4)
        #expect(cmd?.leftTrigger == 0.2)
    }
}

private extension GamepadButtonMask {
    static let menuUpFallback = GamepadButtonMask.dpadUp
}
