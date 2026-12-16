import CoreMedia
import Foundation
@preconcurrency import LiveKitWebRTC
import os.log
import Synchronization
import VideoToolbox

private nonisolated let av1Log = Logger(subsystem: "org.prismplay", category: "AV1Decoder")

/// Hardware VideoToolbox AV1 decoder for Apple Silicon devices with hardware AV1 decode.
public final nonisolated class PrismAV1Decoder: NSObject, LKRTCVideoDecoder, @unchecked Sendable {
    private var callback: RTCVideoDecoderCallback?
    private var configuration: AV1StreamConfiguration?
    private var videoFormat: CMVideoFormatDescription?
    private var session: VTDecompressionSession?

    public func setCallback(_ callback: @escaping RTCVideoDecoderCallback) {
        self.callback = callback
    }

    public func startDecode(withNumberOfCores _: Int32) -> NSInteger {
        0
    }

    public func release() -> NSInteger {
        destroySession()
        configuration = nil
        videoFormat = nil
        callback = nil
        return 0
    }

    public func implementationName() -> String {
        "PrismVideoToolboxAV1"
    }

    public func decode(
        _ encodedImage: LKRTCEncodedImage,
        missingFrames _: Bool,
        codecSpecificInfo _: (any LKRTCCodecSpecificInfo)?,
        renderTimeMs _: Int64
    ) -> NSInteger {
        let data = encodedImage.buffer
        guard !data.isEmpty else { return -1 }
        do {
            if let next = try AV1StreamConfiguration.parse(from: data), next != configuration {
                guard let format = Self.makeFormatDescription(configuration: next) else { return -1 }
                destroySession()
                configuration = next
                videoFormat = format
            }
        } catch {
            av1Log.error("Invalid AV1 configuration: \(error.localizedDescription)")
            return -1
        }
        guard let videoFormat else { return -1 }
        if session == nil, !createSession(format: videoFormat) {
            return -1
        }
        guard let session, let sample = Self.makeSampleBuffer(data: data, format: videoFormat) else {
            return -1
        }

        let timestamp = Int32(bitPattern: encodedImage.timeStamp)
        let rotation = encodedImage.rotation
        let decodeFailed = Mutex(false)
        let handler: VTDecompressionOutputHandler = { [weak self] status, _, imageBuffer, _, _ in
            guard status == noErr, let imageBuffer else {
                decodeFailed.withLock { $0 = true }
                return
            }
            let frame = LKRTCVideoFrame(
                buffer: LKRTCCVPixelBuffer(pixelBuffer: imageBuffer),
                rotation: rotation,
                timeStampNs: 0
            )
            frame.timeStamp = timestamp
            self?.callback?(frame)
        }

        var status = VTDecompressionSessionDecodeFrame(
            session,
            sampleBuffer: sample,
            flags: [],
            infoFlagsOut: nil,
            outputHandler: handler
        )
        if status == kVTInvalidSessionErr {
            destroySession()
            guard createSession(format: videoFormat), let retrySession = self.session else { return -1 }
            status = VTDecompressionSessionDecodeFrame(
                retrySession,
                sampleBuffer: sample,
                flags: [],
                infoFlagsOut: nil,
                outputHandler: handler
            )
        }
        if status != noErr || decodeFailed.withLock({ $0 }) {
            return -1
        }
        return 0
    }

    private func createSession(format: CMVideoFormatDescription) -> Bool {
        let specification = [kVTVideoDecoderSpecification_RequireHardwareAcceleratedVideoDecoder: true]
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
                decoderSpecification: specification as CFDictionary,
                imageBufferAttributes: attributes as CFDictionary,
                outputCallback: nil,
                decompressionSessionOut: &newSession
            )
            if status == noErr, let newSession {
                VTSessionSetProperty(newSession, key: kVTDecompressionPropertyKey_RealTime, value: kCFBooleanTrue)
                session = newSession
                av1Log.info("AV1 VTDecompressionSession created with pixelFormat=\(PrismVideoPixelFormat.fourCCString(pixelFormat)) bitDepth=\(bitstream.bitDepth)")
                return true
            }
        }
        av1Log.error("AV1 VTDecompressionSessionCreate failed for all uncompressed Metal pixel formats")
        return false
    }

    private func destroySession() {
        if let session {
            VTDecompressionSessionWaitForAsynchronousFrames(session)
            VTDecompressionSessionInvalidate(session)
        }
        session = nil
    }

    public static func makeFormatDescription(configuration: AV1StreamConfiguration) -> CMVideoFormatDescription? {
        let extensions: [CFString: Any] = [
            kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms: [
                "av1C": configuration.codecConfigurationRecord,
            ],
        ]
        var format: CMVideoFormatDescription?
        let status = CMVideoFormatDescriptionCreate(
            allocator: kCFAllocatorDefault,
            codecType: kCMVideoCodecType_AV1,
            width: configuration.width,
            height: configuration.height,
            extensions: extensions as CFDictionary,
            formatDescriptionOut: &format
        )
        return status == noErr ? format : nil
    }

    public static func makeSampleBuffer(data: Data, format: CMVideoFormatDescription) -> CMSampleBuffer? {
        guard !data.isEmpty else { return nil }
        var block: CMBlockBuffer?
        let status = CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault,
            memoryBlock: nil,
            blockLength: data.count,
            blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil,
            offsetToData: 0,
            dataLength: data.count,
            flags: kCMBlockBufferAssureMemoryNowFlag,
            blockBufferOut: &block
        )
        guard status == noErr, let block else { return nil }
        let copyStatus = data.withUnsafeBytes { bytes -> OSStatus in
            guard let address = bytes.baseAddress else { return kCMBlockBufferBadPointerParameterErr }
            return CMBlockBufferReplaceDataBytes(
                with: address,
                blockBuffer: block,
                offsetIntoDestination: 0,
                dataLength: data.count
            )
        }
        guard copyStatus == noErr else { return nil }
        var sample: CMSampleBuffer?
        var sampleSize = data.count
        let sampleStatus = CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault,
            dataBuffer: block,
            formatDescription: format,
            sampleCount: 1,
            sampleTimingEntryCount: 0,
            sampleTimingArray: nil,
            sampleSizeEntryCount: 1,
            sampleSizeArray: &sampleSize,
            sampleBufferOut: &sample
        )
        return sampleStatus == noErr ? sample : nil
    }
}
