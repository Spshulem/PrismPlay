import Foundation

public enum StreamResolution: String, CaseIterable, Codable, Sendable, Identifiable {
    case auto
    case p1080
    case p1440
    case uhd4K
    case uhd5K
    case uw1080
    case uw1440
    case wqxga1610

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .auto: "Auto (Match Display)"
        case .p1080: "1080p (1920×1080)"
        case .p1440: "1440p (2560×1440)"
        case .uhd4K: "4K (3840×2160)"
        case .uhd5K: "5K (5120×2880)"
        case .uw1080: "Ultrawide 1080p (2560×1080)"
        case .uw1440: "Ultrawide 1440p (3440×1440)"
        case .wqxga1610: "16:10 QHD+ (2560×1600)"
        }
    }

    public static func recommendedAutoDimensions(displayWidth: Int, displayHeight: Int) -> (width: Int, height: Int) {
        guard displayWidth > 0, displayHeight > 0 else { return (1920, 1080) }
        let longSide = max(displayWidth, displayHeight)
        let shortSide = min(displayWidth, displayHeight)
        if longSide >= 3200 && shortSide >= 1800 {
            return (3840, 2160)
        }
        if longSide >= 2400 && shortSide >= 1350 {
            return (2560, 1440)
        }
        return (1920, 1080)
    }

    public var dimensions: (width: Int, height: Int) {
        switch self {
        case .auto: (3840, 2160)
        case .p1080: (1920, 1080)
        case .p1440: (2560, 1440)
        case .uhd4K: (3840, 2160)
        case .uhd5K: (5120, 2880)
        case .uw1080: (2560, 1080)
        case .uw1440: (3440, 1440)
        case .wqxga1610: (2560, 1600)
        }
    }

    public var wireResolutionString: String {
        let dims = dimensions
        return "\(dims.width)x\(dims.height)"
    }
}

public enum StreamScalingMode: String, CaseIterable, Codable, Sendable, Identifiable {
    case fit
    case fill
    case stretch

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .fit: "Fit (Original Aspect)"
        case .fill: "Fill (No Black Bars)"
        case .stretch: "Stretch"
        }
    }

    public var shortLabel: String {
        switch self {
        case .fit: "Fit"
        case .fill: "Fill"
        case .stretch: "Stretch"
        }
    }

    public var sfSymbolName: String {
        switch self {
        case .fit: "rectangle.arrowtriangle.2.inward"
        case .fill: "rectangle.arrowtriangle.2.outward"
        case .stretch: "arrow.left.and.right.square"
        }
    }

    public var next: StreamScalingMode {
        switch self {
        case .fit: .fill
        case .fill: .stretch
        case .stretch: .fit
        }
    }
}

public enum VisionSurroundingsDimming: String, CaseIterable, Codable, Sendable, Identifiable {
    case off
    case semiDark
    case dark
    case ultraDark

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .off: "Room Passthrough (Off)"
        case .semiDark: "Subtle Dim"
        case .dark: "Cinema Dim"
        case .ultraDark: "Deep Theater Dim"
        }
    }
}

public enum VisionWindowPreset: String, CaseIterable, Codable, Sendable, Identifiable {
    case compact
    case cinema16x9
    case ultrawide21x9
    case imax16x9

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .compact: "Compact 16:9"
        case .cinema16x9: "Cinema 16:9"
        case .ultrawide21x9: "Ultrawide 21:9"
        case .imax16x9: "Giant 16:9"
        }
    }

    public var sizePoints: (width: Double, height: Double) {
        switch self {
        case .compact: (1120, 630)
        case .cinema16x9: (1440, 810)
        case .ultrawide21x9: (1720, 737)
        case .imax16x9: (1920, 1080)
        }
    }
}

public struct VisionSpatialConfig: Codable, Equatable, Sendable {
    public var controllerLockEnabled: Bool
    public var edgeBlend: Double
    public var cornerRadius: Double
    public var surroundingsDimming: VisionSurroundingsDimming
    public var hideWindowChrome: Bool
    public var windowPreset: VisionWindowPreset

    public init(
        controllerLockEnabled: Bool = true,
        edgeBlend: Double = 0.18,
        cornerRadius: Double = 0.05,
        surroundingsDimming: VisionSurroundingsDimming = .off,
        hideWindowChrome: Bool = true,
        windowPreset: VisionWindowPreset = .cinema16x9
    ) {
        self.controllerLockEnabled = controllerLockEnabled
        self.edgeBlend = min(max(edgeBlend, 0.0), 0.45)
        self.cornerRadius = min(max(cornerRadius, 0.0), 0.18)
        self.surroundingsDimming = surroundingsDimming
        self.hideWindowChrome = hideWindowChrome
        self.windowPreset = windowPreset
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.controllerLockEnabled = try c.decodeIfPresent(Bool.self, forKey: .controllerLockEnabled) ?? true
        let rawBlend = try c.decodeIfPresent(Double.self, forKey: .edgeBlend) ?? 0.18
        self.edgeBlend = min(max(rawBlend, 0.0), 0.45)
        let rawCorner = try c.decodeIfPresent(Double.self, forKey: .cornerRadius) ?? 0.05
        self.cornerRadius = min(max(rawCorner, 0.0), 0.18)
        self.surroundingsDimming = try c.decodeIfPresent(VisionSurroundingsDimming.self, forKey: .surroundingsDimming) ?? .off
        self.hideWindowChrome = try c.decodeIfPresent(Bool.self, forKey: .hideWindowChrome) ?? true
        self.windowPreset = try c.decodeIfPresent(VisionWindowPreset.self, forKey: .windowPreset) ?? .cinema16x9
    }
}

public struct PictureTuningConfig: Codable, Equatable, Sendable {
    public var sharpness: Double
    public var vibrance: Double
    public var brightness: Double
    public var contrast: Double

    public init(
        sharpness: Double = 0.0,
        vibrance: Double = 1.0,
        brightness: Double = 0.0,
        contrast: Double = 1.0
    ) {
        self.sharpness = min(max(sharpness, 0.0), 1.0)
        self.vibrance = min(max(vibrance, 0.5), 1.6)
        self.brightness = min(max(brightness, -0.25), 0.25)
        self.contrast = min(max(contrast, 0.7), 1.4)
    }

    public var isDefault: Bool {
        abs(sharpness) < 0.001
            && abs(vibrance - 1.0) < 0.001
            && abs(brightness) < 0.001
            && abs(contrast - 1.0) < 0.001
    }
}

public struct ControllerProfileConfig: Codable, Equatable, Sendable {
    public var swapNintendoFaceButtons: Bool
    public var leftStickDeadzone: Float
    public var rightStickDeadzone: Float
    public var triggerThreshold: Float
    public var enableGyroMotion: Bool
    public var enableGyroAimingToRightStick: Bool
    public var gyroSensitivity: Float
    public var virtualGamepadOpacity: Double
    public var virtualGamepadScale: Double
    public var autoHideControlsSeconds: Double
    public var putPlayStationInRestModeOnDisconnect: Bool

    public init(
        swapNintendoFaceButtons: Bool = false,
        leftStickDeadzone: Float = 0.12,
        rightStickDeadzone: Float = 0.12,
        triggerThreshold: Float = 0.02,
        enableGyroMotion: Bool = true,
        enableGyroAimingToRightStick: Bool = false,
        gyroSensitivity: Float = 1.0,
        virtualGamepadOpacity: Double = 0.72,
        virtualGamepadScale: Double = 1.0,
        autoHideControlsSeconds: Double = 4.0,
        putPlayStationInRestModeOnDisconnect: Bool = false
    ) {
        self.swapNintendoFaceButtons = swapNintendoFaceButtons
        self.leftStickDeadzone = min(max(leftStickDeadzone, 0.0), 0.45)
        self.rightStickDeadzone = min(max(rightStickDeadzone, 0.0), 0.45)
        self.triggerThreshold = min(max(triggerThreshold, 0.0), 0.35)
        self.enableGyroMotion = enableGyroMotion
        self.enableGyroAimingToRightStick = enableGyroAimingToRightStick
        self.gyroSensitivity = min(max(gyroSensitivity, 0.25), 3.0)
        self.virtualGamepadOpacity = min(max(virtualGamepadOpacity, 0.25), 1.0)
        self.virtualGamepadScale = min(max(virtualGamepadScale, 0.75), 1.35)
        self.autoHideControlsSeconds = max(0.0, autoHideControlsSeconds)
        self.putPlayStationInRestModeOnDisconnect = putPlayStationInRestModeOnDisconnect
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.swapNintendoFaceButtons = try c.decodeIfPresent(Bool.self, forKey: .swapNintendoFaceButtons) ?? false
        self.leftStickDeadzone = try c.decodeIfPresent(Float.self, forKey: .leftStickDeadzone) ?? 0.12
        self.rightStickDeadzone = try c.decodeIfPresent(Float.self, forKey: .rightStickDeadzone) ?? 0.12
        self.triggerThreshold = try c.decodeIfPresent(Float.self, forKey: .triggerThreshold) ?? 0.02
        self.enableGyroMotion = try c.decodeIfPresent(Bool.self, forKey: .enableGyroMotion) ?? true
        self.enableGyroAimingToRightStick = try c.decodeIfPresent(Bool.self, forKey: .enableGyroAimingToRightStick) ?? false
        self.gyroSensitivity = try c.decodeIfPresent(Float.self, forKey: .gyroSensitivity) ?? 1.0
        self.virtualGamepadOpacity = try c.decodeIfPresent(Double.self, forKey: .virtualGamepadOpacity) ?? 0.72
        self.virtualGamepadScale = try c.decodeIfPresent(Double.self, forKey: .virtualGamepadScale) ?? 1.0
        self.autoHideControlsSeconds = try c.decodeIfPresent(Double.self, forKey: .autoHideControlsSeconds) ?? 4.0
        self.putPlayStationInRestModeOnDisconnect = try c.decodeIfPresent(Bool.self, forKey: .putPlayStationInRestModeOnDisconnect) ?? false
    }
}

public enum StreamFrameRate: Int, CaseIterable, Codable, Sendable, Identifiable {
    case fps30 = 30
    case fps60 = 60
    case fps90 = 90
    case fps120 = 120

    public var id: Int { rawValue }

    public var displayName: String {
        "\(rawValue) Hz"
    }
}

public enum StreamColorMode: String, CaseIterable, Codable, Sendable, Identifiable {
    case auto
    case hdr10Bit
    case sdr10Bit
    case sdr8Bit

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .auto: "Auto (HDR10 if supported)"
        case .hdr10Bit: "HDR10 (10-bit BT.2020 PQ)"
        case .sdr10Bit: "SDR 10-bit"
        case .sdr8Bit: "SDR 8-bit (BT.709)"
        }
    }

    public var bitDepth: Int {
        switch self {
        case .auto, .hdr10Bit, .sdr10Bit: 10
        case .sdr8Bit: 8
        }
    }

    public var prefersHDR: Bool {
        self == .auto || self == .hdr10Bit
    }
}

public enum StreamVideoCodec: String, CaseIterable, Codable, Sendable, Identifiable {
    case auto
    case hevcMain10
    case av1
    case h264

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .auto: "Auto (HEVC Main10 / AV1)"
        case .hevcMain10: "HEVC / H.265 Main10"
        case .av1: "AV1 Hardware"
        case .h264: "H.264 (Compatibility)"
        }
    }
}

public enum StreamChromaSubsampling: String, CaseIterable, Codable, Sendable, Identifiable {
    case yuv420 = "4:2:0"
    case yuv444 = "4:4:4"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .yuv420: "YUV 4:2:0 (Standard)"
        case .yuv444: "YUV 4:4:4 (Crisp Text)"
        }
    }
}

public enum StreamAudioChannels: Int, CaseIterable, Codable, Sendable, Identifiable {
    case stereo = 2
    case surround51 = 6
    case surround71 = 8

    public var id: Int { rawValue }

    public var displayName: String {
        switch self {
        case .stereo: "Stereo (2.0)"
        case .surround51: "Surround 5.1"
        case .surround71: "Surround 7.1"
        }
    }
}

public enum StreamTransportPreference: String, CaseIterable, Identifiable, Codable, Sendable {
    case auto
    case webrtc
    case directLowLatency

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .auto: return "Auto (Optimal)"
        case .webrtc: return "WebRTC (Relay / Browser Compatible)"
        case .directLowLatency: return "Direct Low-Latency (NVST / Native)"
        }
    }
}

public struct StreamQualityConfig: Codable, Equatable, Sendable {
    public var resolution: StreamResolution
    public var frameRate: StreamFrameRate
    public var colorMode: StreamColorMode
    public var codec: StreamVideoCodec
    public var chromaSubsampling: StreamChromaSubsampling
    public var audioChannels: StreamAudioChannels
    public var maxBitrateMbps: Int
    public var enableMetalFXUpscaling: Bool
    public var lowLatencyPacing: Bool
    public var enableHaptics: Bool
    public var enablePointerLock: Bool
    public var enableMicrophone: Bool
    public var enableVirtualGamepad: Bool
    public var transportPreference: StreamTransportPreference
    public var scalingMode: StreamScalingMode
    public var pictureTuning: PictureTuningConfig
    public var controllerProfile: ControllerProfileConfig
    public var visionSpatial: VisionSpatialConfig
    public var displayNativeWidth: Int?
    public var displayNativeHeight: Int?
    public var displaySupportsHDR: Bool?

    public init(
        resolution: StreamResolution = .auto,
        frameRate: StreamFrameRate = .fps60,
        colorMode: StreamColorMode = .auto,
        codec: StreamVideoCodec = .auto,
        chromaSubsampling: StreamChromaSubsampling = .yuv420,
        audioChannels: StreamAudioChannels = .stereo,
        maxBitrateMbps: Int = 50,
        enableMetalFXUpscaling: Bool = true,
        lowLatencyPacing: Bool = true,
        enableHaptics: Bool = true,
        enablePointerLock: Bool = true,
        enableMicrophone: Bool = false,
        enableVirtualGamepad: Bool = false,
        transportPreference: StreamTransportPreference = .auto,
        scalingMode: StreamScalingMode = .fit,
        pictureTuning: PictureTuningConfig = PictureTuningConfig(),
        controllerProfile: ControllerProfileConfig = ControllerProfileConfig(),
        visionSpatial: VisionSpatialConfig = VisionSpatialConfig(),
        displayNativeWidth: Int? = nil,
        displayNativeHeight: Int? = nil,
        displaySupportsHDR: Bool? = nil
    ) {
        self.resolution = resolution
        self.frameRate = frameRate
        self.colorMode = colorMode
        self.codec = codec
        self.chromaSubsampling = chromaSubsampling
        self.audioChannels = audioChannels
        self.maxBitrateMbps = min(max(maxBitrateMbps, 15), 100)
        self.enableMetalFXUpscaling = enableMetalFXUpscaling
        self.lowLatencyPacing = lowLatencyPacing
        self.enableHaptics = enableHaptics
        self.enablePointerLock = enablePointerLock
        self.enableMicrophone = enableMicrophone
        self.enableVirtualGamepad = enableVirtualGamepad
        self.transportPreference = transportPreference
        self.scalingMode = scalingMode
        self.pictureTuning = pictureTuning
        self.controllerProfile = controllerProfile
        self.visionSpatial = visionSpatial
        self.displayNativeWidth = displayNativeWidth
        self.displayNativeHeight = displayNativeHeight
        self.displaySupportsHDR = displaySupportsHDR
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.resolution = try container.decodeIfPresent(StreamResolution.self, forKey: .resolution) ?? .auto
        self.frameRate = try container.decodeIfPresent(StreamFrameRate.self, forKey: .frameRate) ?? .fps60
        self.colorMode = try container.decodeIfPresent(StreamColorMode.self, forKey: .colorMode) ?? .auto
        self.codec = try container.decodeIfPresent(StreamVideoCodec.self, forKey: .codec) ?? .auto
        self.chromaSubsampling = try container.decodeIfPresent(StreamChromaSubsampling.self, forKey: .chromaSubsampling) ?? .yuv420
        self.audioChannels = try container.decodeIfPresent(StreamAudioChannels.self, forKey: .audioChannels) ?? .stereo
        let rawBitrate = try container.decodeIfPresent(Int.self, forKey: .maxBitrateMbps) ?? 50
        self.maxBitrateMbps = min(max(rawBitrate, 15), 100)
        self.enableMetalFXUpscaling = try container.decodeIfPresent(Bool.self, forKey: .enableMetalFXUpscaling) ?? true
        self.lowLatencyPacing = try container.decodeIfPresent(Bool.self, forKey: .lowLatencyPacing) ?? true
        self.enableHaptics = try container.decodeIfPresent(Bool.self, forKey: .enableHaptics) ?? true
        self.enablePointerLock = try container.decodeIfPresent(Bool.self, forKey: .enablePointerLock) ?? true
        self.enableMicrophone = try container.decodeIfPresent(Bool.self, forKey: .enableMicrophone) ?? false
        self.enableVirtualGamepad = try container.decodeIfPresent(Bool.self, forKey: .enableVirtualGamepad) ?? false
        self.transportPreference = try container.decodeIfPresent(StreamTransportPreference.self, forKey: .transportPreference) ?? .auto
        self.scalingMode = try container.decodeIfPresent(StreamScalingMode.self, forKey: .scalingMode) ?? .fit
        self.pictureTuning = try container.decodeIfPresent(PictureTuningConfig.self, forKey: .pictureTuning) ?? PictureTuningConfig()
        self.controllerProfile = try container.decodeIfPresent(ControllerProfileConfig.self, forKey: .controllerProfile) ?? ControllerProfileConfig()
        self.visionSpatial = try container.decodeIfPresent(VisionSpatialConfig.self, forKey: .visionSpatial) ?? VisionSpatialConfig()
        self.displayNativeWidth = try container.decodeIfPresent(Int.self, forKey: .displayNativeWidth)
        self.displayNativeHeight = try container.decodeIfPresent(Int.self, forKey: .displayNativeHeight)
        self.displaySupportsHDR = try container.decodeIfPresent(Bool.self, forKey: .displaySupportsHDR)
    }

    public var effectiveDimensions: (width: Int, height: Int) {
        if resolution == .auto {
            return StreamResolution.recommendedAutoDimensions(
                displayWidth: displayNativeWidth ?? 1920,
                displayHeight: displayNativeHeight ?? 1080
            )
        }
        return resolution.dimensions
    }

    public var effectiveWireResolution: String {
        let dims = effectiveDimensions
        return "\(dims.width)x\(dims.height)"
    }

    public var effectiveResolutionSummary: String {
        if resolution == .auto {
            let dims = effectiveDimensions
            return "Auto (\(dims.width)×\(dims.height))"
        }
        return resolution.displayName
    }

    public var effectivePrefersHDR: Bool {
        colorMode == .auto ? (displaySupportsHDR ?? true) : colorMode.prefersHDR
    }

    public var effectiveBitDepth: Int {
        colorMode == .auto ? ((displaySupportsHDR ?? true) ? 10 : 8) : colorMode.bitDepth
    }

    public var effectiveColorSummary: String {
        switch colorMode {
        case .auto:
            (displaySupportsHDR ?? true) ? "Auto (10-bit HDR)" : "Auto (SDR)"
        case .hdr10Bit:
            "HDR10 (10-bit)"
        case .sdr10Bit:
            "SDR 10-bit"
        case .sdr8Bit:
            "SDR 8-bit"
        }
    }

    public var maxBitrateKbps: Int {
        min(max(maxBitrateMbps, 15), 100) * 1000
    }
}

public struct GameProfileOverride: Codable, Equatable, Sendable {
    public var resolution: StreamResolution?
    public var frameRate: StreamFrameRate?
    public var maxBitrateMbps: Int?
    public var preferHDR10Bit: Bool?
    public var deadzone: Float?
    public var gyroToMouse: Bool?

    public init(
        resolution: StreamResolution? = nil,
        frameRate: StreamFrameRate? = nil,
        maxBitrateMbps: Int? = nil,
        preferHDR10Bit: Bool? = nil,
        deadzone: Float? = nil,
        gyroToMouse: Bool? = nil
    ) {
        self.resolution = resolution
        self.frameRate = frameRate
        self.maxBitrateMbps = maxBitrateMbps
        self.preferHDR10Bit = preferHDR10Bit
        self.deadzone = deadzone
        self.gyroToMouse = gyroToMouse
    }
}

public extension StreamQualityConfig {
    func applying(_ override: GameProfileOverride?) -> StreamQualityConfig {
        guard let override else { return self }
        var copy = self
        if let resolution = override.resolution {
            copy.resolution = resolution
        }
        if let frameRate = override.frameRate {
            copy.frameRate = frameRate
        }
        if let maxBitrateMbps = override.maxBitrateMbps {
            copy.maxBitrateMbps = min(max(maxBitrateMbps, 15), 100)
        }
        if let preferHDR = override.preferHDR10Bit {
            copy.colorMode = preferHDR ? .hdr10Bit : .sdr8Bit
        }
        if let deadzone = override.deadzone {
            let clamped = min(max(deadzone, 0.0), 0.45)
            copy.controllerProfile.leftStickDeadzone = clamped
            copy.controllerProfile.rightStickDeadzone = clamped
        }
        if let gyroToMouse = override.gyroToMouse {
            copy.controllerProfile.enableGyroAimingToRightStick = gyroToMouse
        }
        return copy
    }
}

public struct PrismSyncBundle: Codable, Equatable, Sendable {
    public var version: Int
    public var exportedAt: String
    public var quality: StreamQualityConfig
    public var favorites: [CatalogItem]
    public var hosts: [ManualHostEntry]
    public var gameProfiles: [String: GameProfileOverride]

    public init(
        version: Int = 1,
        exportedAt: String = "",
        quality: StreamQualityConfig,
        favorites: [CatalogItem] = [],
        hosts: [ManualHostEntry] = [],
        gameProfiles: [String: GameProfileOverride] = [:]
    ) {
        self.version = version
        self.exportedAt = exportedAt
        self.quality = quality
        self.favorites = favorites
        self.hosts = hosts
        self.gameProfiles = gameProfiles
    }
}
