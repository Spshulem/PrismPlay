import Foundation
import Testing
@testable import PrismCore
@testable import ProviderLuna

@Suite("ProviderLuna Tests")
struct ProviderLunaTests {
    @Test("LunaAuthAndClient constructs LWA PKCE authorize URL and parses catalog")
    func authorizeURLAndCatalog() {
        let pkce = LunaAuthAndClient.makePKCEPair()
        #expect(!pkce.verifier.isEmpty)
        #expect(!pkce.challenge.isEmpty)

        let url = LunaAuthAndClient.buildAuthorizeURL(codeChallenge: pkce.challenge)
        #expect(url?.host == "www.amazon.com")
        #expect(url?.absoluteString.contains("code_challenge=") == true)

        let json = """
        {"games":[{"id":"B08XYZ","title":"Control Ultimate Edition","channel":"Luna+","genre":"Action"}]}
        """
        let items = LunaAuthAndClient.parseCatalog(from: Data(json.utf8))
        #expect(items.count == 1)
        #expect(items[0].title == "Control Ultimate Edition")
        #expect(items[0].providerID == .amazonLuna)
    }

    @Test("LunaInputCodec serializes gamepad, mouse, and keyboard JSON")
    func inputSerialization() throws {
        let gpData = LunaInputCodec.encodeGamepad(GamepadInputState(buttons: [.south, .west], rightTrigger: 0.8))
        let gpJSON = try JSONSerialization.jsonObject(with: gpData) as? [String: Any]
        #expect(gpJSON?["kind"] as? String == "gamepad")

        let keyData = LunaInputCodec.encodeKeyboard(KeyboardInputEvent(hidUsageCode: 4, isDown: true, shift: true))
        let keyJSON = try JSONSerialization.jsonObject(with: keyData) as? [String: Any]
        #expect(keyJSON?["kind"] as? String == "keyboard")
        #expect(keyJSON?["shift"] as? Bool == true)
    }
}
