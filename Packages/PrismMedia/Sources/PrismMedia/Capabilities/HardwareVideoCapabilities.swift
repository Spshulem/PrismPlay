import Foundation
import Metal
import VideoToolbox

#if os(macOS)
import AppKit
#elseif os(iOS)
import UIKit
#endif

#if canImport(MetalFX)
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
    public let gpuName: String

    public init(
        supportsHEVCHardwareDecode: Bool,
        supportsAV1HardwareDecode: Bool,
        supports10BitDecode: Bool,
        supportsMetalFX: Bool,
        maxDisplayRefreshRate: Int,
        edrHeadroom: Double,
        supportsHDRDisplay: Bool,
        gpuName: String
    ) {
        self.supportsHEVCHardwareDecode = supportsHEVCHardwareDecode
        self.supportsAV1HardwareDecode = supportsAV1HardwareDecode
        self.supports10BitDecode = supports10BitDecode
        self.supportsMetalFX = supportsMetalFX
        self.maxDisplayRefreshRate = maxDisplayRefreshRate
        self.edrHeadroom = edrHeadroom
        self.supportsHDRDisplay = supportsHDRDisplay
        self.gpuName = gpuName
    }

    @MainActor
    public static func detect() -> HardwareVideoCapabilities {
        let hevcHW = VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC)
        let av1HW = VTIsHardwareDecodeSupported(kCMVideoCodecType_AV1)
        let device = MTLCreateSystemDefaultDevice()
        let gpuName = device?.name ?? "Unavailable"

        var metalFXSupported = false
        #if canImport(MetalFX)
        if let device {
            metalFXSupported = MTLFXSpatialScalerDescriptor.supportsDevice(device)
        }
        #endif

        let refreshRate: Int
        let headroom: Double
        #if os(macOS)
        let screen = NSScreen.main ?? NSScreen.screens.first
        refreshRate = max(60, screen?.maximumFramesPerSecond ?? 60)
        headroom = Double(screen?.maximumPotentialExtendedDynamicRangeColorComponentValue ?? 1.0)
        #elseif os(iOS)
        let screen = UIScreen.main
        refreshRate = max(60, screen.maximumFramesPerSecond)
        headroom = Double(screen.potentialEDRHeadroom)
        #elseif os(visionOS)
        refreshRate = 90
        headroom = 2.0
        #endif

        return HardwareVideoCapabilities(
            supportsHEVCHardwareDecode: hevcHW,
            supportsAV1HardwareDecode: av1HW,
            supports10BitDecode: hevcHW || av1HW,
            supportsMetalFX: metalFXSupported,
            maxDisplayRefreshRate: refreshRate,
            edrHeadroom: headroom,
            supportsHDRDisplay: headroom > 1.05,
            gpuName: gpuName
        )
    }
}
