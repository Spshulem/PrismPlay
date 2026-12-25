import Foundation
import Testing
@testable import PrismCore

@Suite("PrismCore Tests")
struct PrismCoreTests {
    @Test("StreamQualityConfig clamps bitrate and computes 5K and Auto dimensions")
    func qualityConfigClamping() {
        let low = StreamQualityConfig(resolution: .uhd5K, frameRate: .fps120, colorMode: .hdr10Bit, maxBitrateMbps: 1)
        #expect(low.maxBitrateMbps == 15)
        #expect(low.maxBitrateKbps == 15_000)
        #expect(low.resolution.dimensions.width == 5120)
        #expect(low.resolution.dimensions.height == 2880)
        #expect(low.effectiveWireResolution == "5120x2880")
        #expect(low.effectiveBitDepth == 10)

        let high = StreamQualityConfig(maxBitrateMbps: 999)
        #expect(high.resolution == .auto)
        #expect(high.colorMode == .auto)
        #expect(high.codec == .auto)
        #expect(high.maxBitrateMbps == 100)
        #expect(high.maxBitrateKbps == 100_000)
        #expect(high.transportPreference == .auto)

        #expect(StreamResolution.recommendedAutoDimensions(displayWidth: 2622, displayHeight: 1206) == (1920, 1080))
        #expect(StreamResolution.recommendedAutoDimensions(displayWidth: 2752, displayHeight: 2064) == (2560, 1440))
        #expect(StreamResolution.recommendedAutoDimensions(displayWidth: 5120, displayHeight: 2880) == (3840, 2160))

        let phoneAuto = StreamQualityConfig(
            resolution: .auto,
            colorMode: .auto,
            displayNativeWidth: 2622,
            displayNativeHeight: 1206,
            displaySupportsHDR: true
        )
        #expect(phoneAuto.effectiveWireResolution == "1920x1080")
        #expect(phoneAuto.effectivePrefersHDR == true)
        #expect(phoneAuto.effectiveBitDepth == 10)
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
        #expect(decoded.scalingMode == .fit)
        #expect(decoded.pictureTuning.isDefault)
        #expect(decoded.controllerProfile.autoHideControlsSeconds == 4.0)
    }

    @Test("Ultrawide resolutions, scaling mode cycling, and picture/controller clamping")
    func ultrawideScalingAndProfiles() {
        #expect(StreamResolution.uw1080.wireResolutionString == "2560x1080")
        #expect(StreamResolution.uw1440.wireResolutionString == "3440x1440")
        #expect(StreamResolution.wqxga1610.wireResolutionString == "2560x1600")
        #expect(StreamScalingMode.fit.next == .fill)
        #expect(StreamScalingMode.fill.next == .stretch)
        #expect(StreamScalingMode.stretch.next == .fit)

        let tuning = PictureTuningConfig(sharpness: 5.0, vibrance: 10.0, brightness: -2.0, contrast: 9.0)
        #expect(tuning.sharpness == 1.0)
        #expect(tuning.vibrance == 1.6)
        #expect(tuning.brightness == -0.25)
        #expect(tuning.contrast == 1.4)
        #expect(!tuning.isDefault)

        let profile = ControllerProfileConfig(swapNintendoFaceButtons: true, leftStickDeadzone: 0.99, virtualGamepadOpacity: 0.05)
        #expect(profile.swapNintendoFaceButtons == true)
        #expect(profile.leftStickDeadzone == 0.45)
        #expect(profile.virtualGamepadOpacity == 0.25)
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

    @Test("VisionSpatialConfig clamps values and decodes backward compatibly")
    func visionSpatialConfigCodable() throws {
        let clamped = VisionSpatialConfig(edgeBlend: 0.9, cornerRadius: -0.2)
        #expect(clamped.edgeBlend == 0.45)
        #expect(clamped.cornerRadius == 0.0)

        let legacyJSON = Data("{\"maxBitrateMbps\": 80}".utf8)
        let decodedLegacy = try JSONDecoder().decode(StreamQualityConfig.self, from: legacyJSON)
        #expect(decodedLegacy.maxBitrateMbps == 80)
        #expect(decodedLegacy.visionSpatial == VisionSpatialConfig())

        let custom = StreamQualityConfig(
            visionSpatial: VisionSpatialConfig(
                controllerLockEnabled: false,
                edgeBlend: 0.25,
                cornerRadius: 0.08,
                surroundingsDimming: .dark,
                hideWindowChrome: false,
                windowPreset: .ultrawide21x9
            )
        )
        let encoded = try JSONEncoder().encode(custom)
        let decoded = try JSONDecoder().decode(StreamQualityConfig.self, from: encoded)
        #expect(decoded.visionSpatial == custom.visionSpatial)
        #expect(VisionWindowPreset.ultrawide21x9.sizePoints.width == 1720)
    }

    @Test("GameProfileOverride and PrismSyncBundle apply and round-trip via Codable")
    func gameProfileAndSyncBundleRoundTrip() throws {
        let base = StreamQualityConfig(
            resolution: .auto,
            frameRate: .fps120,
            colorMode: .hdr10Bit,
            maxBitrateMbps: 75
        )
        let override = GameProfileOverride(
            resolution: .p1440,
            frameRate: .fps90,
            maxBitrateMbps: 150,
            preferHDR10Bit: false,
            deadzone: 0.2,
            gyroToMouse: true
        )
        let effective = base.applying(override)
        #expect(effective.resolution == .p1440)
        #expect(effective.frameRate == .fps90)
        #expect(effective.maxBitrateMbps == 100)
        #expect(effective.colorMode == .sdr8Bit)
        #expect(effective.controllerProfile.enableGyroAimingToRightStick == true)

        let bundle = PrismSyncBundle(
            version: 1,
            exportedAt: "2026-12-16T20:00:00Z",
            quality: effective,
            favorites: [],
            hosts: [],
            gameProfiles: ["geforceNow:cyberpunk": override]
        )
        let data = try JSONEncoder().encode(bundle)
        let roundTripped = try JSONDecoder().decode(PrismSyncBundle.self, from: data)
        #expect(roundTripped == bundle)
    }

    @Test("ReviewPromptTracker prompts only after first qualifying real playing session")
    @MainActor
    func reviewPromptTrackerLifecycle() throws {
        let suite = "prismplay.review.tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let tracker = ReviewPromptTracker(defaults: defaults, minimumPlaybackSeconds: 30)
        let liveMetrics = StreamMetrics(fps: 60, targetFPS: 60, width: 1920, height: 1080)
        let zeroMetrics = StreamMetrics(fps: 0, targetFPS: 60, width: 0, height: 0)
        let t0 = Date(timeIntervalSince1970: 1_000)

        // 1. Self-test sessions never count or trigger a review prompt.
        tracker.beginSession(isSelfTest: true)
        tracker.recordLiveFrameIfNeeded(metrics: liveMetrics, hasError: false, now: t0)
        #expect(tracker.endSession(hadError: false, now: t0.addingTimeInterval(60)) == false)
        #expect(tracker.successfulSessionCount == 0)

        // 2. Sessions with no decoded live frames never trigger.
        tracker.beginSession(isSelfTest: false)
        tracker.recordLiveFrameIfNeeded(metrics: zeroMetrics, hasError: false, now: t0)
        #expect(tracker.endSession(hadError: false, now: t0.addingTimeInterval(60)) == false)
        #expect(tracker.successfulSessionCount == 0)

        // 3. Sessions ending with an error never trigger.
        tracker.beginSession(isSelfTest: false)
        tracker.recordLiveFrameIfNeeded(metrics: liveMetrics, hasError: false, now: t0)
        #expect(tracker.endSession(hadError: true, now: t0.addingTimeInterval(60)) == false)
        #expect(tracker.successfulSessionCount == 0)

        // 4. Short sessions under the 30-second threshold never trigger.
        tracker.beginSession(isSelfTest: false)
        tracker.recordLiveFrameIfNeeded(metrics: liveMetrics, hasError: false, now: t0)
        #expect(tracker.endSession(hadError: false, now: t0.addingTimeInterval(15)) == false)
        #expect(tracker.successfulSessionCount == 0)

        // 5. First qualifying session (>= 30s live playback, no error) prompts once, then stops prompting.
        tracker.beginSession(isSelfTest: false)
        tracker.recordLiveFrameIfNeeded(metrics: liveMetrics, hasError: false, now: t0)
        #expect(tracker.endSession(hadError: false, now: t0.addingTimeInterval(35)) == true)
        #expect(tracker.successfulSessionCount == 1)
        #expect(tracker.hasPrompted == false)

        tracker.markPrompted()
        #expect(tracker.hasPrompted == true)

        let reloadedTracker = ReviewPromptTracker(defaults: defaults, minimumPlaybackSeconds: 30)
        reloadedTracker.beginSession(isSelfTest: false)
        reloadedTracker.recordLiveFrameIfNeeded(metrics: liveMetrics, hasError: false, now: t0.addingTimeInterval(100))
        #expect(reloadedTracker.endSession(hadError: false, now: t0.addingTimeInterval(145)) == false)
        #expect(reloadedTracker.successfulSessionCount == 2)
        #expect(reloadedTracker.hasPrompted == true)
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
