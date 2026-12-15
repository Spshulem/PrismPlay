import Foundation
import Testing
@testable import ProviderGFN
@testable import PrismCore

@Suite("ProviderGFN Tests")
struct ProviderGFNTests {
    @Test("GFNSDPMunger prioritizes HEVC Main10 profile-id=2 and injects bitrate")
    func sdpMungingMain10AndBitrate() {
        let sampleSDP = [
            "v=0",
            "m=video 9 UDP/TLS/RTP/SAVPF 96 97 98",
            "a=rtpmap:96 H264/90000",
            "a=rtpmap:97 H265/90000",
            "a=fmtp:97 profile-id=1;tier-flag=1;level-id=180",
            "a=rtpmap:98 H265/90000",
            "a=fmtp:98 profile-id=2;tier-flag=1;level-id=186",
            "m=audio 9 UDP/TLS/RTP/SAVPF 111",
            "a=rtpmap:111 opus/48000/2",
            "a=fmtp:111 minptime=10;useinbandfec=1",
        ].joined(separator: "\r\n")

        let filtered = GFNSDPMunger.preferCodec(sampleSDP, codec: .hevcMain10, preferTenBit: true)
        let withBandwidth = GFNSDPMunger.injectBandwidth(filtered, videoKbps: 75_000)
        let safe = GFNSDPMunger.rewriteH265Safety(withBandwidth)

        #expect(safe.contains("m=video 9 UDP/TLS/RTP/SAVPF 98 97"))
        #expect(!safe.contains("a=rtpmap:96 H264"))
        #expect(safe.contains("b=AS:75000"))
        #expect(safe.contains("profile-id=2;tier-flag=0;level-id=153"))
        #expect(safe.contains("stereo=1"))
    }

    @Test("GFNInputCodec produces exact 38-byte gamepad packet and decodes rumble")
    func binaryInputAndRumble() {
        let state = GamepadInputState(
            controllerIndex: 0,
            buttons: [.south, .rightShoulder],
            leftTrigger: 1.0,
            rightTrigger: 0.5,
            leftStickX: 1.0,
            leftStickY: -1.0
        )
        let packet = GFNInputCodec.encodeGamepad(state, timestampUs: 123_456)
        #expect(packet.count == 38)
        #expect(packet[0] == 12)
        #expect(packet[14] == 255)
        #expect(packet[26] == 0x55)

        let mousePacket = GFNInputCodec.encodeMouseEvent(.relativeMove(dx: 12, dy: -8), timestampUs: 100)
        #expect(mousePacket.count == 22)
        #expect(mousePacket[0] == 7)

        // Legacy rumble packet: kind=1, length=6, controllerId=0, weak=0x8000, strong=0xFFFF
        let rumbleBytes = Data([0x01, 0x00, 0x06, 0x00, 0x00, 0x00, 0x00, 0x80, 0xFF, 0xFF])
        let rumble = GFNInputCodec.decodeRumble(rumbleBytes)
        #expect(rumble != nil)
        #expect(rumble?.controllerIndex == 0)
        #expect((rumble?.leftMotor ?? 0) > 0.99)
        #expect((rumble?.rightMotor ?? 0) > 0.49)
    }
}
