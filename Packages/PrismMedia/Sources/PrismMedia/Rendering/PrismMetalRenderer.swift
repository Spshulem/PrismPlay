import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation
@preconcurrency import LiveKitWebRTC
@preconcurrency import Metal
import os.log
import PrismCore
import QuartzCore
import Synchronization

#if canImport(MetalFX)
import MetalFX
#endif

private nonisolated let metalLog = Logger(subsystem: "org.prismplay", category: "MetalRenderer")

private final class UncheckedBox<T>: @unchecked Sendable {
    let value: T
    init(_ value: T) { self.value = value }
}

private struct YUVUniforms {
    var matrix: simd_float3x3
    var offset: SIMD3<Float>
    var transferMode: Int32
    var edrHeadroom: Float
}

private struct SelfTestUniforms {
    var time: Float
    var edrHeadroom: Float
    var aspect: Float
    var pad: Float = 0
}

public nonisolated final class PrismMetalRenderer: NSObject, VideoFrameSink, @unchecked Sendable {
    public let device: MTLDevice
    private let commandQueue: MTLCommandQueue
    private var textureCache: CVMetalTextureCache?

    private let yuvPipeline: MTLRenderPipelineState
    private let rgbPipeline: MTLRenderPipelineState
    private let selfTestPipeline: MTLRenderPipelineState

    private let mailbox = Mutex<DecodedPixelFrame?>(nil)
    private let layerLock = Mutex<UncheckedBox<CAMetalLayer>?>(nil)
    private let configLock = Mutex<StreamQualityConfig>(StreamQualityConfig())
    private let selfTestActive = Mutex(false)
    private let startTime = ContinuousClock.now

    private let metricsHandlerLock = Mutex<(@Sendable (StreamMetrics) -> Void)?>(nil)
    private let metricsLock = Mutex<StreamMetrics>(StreamMetrics())
    private var frameTimestamps: [CFTimeInterval] = []
    private var lastMetricsEmit: CFTimeInterval = 0

    #if canImport(MetalFX)
    private var spatialScaler: MTLFXSpatialScaler?
    private var scalerInputSize: (Int, Int) = (0, 0)
    private var scalerOutputSize: (Int, Int) = (0, 0)
    private var intermediateTexture: MTLTexture?
    private var upscaledTexture: MTLTexture?
    #endif

    public init?(device: MTLDevice? = MTLCreateSystemDefaultDevice()) {
        guard let device, let queue = device.makeCommandQueue() else {
            return nil
        }
        self.device = device
        self.commandQueue = queue

        var cache: CVMetalTextureCache?
        CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, device, nil, &cache)
        self.textureCache = cache

        let library: MTLLibrary
        if let defaultLib = try? device.makeDefaultLibrary(bundle: Bundle.module) {
            library = defaultLib
        } else if let shaderURL = Bundle.module.url(forResource: "PrismShaders", withExtension: "metal"),
                  let source = try? String(contentsOf: shaderURL, encoding: .utf8),
                  let runtimeLib = try? device.makeLibrary(source: source, options: nil)
        {
            library = runtimeLib
        } else {
            metalLog.error("Failed to load or compile PrismShaders.metal from Bundle.module")
            return nil
        }

        guard let vertexFn = library.makeFunction(name: "prismVertex"),
              let yuvFn = library.makeFunction(name: "prismYUVFragment"),
              let rgbFn = library.makeFunction(name: "prismRGBFragment"),
              let selfTestFn = library.makeFunction(name: "prismSelfTestFragment")
        else {
            metalLog.error("Failed to load PrismShaders.metal from Bundle.module")
            return nil
        }

        let desc = MTLRenderPipelineDescriptor()
        desc.colorAttachments[0].pixelFormat = .rgba16Float
        desc.vertexFunction = vertexFn

        desc.fragmentFunction = yuvFn
        guard let yuvPSO = try? device.makeRenderPipelineState(descriptor: desc) else { return nil }
        self.yuvPipeline = yuvPSO

        desc.fragmentFunction = rgbFn
        guard let rgbPSO = try? device.makeRenderPipelineState(descriptor: desc) else { return nil }
        self.rgbPipeline = rgbPSO

        desc.fragmentFunction = selfTestFn
        guard let selfTestPSO = try? device.makeRenderPipelineState(descriptor: desc) else { return nil }
        self.selfTestPipeline = selfTestPSO

        super.init()
    }

    public func attach(metalLayer: CAMetalLayer) {
        metalLayer.device = device
        metalLayer.pixelFormat = .rgba16Float
        metalLayer.framebufferOnly = false
        metalLayer.presentsWithTransaction = false
        #if !os(visionOS)
        metalLayer.wantsExtendedDynamicRangeContent = true
        #endif
        if let edrSpace = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3) {
            metalLayer.colorspace = edrSpace
        }
        layerLock.withLock { $0 = UncheckedBox(metalLayer) }
    }

    public func configure(quality: StreamQualityConfig) {
        configLock.withLock { $0 = quality }
        metricsLock.withLock { $0.targetFPS = quality.frameRate.rawValue }
    }

    public func setMetricsHandler(_ handler: (@Sendable (StreamMetrics) -> Void)?) {
        metricsHandlerLock.withLock { $0 = handler }
    }

    public func setSelfTestEnabled(_ enabled: Bool) {
        selfTestActive.withLock { $0 = enabled }
        if !enabled {
            resetVideoSurface()
        } else {
            let quality = configLock.withLock { $0 }
            let dims = quality.resolution.dimensions
            metricsLock.withLock {
                $0.width = dims.width
                $0.height = dims.height
                $0.targetFPS = quality.frameRate.rawValue
                $0.codecName = "Metal EDR Self-Test"
                $0.is10Bit = quality.colorMode.bitDepth == 10
                $0.isHDR = quality.colorMode.prefersHDR
                $0.bitrateMbps = Double(quality.maxBitrateMbps)
                $0.rttMs = 0.1
                $0.decodeTimeMs = 0.2
            }
        }
    }

    public func submitDecodedFrame(_ frame: DecodedPixelFrame) {
        let old = mailbox.withLock { current -> DecodedPixelFrame? in
            let prev = current
            current = frame
            return prev
        }
        _ = old
    }

    public func updateStreamMetrics(_ update: @Sendable (inout StreamMetrics) -> Void) {
        let snapshot = metricsLock.withLock { metrics -> StreamMetrics in
            update(&metrics)
            return metrics
        }
        if let handler = metricsHandlerLock.withLock({ $0 }) {
            handler(snapshot)
        }
    }

    public func resetVideoSurface() {
        mailbox.withLock { $0 = nil }
        metricsLock.withLock { $0 = StreamMetrics() }
        frameTimestamps.removeAll()
    }

    public func renderNextFrame(edrHeadroom: Double) {
        guard let metalLayer = layerLock.withLock({ $0?.value }) else { return }
        let drawableSize = metalLayer.drawableSize
        guard drawableSize.width >= 2, drawableSize.height >= 2 else { return }

        let isSelfTest = selfTestActive.withLock { $0 }
        let frame = isSelfTest ? nil : mailbox.withLock { current -> DecodedPixelFrame? in
            let out = current
            current = nil
            return out
        }

        if !isSelfTest && frame == nil {
            return
        }

        guard let drawable = metalLayer.nextDrawable(),
              let commandBuffer = commandQueue.makeCommandBuffer()
        else { return }

        if isSelfTest {
            encodeSelfTestPass(
                drawable: drawable,
                commandBuffer: commandBuffer,
                edrHeadroom: edrHeadroom,
                drawableSize: drawableSize
            )
            recordRenderedFrame(width: Int(drawableSize.width), height: Int(drawableSize.height), is10Bit: true, isHDR: true, metalFX: false)
        } else if let frame {
            let usedMetalFX = encodePixelFramePass(
                frame: frame,
                drawable: drawable,
                commandBuffer: commandBuffer,
                edrHeadroom: edrHeadroom,
                drawableSize: drawableSize
            )
            recordRenderedFrame(
                width: frame.width,
                height: frame.height,
                is10Bit: frame.is10Bit,
                isHDR: frame.isHDR,
                metalFX: usedMetalFX
            )
        }

        commandBuffer.present(drawable)
        commandBuffer.commit()
    }

    private func encodeSelfTestPass(
        drawable: CAMetalDrawable,
        commandBuffer: MTLCommandBuffer,
        edrHeadroom: Double,
        drawableSize: CGSize
    ) {
        let rp = MTLRenderPassDescriptor()
        rp.colorAttachments[0].texture = drawable.texture
        rp.colorAttachments[0].loadAction = .clear
        rp.colorAttachments[0].storeAction = .store
        rp.colorAttachments[0].clearColor = MTLClearColor(red: 0.01, green: 0.01, blue: 0.02, alpha: 1.0)

        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: rp) else { return }
        encoder.setRenderPipelineState(selfTestPipeline)
        let d = startTime.duration(to: ContinuousClock.now)
        let elapsed = Float(d.components.seconds) + Float(d.components.attoseconds) * 1e-18
        var uniforms = SelfTestUniforms(
            time: elapsed,
            edrHeadroom: Float(max(edrHeadroom, 1.0)),
            aspect: Float(drawableSize.width / max(drawableSize.height, 1.0))
        )
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<SelfTestUniforms>.stride, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
    }

    private func encodePixelFramePass(
        frame: DecodedPixelFrame,
        drawable: CAMetalDrawable,
        commandBuffer: MTLCommandBuffer,
        edrHeadroom: Double,
        drawableSize: CGSize
    ) -> Bool {
        guard let textureCache else { return false }
        let pixelBuffer = frame.pixelBuffer
        let planeCount = CVPixelBufferGetPlaneCount(pixelBuffer)

        if planeCount >= 2 {
            let lumaW = CVPixelBufferGetWidthOfPlane(pixelBuffer, 0)
            let lumaH = CVPixelBufferGetHeightOfPlane(pixelBuffer, 0)
            let chromaW = CVPixelBufferGetWidthOfPlane(pixelBuffer, 1)
            let chromaH = CVPixelBufferGetHeightOfPlane(pixelBuffer, 1)
            let lumaFormat: MTLPixelFormat = frame.is10Bit ? .r16Unorm : .r8Unorm
            let chromaFormat: MTLPixelFormat = frame.is10Bit ? .rg16Unorm : .rg8Unorm

            var cvLuma: CVMetalTexture?
            var cvChroma: CVMetalTexture?
            guard CVMetalTextureCacheCreateTextureFromImage(
                kCFAllocatorDefault, textureCache, pixelBuffer, nil, lumaFormat, lumaW, lumaH, 0, &cvLuma
            ) == kCVReturnSuccess,
            CVMetalTextureCacheCreateTextureFromImage(
                kCFAllocatorDefault, textureCache, pixelBuffer, nil, chromaFormat, chromaW, chromaH, 1, &cvChroma
            ) == kCVReturnSuccess,
            let cvLuma, let cvChroma,
            let lumaTex = CVMetalTextureGetTexture(cvLuma),
            let chromaTex = CVMetalTextureGetTexture(cvChroma)
            else { return false }

            let quality = configLock.withLock { $0 }
            let targetW = Int(drawableSize.width)
            let targetH = Int(drawableSize.height)

            #if canImport(MetalFX)
            if quality.enableMetalFXUpscaling,
               targetW > frame.width,
               targetH > frame.height,
               let (scaler, intermediate, upscaled) = ensureMetalFXScaler(
                   inputWidth: frame.width,
                   inputHeight: frame.height,
                   outputWidth: targetW,
                   outputHeight: targetH
               )
            {
                let rp = MTLRenderPassDescriptor()
                rp.colorAttachments[0].texture = intermediate
                rp.colorAttachments[0].loadAction = .dontCare
                rp.colorAttachments[0].storeAction = .store
                if let enc = commandBuffer.makeRenderCommandEncoder(descriptor: rp) {
                    encodeYUVDraw(encoder: enc, luma: lumaTex, chroma: chromaTex, frame: frame, edrHeadroom: edrHeadroom)
                    enc.endEncoding()
                }
                scaler.colorTexture = intermediate
                scaler.outputTexture = upscaled
                scaler.encode(commandBuffer: commandBuffer)

                let blitRP = MTLRenderPassDescriptor()
                blitRP.colorAttachments[0].texture = drawable.texture
                blitRP.colorAttachments[0].loadAction = .dontCare
                blitRP.colorAttachments[0].storeAction = .store
                if let enc = commandBuffer.makeRenderCommandEncoder(descriptor: blitRP) {
                    enc.setRenderPipelineState(rgbPipeline)
                    enc.setFragmentTexture(upscaled, index: 0)
                    enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
                    enc.endEncoding()
                }
                return true
            }
            #endif

            let rp = MTLRenderPassDescriptor()
            rp.colorAttachments[0].texture = drawable.texture
            rp.colorAttachments[0].loadAction = .clear
            rp.colorAttachments[0].storeAction = .store
            guard let enc = commandBuffer.makeRenderCommandEncoder(descriptor: rp) else { return false }
            encodeYUVDraw(encoder: enc, luma: lumaTex, chroma: chromaTex, frame: frame, edrHeadroom: edrHeadroom)
            enc.endEncoding()
            return false
        } else {
            let w = CVPixelBufferGetWidth(pixelBuffer)
            let h = CVPixelBufferGetHeight(pixelBuffer)
            var cvTex: CVMetalTexture?
            guard CVMetalTextureCacheCreateTextureFromImage(
                kCFAllocatorDefault, textureCache, pixelBuffer, nil, .bgra8Unorm, w, h, 0, &cvTex
            ) == kCVReturnSuccess,
            let cvTex, let tex = CVMetalTextureGetTexture(cvTex)
            else { return false }

            let rp = MTLRenderPassDescriptor()
            rp.colorAttachments[0].texture = drawable.texture
            rp.colorAttachments[0].loadAction = .clear
            rp.colorAttachments[0].storeAction = .store
            guard let enc = commandBuffer.makeRenderCommandEncoder(descriptor: rp) else { return false }
            enc.setRenderPipelineState(rgbPipeline)
            enc.setFragmentTexture(tex, index: 0)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            enc.endEncoding()
            return false
        }
    }

    private func encodeYUVDraw(
        encoder: MTLRenderCommandEncoder,
        luma: MTLTexture,
        chroma: MTLTexture,
        frame: DecodedPixelFrame,
        edrHeadroom: Double
    ) {
        encoder.setRenderPipelineState(yuvPipeline)
        encoder.setFragmentTexture(luma, index: 0)
        encoder.setFragmentTexture(chroma, index: 1)

        var uniforms = makeYUVUniforms(frame: frame, edrHeadroom: edrHeadroom)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<YUVUniforms>.stride, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
    }

    private func makeYUVUniforms(frame: DecodedPixelFrame, edrHeadroom: Double) -> YUVUniforms {
        let transferMode: Int32 = switch frame.colorSpace {
        case .hdr10PQ: 1
        case .hdrHLG: 2
        case .sdr709, .linearP3: 0
        }
        // BT.2020 video-range or BT.709 video-range matrix (column-major for simd_float3x3)
        let matrix: simd_float3x3 = if frame.colorSpace == .hdr10PQ || frame.colorSpace == .hdrHLG {
            simd_float3x3(
                SIMD3<Float>(1.164384, 1.164384, 1.164384),
                SIMD3<Float>(0.0, -0.187326, 2.141772),
                SIMD3<Float>(1.678674, -0.650424, 0.0)
            )
        } else {
            simd_float3x3(
                SIMD3<Float>(1.164384, 1.164384, 1.164384),
                SIMD3<Float>(0.0, -0.213249, 2.112402),
                SIMD3<Float>(1.792741, -0.532909, 0.0)
            )
        }
        let offset = SIMD3<Float>(16.0 / 255.0, 0.5, 0.5)
        return YUVUniforms(
            matrix: matrix,
            offset: offset,
            transferMode: transferMode,
            edrHeadroom: Float(max(edrHeadroom, 1.0))
        )
    }

    #if canImport(MetalFX)
    private func ensureMetalFXScaler(
        inputWidth: Int,
        inputHeight: Int,
        outputWidth: Int,
        outputHeight: Int
    ) -> (MTLFXSpatialScaler, MTLTexture, MTLTexture)? {
        guard MTLFXSpatialScalerDescriptor.supportsDevice(device) else { return nil }
        if let spatialScaler,
           let intermediateTexture,
           let upscaledTexture,
           scalerInputSize == (inputWidth, inputHeight),
           scalerOutputSize == (outputWidth, outputHeight)
        {
            return (spatialScaler, intermediateTexture, upscaledTexture)
        }

        let inDesc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float,
            width: inputWidth,
            height: inputHeight,
            mipmapped: false
        )
        inDesc.usage = [.renderTarget, .shaderRead]
        inDesc.storageMode = .private

        let outDesc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float,
            width: outputWidth,
            height: outputHeight,
            mipmapped: false
        )
        outDesc.usage = [.renderTarget, .shaderRead, .shaderWrite]
        outDesc.storageMode = .private

        guard let inTex = device.makeTexture(descriptor: inDesc),
              let outTex = device.makeTexture(descriptor: outDesc)
        else { return nil }

        let scalerDesc = MTLFXSpatialScalerDescriptor()
        scalerDesc.inputWidth = inputWidth
        scalerDesc.inputHeight = inputHeight
        scalerDesc.outputWidth = outputWidth
        scalerDesc.outputHeight = outputHeight
        scalerDesc.colorTextureFormat = .rgba16Float
        scalerDesc.outputTextureFormat = .rgba16Float
        scalerDesc.colorProcessingMode = .hdr

        guard let scaler = scalerDesc.makeSpatialScaler(device: device) else {
            return nil
        }

        spatialScaler = scaler
        intermediateTexture = inTex
        upscaledTexture = outTex
        scalerInputSize = (inputWidth, inputHeight)
        scalerOutputSize = (outputWidth, outputHeight)
        return (scaler, inTex, outTex)
    }
    #endif

    private func recordRenderedFrame(width: Int, height: Int, is10Bit: Bool, isHDR: Bool, metalFX: Bool) {
        let now = CACurrentMediaTime()
        frameTimestamps.append(now)
        while let first = frameTimestamps.first, now - first > 1.0 {
            frameTimestamps.removeFirst()
        }
        guard now - lastMetricsEmit >= 0.25 else { return }
        lastMetricsEmit = now
        let measuredFPS = Double(frameTimestamps.count)
        updateStreamMetrics { m in
            m.fps = measuredFPS
            m.width = width
            m.height = height
            m.is10Bit = is10Bit
            m.isHDR = isHDR
            m.isMetalFXActive = metalFX
        }
    }
}

/// Bridges LiveKitWebRTC video track output directly into `VideoFrameSink`.
public final nonisolated class PrismRTCVideoRendererAdapter: NSObject, LKRTCVideoRenderer, @unchecked Sendable {
    private let sink: any VideoFrameSink

    public init(sink: any VideoFrameSink) {
        self.sink = sink
        super.init()
    }

    public func setSize(_ size: CGSize) {
        let w = Int(size.width)
        let h = Int(size.height)
        sink.updateStreamMetrics { m in
            m.width = w
            m.height = h
        }
    }

    public func renderFrame(_ frame: LKRTCVideoFrame?) {
        guard let frame,
              let cvBuffer = (frame.buffer as? LKRTCCVPixelBuffer)?.pixelBuffer
        else { return }

        let fmt = CVPixelBufferGetPixelFormatType(cvBuffer)
        let is10Bit = fmt == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
            || fmt == kCVPixelFormatType_420YpCbCr10BiPlanarFullRange

        let transfer = CVBufferCopyAttachment(cvBuffer, kCVImageBufferTransferFunctionKey, nil) as? String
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

        let decoded = DecodedPixelFrame(
            pixelBuffer: cvBuffer,
            timestampNs: frame.timeStampNs,
            width: CVPixelBufferGetWidth(cvBuffer),
            height: CVPixelBufferGetHeight(cvBuffer),
            is10Bit: is10Bit,
            isHDR: isHDR,
            colorSpace: colorSpace
        )
        sink.submitDecodedFrame(decoded)
    }
}
