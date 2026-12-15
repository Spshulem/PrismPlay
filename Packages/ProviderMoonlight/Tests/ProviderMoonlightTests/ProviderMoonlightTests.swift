import Foundation
import Testing
@testable import PrismCore
@testable import ProviderMoonlight

@Suite("ProviderMoonlight Tests")
struct ProviderMoonlightTests {
    @Test("MoonlightXMLParser extracts /serverinfo and /applist cleanly")
    func xmlParsing() {
        let serverXML = """
        <root status_code="200">
          <hostname>Desk-RTX4090</hostname>
          <uniqueid>0123456789ABCDEF</uniqueid>
          <HttpsPort>47984</HttpsPort>
          <ExternalPort>47989</ExternalPort>
          <PairStatus>1</PairStatus>
          <ServerCodecModeSupport>256</ServerCodecModeSupport>
        </root>
        """
        let info = MoonlightXMLParser.parseServerInfo(from: Data(serverXML.utf8))
        #expect(info?.hostname == "Desk-RTX4090")
        #expect(info?.isPaired == true)
        #expect(info?.supportsHEVC == true)

        let appsXML = """
        <root status_code="200">
          <App><ID>101</ID><AppTitle>Desktop</AppTitle><IsHdrSupported>1</IsHdrSupported></App>
          <App><ID>202</ID><AppTitle>Steam Big Picture</AppTitle><IsHdrSupported>1</IsHdrSupported></App>
        </root>
        """
        let apps = MoonlightXMLParser.parseAppList(from: Data(appsXML.utf8), hostID: "h1", hostName: "Desk-RTX4090")
        #expect(apps.count == 2)
        #expect(apps[1].title == "Steam Big Picture")
        #expect(apps[1].metadata["hostId"] == "h1")
        #expect(apps[1].metadata["appId"] == "202")
    }

    @Test("MoonlightPairingCrypto derives AES-128 key and round-trips ECB block")
    func pairingCryptoRoundTrip() throws {
        let salt = Data(repeating: 0x42, count: 16)
        let key = MoonlightPairingCrypto.deriveAESKey(salt: salt, pin: "4812")
        #expect(key.count == 16)

        let block = Data("0123456789ABCDEF".utf8)
        let encrypted = try MoonlightPairingCrypto.aesECBEncrypt(block, key: key)
        #expect(encrypted != block)
        let decrypted = try MoonlightPairingCrypto.aesECBDecrypt(encrypted, key: key)
        #expect(decrypted == block)
    }

    @Test("MoonlightInputPacket encodes gamepad report cleanly")
    func inputPacketSizes() {
        let gp = MoonlightInputPacket.encodeGamepad(
            GamepadInputState(buttons: [.south, .west], leftTrigger: 1.0, leftStickX: 0.5)
        )
        #expect(gp.count == 20)
        #expect(gp[0] == 0x0C)

        let mouse = MoonlightInputPacket.encodeMouse(.relativeMove(dx: 12, dy: -8))
        #expect(mouse.count == 6)

        let key = MoonlightInputPacket.encodeKeyboard(KeyboardInputEvent(hidUsageCode: 0x04, isDown: true, shift: true))
        #expect(key.count == 5)
    }

    @Test("MoonlightHostClient builds 102-byte Wake-on-LAN magic packet")
    func wakeOnLANMagicPacket() {
        let packet = MoonlightHostClient.buildWakeOnLANPacket(macAddress: "AA:BB:CC:DD:EE:FF")
        #expect(packet?.count == 102)
        #expect(packet?.prefix(6) == Data(repeating: 0xFF, count: 6))
        #expect(MoonlightHostClient.buildWakeOnLANPacket(macAddress: "invalid") == nil)
    }
}
