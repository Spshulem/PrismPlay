import Foundation

public enum StreamResolution: String, CaseIterable, Codable, Sendable, Identifiable {
    case auto
    case p1080
    case p1440
    case uhd4K
    case uhd5K

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .auto: "Auto (Display)"
        case .p1080: "1080p (1920×1080)"
        case .p1440: "1440p (2560×1440)"
        case .uhd4K: "4K (3840×2160)"
        case .uhd5K: "5K (5120×2880)"
        }
    }

    public var dimensions: (width: Int, height: Int) {
        switch self {
        case .auto: (3840, 2160)
        case .p1080: (1920, 1080)
        case .p1440: (2560, 1440)
        case .uhd4K: (3840, 2160)
        case .uhd5K: (5120, 2880)
        }
    }

    public var wireResolutionString: String {
        let dims = dimensions
        return "\(dims.width)x\(dims.height)"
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

    public init(
        resolution: StreamResolution = .uhd5K,
        frameRate: StreamFrameRate = .fps120,
        colorMode: StreamColorMode = .hdr10Bit,
        codec: StreamVideoCodec = .hevcMain10,
        chromaSubsampling: StreamChromaSubsampling = .yuv420,
        audioChannels: StreamAudioChannels = .stereo,
        maxBitrateMbps: Int = 75,
        enableMetalFXUpscaling: Bool = true,
        lowLatencyPacing: Bool = true,
        enableHaptics: Bool = true,
        enablePointerLock: Bool = true,
        enableMicrophone: Bool = false,
        enableVirtualGamepad: Bool = false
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
    }

    public var maxBitrateKbps: Int {
        min(max(maxBitrateMbps, 15), 100) * 1000
    }
}
