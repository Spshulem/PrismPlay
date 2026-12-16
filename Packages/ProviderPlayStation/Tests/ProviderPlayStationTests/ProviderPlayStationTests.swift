import Foundation
import Testing
@testable import PrismCore
@testable import ProviderPlayStation

@Suite("ProviderPlayStation Tests")
struct ProviderPlayStationTests {
    @Test("UDP SRCH discovery packet and response parser work cleanly")
    func discoveryProbeAndParse() {
        let probe = PSNAuthAndDiscoveryClient.buildDiscoveryProbePacket(isPS5: true)
        let probeText = String(data: probe, encoding: .utf8) ?? ""
        #expect(probeText.contains("SRCH * HTTP/1.1"))
        #expect(probeText.contains("00030010"))

        let ps4Probe = String(data: PSNAuthAndDiscoveryClient.buildDiscoveryProbePacket(isPS5: false), encoding: .utf8) ?? ""
        #expect(ps4Probe.contains("00020020"))

        let wakeup = PSNAuthAndDiscoveryClient.buildWakeupPacket(credentialID: "123456", isPS5: true)
        let wakeupText = String(data: wakeup, encoding: .utf8) ?? ""
        #expect(wakeupText.contains("WAKEUP * HTTP/1.1"))
        #expect(wakeupText.contains("user-credential:123456"))

        let responseText = "HTTP/1.1 620 Server Standby\r\nhost-id:PS5AABBCC\r\nhost-name:LivingRoom-PS5\r\nhost-type:PS5\r\nhost-request-port:9295\r\n\r\n"
        let parsed = PSNAuthAndDiscoveryClient.parseDiscoveryResponse(Data(responseText.utf8), sourceAddress: "192.168.1.99")
        #expect(parsed?.hostID == "PS5AABBCC")
        #expect(parsed?.name == "LivingRoom-PS5")
        #expect(parsed?.isStandby == true)
    }

    @Test("PSRemoteInputCodec encodes DualSense state and decodes rumble")
    func remoteInputCodec() {
        let payload = PSRemoteInputCodec.encodeControllerState(
            GamepadInputState(controllerIndex: 0, buttons: [.south, .guide], leftTrigger: 0.5, isSonyController: true)
        )
        #expect(payload.count == 11)
        #expect(payload[0] == 0x01)
        #expect(payload[10] == 0x01)

        let haptic = PSRemoteInputCodec.decodeRumbleFeedback(Data([0x52, 255, 0, 128, 64, 0]))
        #expect(haptic?.leftMotor == 1.0)
        #expect(haptic?.leftTrigger ?? 0 > 0.49)
    }

    @Test("PSPlusCloudClient parses cloud titles JSON")
    func parseCloudTitles() {
        let json = """
        {"data":{"cloudTitles":[{"id":"PPSA01342","name":"Demon's Souls","genre":"Action RPG"}]}}
        """
        let items = PSPlusCloudClient.parseCloudCatalog(from: Data(json.utf8))
        #expect(items.count == 1)
        #expect(items[0].title == "Demon's Souls")
        #expect(items[0].providerID == .playStationCloud)
    }

    @Test("PSPlusCloudClient filters streamingSupported catalog feeds and extracts PSN library titles")
    func parseOfficialPlusCatalogAndUserTitles() {
        let plusJSON = """
        [
          {
            "catalogKey": "D",
            "games": [
              {
                "conceptId": 10001,
                "name": "Demon's Souls",
                "imageUrl": "https://image.api.playstation.com/demons.png",
                "genre": ["ACTION", "RPG"],
                "device": ["PS5"],
                "productId": "PPSA01342_00",
                "streamingSupported": true
              },
              {
                "conceptId": 10002,
                "name": "Download Only Title",
                "device": ["PS4"],
                "productId": "CUSA00001_00",
                "streamingSupported": false
              }
            ]
          }
        ]
        """
        let parsed = PSPlusCloudClient.parsePlayStationPlusCatalog(from: Data(plusJSON.utf8), categoryLabel: "PS+ Game Catalog")
        #expect(parsed.count == 1)
        #expect(parsed[0].title == "Demon's Souls")
        #expect(parsed[0].subtitle == "PS+ Game Catalog · PS5")
        #expect(parsed[0].storefront == "Action")
        #expect(parsed[0].supportsHDR == true)
        #expect(parsed[0].metadata["launchId"] == "PPSA01342_00")

        let userTitlesJSON = """
        {"titles":[{"name":"Demon's Souls"},{"name":"Astro Bot"}]}
        """
        let played = PSPlusCloudClient.parseUserPlayedTitles(from: Data(userTitlesJSON.utf8))
        #expect(played.contains("demon's souls"))
        #expect(played.contains("astro bot"))
    }
}
