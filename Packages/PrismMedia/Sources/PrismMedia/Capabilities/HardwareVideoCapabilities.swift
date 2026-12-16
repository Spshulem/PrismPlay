import Foundation
import Metal
import VideoToolbox

#if os(macOS)
import AppKit
#elseif os(iOS) || os(tvOS)
import UIKit
#endif

#if canImport(MetalFX) && !os(tvOS)
import MetalFX
#endif

public struct HardwareVideoCapabilities: Equatable, Sendable {
    public let supportsHEVCHardwareDecode: Bool
    public let supportsAV1HardwareDecode: Bool
    public let supports10BitDecode: Bool
    public let supportsMetalFX: Bool
    public let maxDisplayRefreshRate: Int
    public let edrHeadroom: Double
    public let supportsHDRDisplay: Bool
    public let displayPixelWidth: Int
    public let displayPixelHeight: Int
    public let gpuName: String

    public init(
        supportsHEVCHardwareDecode: Bool,
        supportsAV1HardwareDecode: Bool,
        supports10BitDecode: Bool,
        supportsMetalFX: Bool,
        maxDisplayRefreshRate: Int,
        edrHeadroom: Double,
        supportsHDRDisplay: Bool,
        displayPixelWidth: Int = 1920,
        displayPixelHeight: Int = 1080,
        gpuName: String
    ) {
        self.supportsHEVCHardwareDecode = supportsHEVCHardwareDecode
        self.supportsAV1HardwareDecode = supportsAV1HardwareDecode
        self.supports10BitDecode = supports10BitDecode
        self.supportsMetalFX = supportsMetalFX
        self.maxDisplayRefreshRate = maxDisplayRefreshRate
        self.edrHeadroom = edrHeadroom
        self.supportsHDRDisplay = supportsHDRDisplay
        self.displayPixelWidth = displayPixelWidth
        self.displayPixelHeight = displayPixelHeight
        self.gpuName = gpuName
    }

    @MainActor
    public static func detect() -> HardwareVideoCapabilities {
        let hevcHW = VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC)
        let av1HW = VTIsHardwareDecodeSupported(kCMVideoCodecType_AV1)
        let device = MTLCreateSystemDefaultDevice()
        let gpuName = device?.name ?? "Unavailable"

        var metalFXSupported = false
        #if canImport(MetalFX) && !os(tvOS)
        if let device {
            metalFXSupported = MTLFXSpatialScalerDescriptor.supportsDevice(device)
        }
        #endif

        let refreshRate: Int
        let headroom: Double
        let rawW: Int
        let rawH: Int
        #if os(macOS)
        let screen = NSScreen.main ?? NSScreen.screens.first
        refreshRate = max(60, screen?.maximumFramesPerSecond ?? 60)
        headroom = Double(screen?.maximumPotentialExtendedDynamicRangeColorComponentValue ?? 1.0)
        let scale = screen?.backingScaleFactor ?? 2.0
        rawW = Int(((screen?.frame.width ?? 1440) * scale).rounded())
        rawH = Int(((screen?.frame.height ?? 900) * scale).rounded())
        #elseif os(iOS)
        let screen = UIScreen.main
        refreshRate = max(60, screen.maximumFramesPerSecond)
        headroom = Double(screen.potentialEDRHeadroom)
        rawW = Int(screen.nativeBounds.width.rounded())
        rawH = Int(screen.nativeBounds.height.rounded())
        #elseif os(tvOS)
        let screen = UIScreen.main
        refreshRate = max(60, screen.maximumFramesPerSecond)
        headroom = 2.0
        rawW = Int(screen.nativeBounds.width.rounded())
        rawH = Int(screen.nativeBounds.height.rounded())
        #elseif os(visionOS)
        refreshRate = 90
        headroom = 2.0
        rawW = 2560
        rawH = 1440
        #endif

        return HardwareVideoCapabilities(
            supportsHEVCHardwareDecode: hevcHW,
            supportsAV1HardwareDecode: av1HW,
            supports10BitDecode: hevcHW || av1HW,
            supportsMetalFX: metalFXSupported,
            maxDisplayRefreshRate: refreshRate,
            edrHeadroom: headroom,
            supportsHDRDisplay: headroom > 1.05,
            displayPixelWidth: max(rawW, rawH),
            displayPixelHeight: min(rawW, rawH),
            gpuName: gpuName
        )
    }
}
