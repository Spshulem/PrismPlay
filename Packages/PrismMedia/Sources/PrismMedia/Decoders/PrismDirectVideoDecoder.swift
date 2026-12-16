import CoreMedia
import CoreVideo
import Foundation
import os.log
import PrismCore
import Synchronization
import VideoToolbox

private nonisolated let directDecoderLog = Logger(subsystem: "org.prismplay", category: "DirectVideoDecoder")

public enum DirectVideoCodec: String, Codable, Sendable {
    case h264
    case hevc
    case av1
}

/// Hardware VideoToolbox decoder for non-WebRTC direct transport providers
/// (Moonlight/Sunshine, PlayStation Remote Play, and GFN Direct NVST).
public final nonisolated class PrismDirectVideoDecoder: @unchecked Sendable {
    public let codec: DirectVideoCodec
    private let sink: any VideoFrameSink
    private let stateLock = Mutex<DecoderState>(DecoderState())

    private struct DecoderState: @unchecked Sendable {
        var videoFormat: CMVideoFormatDescription?
        var parameterSignature: [Data] = []
        var av1Config: AV1StreamConfiguration?
        var session: VTDecompressionSession?
        var decodedFrameCount: UInt64 = 0
    }

    public init(codec: DirectVideoCodec, sink: any VideoFrameSink) {
        self.codec = codec
        self.sink = sink
    }

    deinit {
        invalidate()
    }

    public var hasConfiguredFormat: Bool {
        stateLock.withLock { $0.videoFormat != nil }
    }

    public var decodedFrameCount: UInt64 {
        stateLock.withLock { $0.decodedFrameCount }
    }

    public func invalidate() {
        let existingSession: VTDecompressionSession? = stateLock.withLock { state in
            let s = state.session
            state.session = nil
            state.videoFormat = nil
            state.parameterSignature = []
            state.av1Config = nil
            return s
        }
        if let existingSession {
            VTDecompressionSessionWaitForAsynchronousFrames(existingSession)
            VTDecompressionSessionInvalidate(existingSession)
        }
    }

    @discardableResult
    public func decodeAccessUnit(_ data: Data, timestampNs: Int64) -> Bool {
        guard !data.isEmpty else { return false }

        switch codec {
        case .h264:
            return decodeH264(data: data, timestampNs: timestampNs)
        case .hevc:
            return decodeHEVC(data: data, timestampNs: timestampNs)
        case .av1:
            return decodeAV1(data: data, timestampNs: timestampNs)
        }
    }

    // MARK: - Codec Paths

    private func decodeH264(data: Data, timestampNs: Int64) -> Bool {
        let nalus = Self.scanAnnexBNALUs(in: data, isHEVC: false)
        guard !nalus.isEmpty else { return false }

        let sps = nalus.filter { $0.type == 7 }
        let pps = nalus.filter { $0.type == 8 }
        if !sps.isEmpty, !pps.isEmpty {
            let paramUnits = sps + pps
            let sig = paramUnits.map { Data(data[$0.range]) }
            let changed = stateLock.withLock { $0.parameterSignature != sig }
            if changed, let format = Self.makeH264FormatDescription(data: data, units: paramUnits) {
                replaceFormat(format, signature: sig)
            }
        }

        guard let format = stateLock.withLock({ $0.videoFormat }),
              let blockBuffer = H265AnnexBConverter.makeAVCCBlockBuffer(data: data, nalus: nalus),
              let sampleBuffer = Self.makeSampleBuffer(dataBuffer: blockBuffer, format: format)
        else {
            return false
        }
        return submitSampleBuffer(sampleBuffer, format: format, timestampNs: timestampNs)
    }

    private func decodeHEVC(data: Data, timestampNs: Int64) -> Bool {
        let nalus = H265AnnexBConverter.nalUnits(in: data)
        guard !nalus.isEmpty else { return false }

        if let paramSets = H265AnnexBConverter.parameterSets(in: data, nalus: nalus) {
            let changed = stateLock.withLock { $0.parameterSignature != paramSets.signature }
            if changed, let format = Self.makeHEVCFormatDescription(data: data, units: paramSets.units) {
                replaceFormat(format, signature: paramSets.signature)
            }
        }

        guard let format = stateLock.withLock({ $0.videoFormat }),
              let blockBuffer = H265AnnexBConverter.makeAVCCBlockBuffer(data: data, nalus: nalus),
              let sampleBuffer = Self.makeSampleBuffer(dataBuffer: blockBuffer, format: format)
        else {
            return false
        }
        return submitSampleBuffer(sampleBuffer, format: format, timestampNs: timestampNs)
    }

    private func decodeAV1(data: Data, timestampNs: Int64) -> Bool {
        do {
            if let nextConfig = try AV1StreamConfiguration.parse(from: data) {
                let changed = stateLock.withLock { $0.av1Config != nextConfig }
                if changed, let format = Self.makeAV1FormatDescription(config: nextConfig) {
                    let oldSession: VTDecompressionSession? = stateLock.withLock { state in
                        state.av1Config = nextConfig
                        let formatChanged = state.videoFormat.map { !CMFormatDescriptionEqual($0, otherFormatDescription: format) } ?? true
                        guard formatChanged else { return nil }
                        state.videoFormat = format
                        let old = state.session
                        state.session = nil
                        return old
                    }
                    if let oldSession {
                        VTDecompressionSessionWaitForAsynchronousFrames(oldSession)
                        VTDecompressionSessionInvalidate(oldSession)
                    }
                }
            }
        } catch {
            directDecoderLog.error("Invalid AV1 configuration OBU: \(error.localizedDescription)")
            return false
        }

        guard let format = stateLock.withLock({ $0.videoFormat }),
              let blockBuffer = Self.makeRawBlockBuffer(data: data),
              let sampleBuffer = Self.makeSampleBuffer(dataBuffer: blockBuffer, format: format)
        else {
            return false
        }
        return submitSampleBuffer(sampleBuffer, format: format, timestampNs: timestampNs)
    }

    // MARK: - Session & Output

    private func replaceFormat(_ format: CMVideoFormatDescription, signature: [Data]) {
        let oldSession: VTDecompressionSession? = stateLock.withLock { state in
            state.parameterSignature = signature
            let changed = state.videoFormat.map { !CMFormatDescriptionEqual($0, otherFormatDescription: format) } ?? true
            guard changed else { return nil }
            state.videoFormat = format
            let old = state.session
            state.session = nil
            return old
        }
        if let oldSession {
            VTDecompressionSessionWaitForAsynchronousFrames(oldSession)
            VTDecompressionSessionInvalidate(oldSession)
        }
    }

    private func ensureSession(format: CMVideoFormatDescription) -> VTDecompressionSession? {
        if let existing = stateLock.withLock({ $0.session }) {
            return existing
        }
        let bitstream = PrismVideoPixelFormat.inspectBitstream(from: format)
        let candidates = PrismVideoPixelFormat.preferredUncompressedMetalFormats(for: bitstream)
        for pixelFormat in candidates {
            let attributes: [CFString: Any] = [
                kCVPixelBufferPixelFormatTypeKey: NSNumber(value: pixelFormat),
                kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
                kCVPixelBufferMetalCompatibilityKey: true,
            ]
            var newSession: VTDecompressionSession?
            let status = VTDecompressionSessionCreate(
                allocator: kCFAllocatorDefault,
                formatDescription: format,
                decoderSpecification: nil,
                imageBufferAttributes: attributes as CFDictionary,
                outputCallback: nil,
                decompressionSessionOut: &newSession
            )
            if status == noErr, let newSession {
                VTSessionSetProperty(newSession, key: kVTDecompressionPropertyKey_RealTime, value: kCFBooleanTrue)
                stateLock.withLock { state in
                    state.session = newSession
                }
                directDecoderLog.info("Direct VTDecompressionSession created (\(self.codec.rawValue)) pixelFormat=\(PrismVideoPixelFormat.fourCCString(pixelFormat))")
                return newSession
            }
        }
        directDecoderLog.error("Direct VTDecompressionSessionCreate failed (\(self.codec.rawValue)) for all candidate pixel formats")
        return nil
    }

    private func submitSampleBuffer(
        _ sampleBuffer: CMSampleBuffer,
        format: CMVideoFormatDescription,
        timestampNs: Int64
    ) -> Bool {
        guard var session = ensureSession(format: format) else { return false }

        let decodeFailed = Mutex(false)
        let handler: VTDecompressionOutputHandler = { [weak self] status, _, imageBuffer, _, _ in
            guard let self, status == noErr, let imageBuffer else {
                decodeFailed.withLock { $0 = true }
                return
            }
            let frame = Self.makeDecodedFrame(pixelBuffer: imageBuffer, timestampNs: timestampNs)
            self.stateLock.withLock { $0.decodedFrameCount &+= 1 }
            self.sink.submitDecodedFrame(frame)
        }

        var status = VTDecompressionSessionDecodeFrame(
            session,
            sampleBuffer: sampleBuffer,
            flags: [],
            infoFlagsOut: nil,
            outputHandler: handler
        )
        if status == kVTInvalidSessionErr {
            let oldSession = stateLock.withLock { state -> VTDecompressionSession? in
                let old = state.session
                state.session = nil
                return old
            }
            if let oldSession {
                VTDecompressionSessionInvalidate(oldSession)
            }
            guard let recreated = ensureSession(format: format) else { return false }
            session = recreated
            status = VTDecompressionSessionDecodeFrame(
                session,
                sampleBuffer: sampleBuffer,
                flags: [],
                infoFlagsOut: nil,
                outputHandler: handler
            )
        }
        return status == noErr && !decodeFailed.withLock { $0 }
    }

    // MARK: - Helpers

    public static func makeDecodedFrame(pixelBuffer: CVPixelBuffer, timestampNs: Int64) -> DecodedPixelFrame {
        let fmt = CVPixelBufferGetPixelFormatType(pixelBuffer)
        let is10Bit = PrismVideoPixelFormat.isLikely10Bit(fmt, pixelBuffer: pixelBuffer)

        let transfer = CVBufferCopyAttachment(pixelBuffer, kCVImageBufferTransferFunctionKey, nil) as? String
        let colorSpace: PixelColorSpace
        let isHDR: Bool
        if transfer == (kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ as String) {
            colorSpace = .hdr10PQ
            isHDR = true
        } else if transfer == (kCVImageBufferTransferFunction_ITU_R_2100_HLG as String) {
            colorSpace = .hdrHLG
            isHDR = true
        } else {
            colorSpace = .sdr709
            isHDR = false
        }

        return DecodedPixelFrame(
            pixelBuffer: pixelBuffer,
            timestampNs: timestampNs,
            width: CVPixelBufferGetWidth(pixelBuffer),
            height: CVPixelBufferGetHeight(pixelBuffer),
            is10Bit: is10Bit,
            isHDR: isHDR,
            colorSpace: colorSpace
        )
    }

    public static func scanAnnexBNALUs(in data: Data, isHEVC: Bool) -> [H265AnnexBConverter.NALUnit] {
        if isHEVC {
            return H265AnnexBConverter.nalUnits(in: data)
        }
        return data.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress else { return [] }
            let bytes = base.assumingMemoryBound(to: UInt8.self)
            var units: [H265AnnexBConverter.NALUnit] = []
            var payloadStart: Int?
            var index = 0

            while index + 2 < rawBuffer.count {
                let startCodeLen: Int?
                if index + 3 < rawBuffer.count,
                   bytes[index] == 0, bytes[index + 1] == 0, bytes[index + 2] == 0, bytes[index + 3] == 1
                {
                    startCodeLen = 4
                } else if bytes[index] == 0, bytes[index + 1] == 0, bytes[index + 2] == 1 {
                    startCodeLen = 3
                } else {
                    startCodeLen = nil
                }

                guard let startCodeLen else {
                    index += 1
                    continue
                }
                if let payloadStart, index > payloadStart {
                    units.append(.init(range: payloadStart ..< index, type: bytes[payloadStart] & 0x1F))
                }
                payloadStart = index + startCodeLen
                index += startCodeLen
            }

            if let payloadStart, payloadStart < rawBuffer.count {
                units.append(.init(range: payloadStart ..< rawBuffer.count, type: bytes[payloadStart] & 0x1F))
            }
            return units
        }
    }

    private static func makeH264FormatDescription(
        data: Data,
        units: [H265AnnexBConverter.NALUnit]
    ) -> CMVideoFormatDescription? {
        var format: CMVideoFormatDescription?
        let status = data.withUnsafeBytes { rawBuffer -> OSStatus in
            guard let base = rawBuffer.baseAddress else { return kCMFormatDescriptionError_InvalidParameter }
            var pointers = units.map {
                base.advanced(by: $0.range.lowerBound).assumingMemoryBound(to: UInt8.self)
            }
            var sizes = units.map(\.range.count)
            return CMVideoFormatDescriptionCreateFromH264ParameterSets(
                allocator: kCFAllocatorDefault,
                parameterSetCount: units.count,
                parameterSetPointers: &pointers,
                parameterSetSizes: &sizes,
                nalUnitHeaderLength: 4,
                formatDescriptionOut: &format
            )
        }
        return status == noErr ? format : nil
    }

    private static func makeHEVCFormatDescription(
        data: Data,
        units: [H265AnnexBConverter.NALUnit]
    ) -> CMVideoFormatDescription? {
        var format: CMVideoFormatDescription?
        let status = data.withUnsafeBytes { rawBuffer -> OSStatus in
            guard let base = rawBuffer.baseAddress else { return kCMFormatDescriptionError_InvalidParameter }
            var pointers = units.map {
                base.advanced(by: $0.range.lowerBound).assumingMemoryBound(to: UInt8.self)
            }
            var sizes = units.map(\.range.count)
            return CMVideoFormatDescriptionCreateFromHEVCParameterSets(
                allocator: kCFAllocatorDefault,
                parameterSetCount: units.count,
                parameterSetPointers: &pointers,
                parameterSetSizes: &sizes,
                nalUnitHeaderLength: 4,
                extensions: nil,
                formatDescriptionOut: &format
            )
        }
        return status == noErr ? format : nil
    }

    private static func makeAV1FormatDescription(config: AV1StreamConfiguration) -> CMVideoFormatDescription? {
        let extensions: [CFString: Any] = [
            kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms: [
                "av1C": config.codecConfigurationRecord as CFData,
            ] as CFDictionary,
        ]
        var format: CMVideoFormatDescription?
        let status = CMVideoFormatDescriptionCreate(
            allocator: kCFAllocatorDefault,
            codecType: kCMVideoCodecType_AV1,
            width: Int32(config.width),
            height: Int32(config.height),
            extensions: extensions as CFDictionary,
            formatDescriptionOut: &format
        )
        return status == noErr ? format : nil
    }

    private static func makeRawBlockBuffer(data: Data) -> CMBlockBuffer? {
        var blockBuffer: CMBlockBuffer?
        let createStatus = CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault,
            memoryBlock: nil,
            blockLength: data.count,
            blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil,
            offsetToData: 0,
            dataLength: data.count,
            flags: kCMBlockBufferAssureMemoryNowFlag,
            blockBufferOut: &blockBuffer
        )
        guard createStatus == noErr, let blockBuffer else { return nil }
        let replaceStatus = data.withUnsafeBytes { rawBuffer -> OSStatus in
            guard let base = rawBuffer.baseAddress else { return kCMBlockBufferBadLengthParameterErr }
            return CMBlockBufferReplaceDataBytes(
                with: base,
                blockBuffer: blockBuffer,
                offsetIntoDestination: 0,
                dataLength: data.count
            )
        }
        return replaceStatus == noErr ? blockBuffer : nil
    }

    private static func makeSampleBuffer(
        dataBuffer: CMBlockBuffer,
        format: CMVideoFormatDescription
    ) -> CMSampleBuffer? {
        var sampleBuffer: CMSampleBuffer?
        var sampleSize = CMBlockBufferGetDataLength(dataBuffer)
        let status = CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault,
            dataBuffer: dataBuffer,
            formatDescription: format,
            sampleCount: 1,
            sampleTimingEntryCount: 0,
            sampleTimingArray: nil,
            sampleSizeEntryCount: 1,
            sampleSizeArray: &sampleSize,
            sampleBufferOut: &sampleBuffer
        )
        return status == noErr ? sampleBuffer : nil
    }
}
