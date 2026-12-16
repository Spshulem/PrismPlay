import CoreMedia
import CoreVideo
import Foundation

public nonisolated enum PrismChromaLayout: Int, Sendable {
    case monochrome = 0
    case yuv420 = 1
    case yuv422 = 2
    case yuv444 = 3
}

public nonisolated struct PrismBitstreamFormat: Equatable, Sendable {
    public var bitDepth: Int
    public var chroma: PrismChromaLayout

    public init(bitDepth: Int = 8, chroma: PrismChromaLayout = .yuv420) {
        self.bitDepth = bitDepth
        self.chroma = chroma
    }

    public var isTenBit: Bool { bitDepth > 8 }
}

/// Shared uncompressed Metal-compatible pixel-format inspection and negotiation
/// across VideoToolbox decoders and `PrismMetalRenderer`.
public nonisolated enum PrismVideoPixelFormat {
    public static let biPlanar8BitFormats: Set<OSType> = [
        kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
        kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
        kCVPixelFormatType_422YpCbCr8BiPlanarVideoRange,
        kCVPixelFormatType_422YpCbCr8BiPlanarFullRange,
        kCVPixelFormatType_444YpCbCr8BiPlanarVideoRange,
        kCVPixelFormatType_444YpCbCr8BiPlanarFullRange,
    ]

    public static let biPlanar10BitFormats: Set<OSType> = [
        kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
        kCVPixelFormatType_420YpCbCr10BiPlanarFullRange,
        kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange,
        kCVPixelFormatType_422YpCbCr10BiPlanarFullRange,
        kCVPixelFormatType_444YpCbCr10BiPlanarVideoRange,
        kCVPixelFormatType_444YpCbCr10BiPlanarFullRange,
    ]

    public static let fullRangeFormats: Set<OSType> = [
        kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
        kCVPixelFormatType_422YpCbCr8BiPlanarFullRange,
        kCVPixelFormatType_444YpCbCr8BiPlanarFullRange,
        kCVPixelFormatType_420YpCbCr10BiPlanarFullRange,
        kCVPixelFormatType_422YpCbCr10BiPlanarFullRange,
        kCVPixelFormatType_444YpCbCr10BiPlanarFullRange,
    ]

    public static func inspectBitstream(from formatDescription: CMFormatDescription) -> PrismBitstreamFormat {
        guard let atoms = CMFormatDescriptionGetExtension(
            formatDescription,
            extensionKey: kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms
        ) as? [String: Any] else {
            return PrismBitstreamFormat()
        }
        if let hvcC = atoms["hvcC"] as? Data {
            return inspectHEVC(hvcC: hvcC)
        }
        if let av1C = atoms["av1C"] as? Data {
            return inspectAV1(av1C: av1C)
        }
        return PrismBitstreamFormat()
    }

    public static func inspectHEVC(hvcC record: Data) -> PrismBitstreamFormat {
        guard record.count >= 19 else { return PrismBitstreamFormat() }
        let base = record.startIndex
        let chroma = PrismChromaLayout(rawValue: Int(record[base + 16] & 0x3)) ?? .yuv420
        let bitDepth = 8 + Int(record[base + 17] & 0x7)
        return PrismBitstreamFormat(bitDepth: bitDepth, chroma: chroma)
    }

    public static func inspectAV1(av1C record: Data) -> PrismBitstreamFormat {
        guard record.count >= 3 else { return PrismBitstreamFormat() }
        let flags = record[record.startIndex + 2]
        let twelveBit = (flags & 0x20) != 0
        let highBitDepth = (flags & 0x40) != 0
        let bitDepth = twelveBit ? 12 : (highBitDepth ? 10 : 8)
        let monochrome = (flags & 0x10) != 0
        let subX = (flags & 0x08) != 0
        let subY = (flags & 0x04) != 0
        let chroma: PrismChromaLayout = if monochrome {
            .monochrome
        } else if subX && subY {
            .yuv420
        } else if !subX && !subY {
            .yuv444
        } else {
            .yuv422
        }
        return PrismBitstreamFormat(bitDepth: bitDepth, chroma: chroma)
    }

    /// Always returns uncompressed Metal-sampleable biplanar formats, best match first,
    /// ending with `kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange` as universal fallback.
    public static func preferredUncompressedMetalFormats(for bitstream: PrismBitstreamFormat) -> [OSType] {
        switch (bitstream.chroma, bitstream.isTenBit) {
        case (.yuv444, true):
            [
                kCVPixelFormatType_444YpCbCr10BiPlanarVideoRange,
                kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
                kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            ]
        case (.yuv422, true):
            [
                kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange,
                kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
                kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            ]
        case (_, true):
            [
                kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
                kCVPixelFormatType_420YpCbCr10BiPlanarFullRange,
                kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            ]
        case (.yuv444, false):
            [
                kCVPixelFormatType_444YpCbCr8BiPlanarVideoRange,
                kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            ]
        case (.yuv422, false):
            [
                kCVPixelFormatType_422YpCbCr8BiPlanarVideoRange,
                kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            ]
        case (_, false):
            [
                kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
            ]
        }
    }

    public static func isDirectMetalBiPlanar10Bit(_ format: OSType) -> Bool {
        biPlanar10BitFormats.contains(format)
    }

    public static func isDirectMetalBiPlanar8Bit(_ format: OSType) -> Bool {
        biPlanar8BitFormats.contains(format)
    }

    public static func isDirectMetalSupported(_ format: OSType) -> Bool {
        isDirectMetalBiPlanar8Bit(format)
            || isDirectMetalBiPlanar10Bit(format)
            || format == kCVPixelFormatType_32BGRA
    }

    public static func isFullRange(_ format: OSType) -> Bool {
        fullRangeFormats.contains(format)
    }

    public static func isLikely10Bit(_ format: OSType, pixelBuffer: CVPixelBuffer) -> Bool {
        if isDirectMetalBiPlanar10Bit(format) {
            return true
        }
        if let transfer = CVBufferCopyAttachment(pixelBuffer, kCVImageBufferTransferFunctionKey, nil) as? String,
           transfer == (kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ as String)
            || transfer == (kCVImageBufferTransferFunction_ITU_R_2100_HLG as String)
        {
            return true
        }
        let code = fourCCString(format)
        return code.contains("10") || code.hasPrefix("x4") || code.hasPrefix("xf") || code.hasPrefix("&x") || code == "p420"
    }

    public static func fourCCString(_ format: OSType) -> String {
        let chars: [CChar] = [
            CChar((format >> 24) & 0xFF),
            CChar((format >> 16) & 0xFF),
            CChar((format >> 8) & 0xFF),
            CChar(format & 0xFF),
            0,
        ]
        let bytes = chars.dropLast().map { UInt8(bitPattern: $0) }
        return String(bytes: bytes, encoding: .ascii) ?? String(format: "0x%08x", format)
    }
}
