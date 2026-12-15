import Foundation
import Testing
@testable import PrismCore

@Suite("PrismCore Tests")
struct PrismCoreTests {
    @Test("StreamQualityConfig clamps bitrate and computes 5K dimensions")
    func qualityConfigClamping() {
        let low = StreamQualityConfig(resolution: .uhd5K, frameRate: .fps120, colorMode: .hdr10Bit, maxBitrateMbps: 1)
        #expect(low.maxBitrateMbps == 15)
        #expect(low.maxBitrateKbps == 15_000)
        #expect(low.resolution.dimensions.width == 5120)
        #expect(low.resolution.dimensions.height == 2880)
        #expect(low.resolution.wireResolutionString == "5120x2880")
        #expect(low.colorMode.bitDepth == 10)

        let high = StreamQualityConfig(maxBitrateMbps: 999)
        #expect(high.maxBitrateMbps == 100)
        #expect(high.maxBitrateKbps == 100_000)
        #expect(high.transportPreference == .auto)
    }

    @Test("StreamQualityConfig decodes legacy JSON without transportPreference")
    func legacyQualityConfigDecode() throws {
        let legacyJSON = """
        {
          "resolution": "uhd4K",
          "frameRate": 120,
          "colorMode": "hdr10Bit",
          "codec": "hevcMain10",
          "chromaSubsampling": "4:2:0",
          "audioChannels": 2,
          "maxBitrateMbps": 60,
          "enableMetalFXUpscaling": true,
          "lowLatencyPacing": true,
          "enableHaptics": true,
          "enablePointerLock": true,
          "enableMicrophone": false,
          "enableVirtualGamepad": false
        }
        """
        let decoded = try JSONDecoder().decode(StreamQualityConfig.self, from: Data(legacyJSON.utf8))
        #expect(decoded.resolution == .uhd4K)
        #expect(decoded.maxBitrateMbps == 60)
        #expect(decoded.transportPreference == .auto)
    }

    @Test("ManualHostEntry round-trips via Codable")
    func manualHostEntryCodable() throws {
        let entry = ManualHostEntry(
            id: "host-1",
            providerID: .moonlight,
            name: "Desk PC",
            hostAddress: "192.168.1.42",
            port: 47989,
            isPaired: true,
            certificateFingerprint: "ABCDEF"
        )
        let data = try JSONEncoder().encode(entry)
        let decoded = try JSONDecoder().decode(ManualHostEntry.self, from: data)
        #expect(decoded == entry)
    }

    @Test("GamepadButtonMask combines flags cleanly")
    func gamepadButtonMask() {
        let mask: GamepadButtonMask = [.south, .rightShoulder, .dpadUp]
        #expect(mask.contains(.south))
        #expect(mask.contains(.rightShoulder))
        #expect(!mask.contains(.north))
        #expect(mask.rawValue == (0x1000 | 0x0200 | 0x0001))
    }

    @Test("ProviderRegistry tracks registered providers")
    @MainActor
    func registryRegistration() {
        let registry = ProviderRegistry()
        let stub = MockProvider(id: .geforceNow, maturity: .ready)
        registry.register(stub)
        #expect(registry.providers.count == 1)
        #expect(registry.readyProviders.count == 1)
        #expect(registry.roadmapProviders.isEmpty)
        #expect(registry.provider(for: .geforceNow)?.descriptor.displayName == "Mock GFN")
    }
}

private final class MockProvider: StreamingProvider, @unchecked Sendable {
    let descriptor: ProviderDescriptor
    @MainActor var authState: ProviderAuthState = .signedOut
    @MainActor var sessionState: StreamSessionState = .idle
    @MainActor var latestMetrics = StreamMetrics()

    init(id: ProviderID, maturity: ProviderMaturity) {
        self.descriptor = ProviderDescriptor(
            id: id,
            displayName: "Mock GFN",
            shortTag: "GFN",
            subtitle: "Test",
            sfSymbolName: "cloud",
            accentHex: 0x00FF00,
            maturity: maturity
        )
    }

    func restoreSession() async {}
    func signInInteractive(authenticate: @escaping InteractiveAuthCallback) async throws {}
    func startDeviceCodeSignIn() async throws -> DeviceCodePromptInfo {
        throw ProviderError.unsupportedAction("Not used")
    }
    func completeDeviceCodeSignIn(prompt: DeviceCodePromptInfo) async throws {}
    func signOut() async {}
    func fetchCatalog(query: String?) async throws -> [CatalogItem] { [] }
    func startSession(
        item: CatalogItem,
        quality: StreamQualityConfig,
        videoSink: any VideoFrameSink,
        inputSource: any InputEventSource
    ) async throws {}
    func stopSession() async {}
}
