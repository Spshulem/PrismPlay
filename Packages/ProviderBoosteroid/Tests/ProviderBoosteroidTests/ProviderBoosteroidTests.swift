import Foundation
import Testing
@testable import PrismCore
@testable import ProviderBoosteroid

@Suite("ProviderBoosteroid Tests")
struct ProviderBoosteroidTests {
    @Test("BoosteroidClient builds AndroidTV headers and QR validation URL")
    func headersAndValidationURL() {
        let headers = BoosteroidClient.defaultHeaders(accessToken: "tok-123")
        #expect(headers["User-Agent"]?.contains("BoosteroidAndroidTVClient") == true)
        #expect(headers["Cookie"] == "boosteroid_entrypoint_source=1;boosteroid_entrypoint_page=1")
        #expect(headers["Nonce"] == "0")
        #expect(headers["Authorization"] == "Bearer tok-123")

        let url = BoosteroidClient.buildQRValidationURL(authCode: "ABCD1234")
        #expect(url.absoluteString == "https://cloud.boosteroid.com/api/v1/auth/login/qr-code/validate?auth-code=ABCD1234")
    }

    @Test("BoosteroidClient parses catalog and gateways JSON payloads")
    func parseCatalogAndGateways() throws {
        let catalogJSON = """
        {"data":[{"id":402,"title":"Cyberpunk 2077","store":"Steam","genre":"RPG"}]}
        """
        let items = BoosteroidClient.parseCatalog(from: Data(catalogJSON.utf8))
        #expect(items.count == 1)
        #expect(items[0].title == "Cyberpunk 2077")
        #expect(items[0].providerID == .boosteroid)
        #expect(items[0].metadata["launchId"] == "402")

        let gwJSON = """
        {"gateways":[{"id":7,"name":"US-East Ashburn","host":"gw-iad.boosteroid.com","latency":14}]}
        """
        let gws = BoosteroidClient.parseGateways(from: Data(gwJSON.utf8))
        #expect(gws == [BoosteroidGateway(id: 7, name: "US-East Ashburn", host: "gw-iad.boosteroid.com", latencyMs: 14)])
    }

    @Test("BoosteroidInputCodec encodes gamepad and decodes rumble commands")
    func inputCodecRoundTrip() throws {
        let gp = BoosteroidInputCodec.encodeGamepad(
            GamepadInputState(buttons: [.south, .rightShoulder], leftTrigger: 0.5, leftStickX: -0.25)
        )
        let decoded = try JSONSerialization.jsonObject(with: gp) as? [String: Any]
        #expect(decoded?["type"] as? String == "controller")
        #expect(decoded?["buttons"] as? UInt16 == GamepadButtonMask([.south, .rightShoulder]).rawValue)

        let rumblePayload = Data("{\"type\":\"rumble\",\"left\":0.75,\"right\":0.25,\"index\":1}".utf8)
        let haptic = BoosteroidInputCodec.decodeHaptics(rumblePayload)
        #expect(haptic?.leftMotor == 0.75)
        #expect(haptic?.rightMotor == 0.25)
        #expect(haptic?.controllerIndex == 1)
    }

    @Test("BoosteroidClient generates lowercase UUID auth-code and exact OpenStroid sync payload")
    func clientSideQRCodeAndPayload() async throws {
        let client = BoosteroidClient()
        let prompt = try await client.syncQRCodeLogin()
        #expect(prompt.id == prompt.id.lowercased())
        #expect(UUID(uuidString: prompt.id) != nil)
        #expect(prompt.verificationURL.absoluteString.contains("auth-code=\(prompt.id)"))

        let payload = BoosteroidClient.qrSyncPayload(authCode: prompt.id)
        #expect(payload["auth-code"] as? String == prompt.id)
        #expect(payload["clientId"] as? Int == 6)
    }
}
