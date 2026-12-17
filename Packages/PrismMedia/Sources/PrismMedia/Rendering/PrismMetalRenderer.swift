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
import VideoToolbox

#if canImport(MetalFX) && !os(tvOS)
import MetalFX
#endif

private nonisolated let metalLog = Logger(subsystem: "org.prismplay", category: "MetalRenderer")

/// Converts compressed, packed, or 3-plane VideoToolbox/software YUV buffers
/// into uncompressed biplanar IOSurface buffers that Metal can sample directly.
public nonisolated final class PrismPixelBufferNormalizer: @unchecked Sendable {
    private struct PoolKey: Hashable {
        let width: Int
        let height: Int
        let format: OSType
    }

    private struct State: @unchecked Sendable {
        var transferSession: VTPixelTransferSession?
        var pools: [PoolKey: CVPixelBufferPool] = [:]
    }

    private let state = Mutex(State())

    public init() {}

    deinit {
        let session = state.withLock { s -> VTPixelTransferSession? in
            let current = s.transferSession
            s.transferSession = nil
            s.pools.removeAll()
            return current
        }
        if let session {
            VTPixelTransferSessionInvalidate(session)
        }
    }

    public func ensureDirectMetalBuffer(from source: CVPixelBuffer) -> CVPixelBuffer? {
        let fmt = CVPixelBufferGetPixelFormatType(source)
        if PrismVideoPixelFormat.isDirectMetalSupported(fmt) {
            return source
        }
        let targetFormat: OSType = PrismVideoPixelFormat.isLikely10Bit(fmt, pixelBuffer: source)
            ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
            : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        let width = CVPixelBufferGetWidth(source)
        let height = CVPixelBufferGetHeight(source)
        return transfer(source: source, width: width, height: height, format: targetFormat)
    }

    public func convertPlanarI420ToNV12(
        width: Int,
        height: Int,
        dataY: UnsafePointer<UInt8>,
        strideY: Int,
        dataU: UnsafePointer<UInt8>,
        strideU: Int,
        dataV: UnsafePointer<UInt8>,
        strideV: Int
    ) -> CVPixelBuffer? {
        guard width > 0, height > 0 else { return nil }
        guard let dest = allocateBuffer(width: width, height: height, format: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange) else {
            return nil
        }
        CVPixelBufferLockBaseAddress(dest, [])
        defer { CVPixelBufferUnlockBaseAddress(dest, []) }

        if let dstYBase = CVPixelBufferGetBaseAddressOfPlane(dest, 0)?.assumingMemoryBound(to: UInt8.self) {
            let dstYStride = CVPixelBufferGetBytesPerRowOfPlane(dest, 0)
            let copyWidth = min(width, dstYStride, strideY)
            for row in 0 ..< height {
                dstYBase.advanced(by: row * dstYStride)
                    .update(from: dataY.advanced(by: row * strideY), count: copyWidth)
            }
        }

        if let dstUVBase = CVPixelBufferGetBaseAddressOfPlane(dest, 1)?.assumingMemoryBound(to: UInt8.self) {
            let dstUVStride = CVPixelBufferGetBytesPerRowOfPlane(dest, 1)
            let chromaW = (width + 1) / 2
            let chromaH = (height + 1) / 2
            for row in 0 ..< chromaH {
                let uRow = dataU.advanced(by: row * strideU)
                let vRow = dataV.advanced(by: row * strideV)
                let dstRow = dstUVBase.advanced(by: row * dstUVStride)
                for col in 0 ..< chromaW where (col * 2 + 1) < dstUVStride {
                    dstRow[col * 2] = uRow[col]
                    dstRow[col * 2 + 1] = vRow[col]
                }
            }
        }
        return dest
    }

    private func transfer(source: CVPixelBuffer, width: Int, height: Int, format: OSType) -> CVPixelBuffer? {
        guard width > 0, height > 0,
              let session = ensureSession(),
              let destination = allocateBuffer(width: width, height: height, format: format)
        else { return nil }

        let status = VTPixelTransferSessionTransferImage(session, from: source, to: destination)
        guard status == noErr else {
            metalLog.error("VTPixelTransferSessionTransferImage failed (\(PrismVideoPixelFormat.fourCCString(CVPixelBufferGetPixelFormatType(source))) -> \(PrismVideoPixelFormat.fourCCString(format))): \(status)")
            return nil
        }
        CVBufferPropagateAttachments(source, destination)
        return destination
    }

    private func ensureSession() -> VTPixelTransferSession? {
        state.withLock { s in
            if let existing = s.transferSession { return existing }
            var created: VTPixelTransferSession?
            guard VTPixelTransferSessionCreate(allocator: kCFAllocatorDefault, pixelTransferSessionOut: &created) == noErr,
                  let created
            else { return nil }
            VTSessionSetProperty(created, key: kVTPixelTransferPropertyKey_RealTime, value: kCFBooleanTrue)
            s.transferSession = created
            return created
        }
    }

    private func allocateBuffer(width: Int, height: Int, format: OSType) -> CVPixelBuffer? {
        let pool: CVPixelBufferPool? = state.withLock { s in
            let key = PoolKey(width: width, height: height, format: format)
            if let existing = s.pools[key] { return existing }
            let attrs: [CFString: Any] = [
                kCVPixelBufferPixelFormatTypeKey: NSNumber(value: format),
                kCVPixelBufferWidthKey: width,
                kCVPixelBufferHeightKey: height,
                kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
                kCVPixelBufferMetalCompatibilityKey: true,
            ]
            let poolAttrs: [CFString: Any] = [kCVPixelBufferPoolMinimumBufferCountKey: 3]
            var created: CVPixelBufferPool?
            guard CVPixelBufferPoolCreate(kCFAllocatorDefault, poolAttrs as CFDictionary, attrs as CFDictionary, &created) == kCVReturnSuccess,
                  let created
            else { return nil }
            if s.pools.count >= 4 { s.pools.removeAll(keepingCapacity: true) }
            s.pools[key] = created
            return created
        }
        guard let pool else { return nil }
        var outBuffer: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &outBuffer) == kCVReturnSuccess else {
            return nil
        }
        return outBuffer
    }
}

private final class UncheckedBox<T>: @unchecked Sendable {
    let value: T
    init(_ value: T) { self.value = value }
}

private struct YUVUniforms {
    var matrix: simd_float3x3
    var offset: SIMD3<Float>
    var uvScale: SIMD2<Float>
    var uvOffset: SIMD2<Float>
    var texelSize: SIMD2<Float>
    var transferMode: Int32
    var edrHeadroom: Float
    var sharpness: Float
    var vibrance: Float
    var brightness: Float
    var contrast: Float
    var edgeFeather: Float = 0
    var cornerRadius: Float = 0
    var aspect: Float = 1
    var pad: Float = 0
}

private struct RGBUniforms {
    var uvScale: SIMD2<Float>
    var uvOffset: SIMD2<Float>
    var texelSize: SIMD2<Float>
    var sharpness: Float
    var vibrance: Float
    var brightness: Float
    var contrast: Float
    var edgeFeather: Float = 0
    var cornerRadius: Float = 0
    var aspect: Float = 1
    var pad: Float = 0
}

private struct SelfTestUniforms {
    var time: Float
    var edrHeadroom: Float
    var aspect: Float
    var edgeFeather: Float = 0
    var cornerRadius: Float = 0
    var pad0: Float = 0
    var pad1: Float = 0
    var pad2: Float = 0
}

public nonisolated final class PrismMetalRenderer: NSObject, VideoFrameSink, @unchecked Sendable {
    public let device: MTLDevice
    private let commandQueue: MTLCommandQueue
    private var textureCache: CVMetalTextureCache?

    private let yuvPipeline: MTLRenderPipelineState
    private let rgbPipeline: MTLRenderPipelineState
    private let selfTestPipeline: MTLRenderPipelineState

    private let textureCacheLock = Mutex<Bool>(false)
    private let pixelNormalizer = PrismPixelBufferNormalizer()
    private let mailbox = Mutex<DecodedPixelFrame?>(nil)
    private let layerLock = Mutex<UncheckedBox<CAMetalLayer>?>(nil)
    private let configLock = Mutex<StreamQualityConfig>(StreamQualityConfig())
    private let selfTestActive = Mutex(false)
    private let startTime = ContinuousClock.now

    private let metricsHandlerLock = Mutex<(@Sendable (StreamMetrics) -> Void)?>(nil)
    private let metricsLock = Mutex<StreamMetrics>(StreamMetrics())
    private var fpsRing = ContiguousArray<CFTimeInterval>(repeating: 0, count: 256)
    private var fpsRingHead: Int = 0
    private var fpsRingCount: Int = 0
    private var lastMetricsEmit: CFTimeInterval = 0
    private let renderPassDescriptor = MTLRenderPassDescriptor()
    private let intermediatePassDescriptor = MTLRenderPassDescriptor()

    #if canImport(MetalFX) && !os(tvOS)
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
        metalLayer.framebufferOnly = true
        metalLayer.presentsWithTransaction = false
        #if !os(visionOS) && !os(tvOS)
        metalLayer.wantsExtendedDynamicRangeContent = true
        #endif
        #if os(visionOS)
        metalLayer.isOpaque = false
        metalLayer.backgroundColor = nil
        #endif
        if let edrSpace = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3) {
            metalLayer.colorspace = edrSpace
        }
        layerLock.withLock { $0 = UncheckedBox(metalLayer) }
    }

    public func detach(metalLayer: CAMetalLayer) {
        layerLock.withLock { current in
            if current?.value === metalLayer {
                current = nil
            }
        }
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
            let dims = quality.effectiveDimensions
            metricsLock.withLock {
                $0.width = dims.width
                $0.height = dims.height
                $0.targetFPS = quality.frameRate.rawValue
                $0.codecName = "Metal EDR Self-Test"
                $0.is10Bit = quality.effectiveBitDepth == 10
                $0.isHDR = quality.effectivePrefersHDR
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
        fpsRingHead = 0
        fpsRingCount = 0
        lastMetricsEmit = 0
        if let textureCache {
            CVMetalTextureCacheFlush(textureCache, 0)
        }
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
            let outcome = encodePixelFramePass(
                frame: frame,
                drawable: drawable,
                commandBuffer: commandBuffer,
                edrHeadroom: edrHeadroom,
                drawableSize: drawableSize
            )
            recordRenderedFrame(
                width: outcome.width,
                height: outcome.height,
                is10Bit: outcome.is10Bit,
                isHDR: frame.isHDR,
                metalFX: outcome.usedMetalFX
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
        let quality = configLock.withLock { $0 }
        let edge = Self.spatialEdgeParameters(
            quality: quality,
            viewportWidth: Double(drawableSize.width),
            viewportHeight: Double(drawableSize.height)
        )
        let rp = renderPassDescriptor
        rp.colorAttachments[0].texture = drawable.texture
        rp.colorAttachments[0].loadAction = .clear
        rp.colorAttachments[0].storeAction = .store
        rp.colorAttachments[0].clearColor = edge.transparentClear
            ? MTLClearColor(red: 0.0, green: 0.0, blue: 0.0, alpha: 0.0)
            : MTLClearColor(red: 0.01, green: 0.01, blue: 0.02, alpha: 1.0)

        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: rp) else { return }
        encoder.setRenderPipelineState(selfTestPipeline)
        let d = startTime.duration(to: ContinuousClock.now)
        let elapsed = Float(d.components.seconds) + Float(d.components.attoseconds) * 1e-18
        var uniforms = SelfTestUniforms(
            time: elapsed,
            edrHeadroom: Float(max(edrHeadroom, 1.0)),
            aspect: Float(drawableSize.width / max(drawableSize.height, 1.0)),
            edgeFeather: edge.feather,
            cornerRadius: edge.cornerRadius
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
    ) -> (usedMetalFX: Bool, is10Bit: Bool, width: Int, height: Int) {
        guard let textureCache else { return (false, frame.is10Bit, frame.width, frame.height) }
        let pixelBuffer = pixelNormalizer.ensureDirectMetalBuffer(from: frame.pixelBuffer) ?? frame.pixelBuffer
        let renderedFormat = CVPixelBufferGetPixelFormatType(pixelBuffer)
        let planeCount = CVPixelBufferGetPlaneCount(pixelBuffer)
        let actualIs10Bit = PrismVideoPixelFormat.isDirectMetalBiPlanar10Bit(renderedFormat)
        let srcW = CVPixelBufferGetWidth(pixelBuffer)
        let srcH = CVPixelBufferGetHeight(pixelBuffer)
        let quality = configLock.withLock { $0 }
        let layout = Self.computeViewportAndUV(
            sourceWidth: srcW,
            sourceHeight: srcH,
            drawableSize: drawableSize,
            scalingMode: quality.scalingMode
        )
        let viewport = layout.viewport

        if planeCount >= 2 {
            let lumaW = CVPixelBufferGetWidthOfPlane(pixelBuffer, 0)
            let lumaH = CVPixelBufferGetHeightOfPlane(pixelBuffer, 0)
            let chromaW = CVPixelBufferGetWidthOfPlane(pixelBuffer, 1)
            let chromaH = CVPixelBufferGetHeightOfPlane(pixelBuffer, 1)
            let lumaFormat: MTLPixelFormat = actualIs10Bit ? .r16Unorm : .r8Unorm
            let chromaFormat: MTLPixelFormat = actualIs10Bit ? .rg16Unorm : .rg8Unorm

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
            else { return (false, actualIs10Bit, srcW, srcH) }

            let targetW = max(2, Int(viewport.width.rounded()))
            let targetH = max(2, Int(viewport.height.rounded()))
            let edge = Self.spatialEdgeParameters(
                quality: quality,
                viewportWidth: viewport.width,
                viewportHeight: viewport.height
            )
            let clearColor = edge.transparentClear
                ? MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
                : MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
            let drawableLoadAction: MTLLoadAction = (!edge.transparentClear && Self.fillsDrawable(viewport, drawableSize: drawableSize))
                ? .dontCare
                : .clear

            #if canImport(MetalFX) && !os(tvOS)
            if quality.enableMetalFXUpscaling,
               targetW > srcW,
               targetH > srcH,
               let (scaler, intermediate, upscaled) = ensureMetalFXScaler(
                   inputWidth: srcW,
                   inputHeight: srcH,
                   outputWidth: targetW,
                   outputHeight: targetH
               )
            {
                let rp = intermediatePassDescriptor
                rp.colorAttachments[0].texture = intermediate
                rp.colorAttachments[0].loadAction = .dontCare
                rp.colorAttachments[0].storeAction = .store
                if let enc = commandBuffer.makeRenderCommandEncoder(descriptor: rp) {
                    encodeYUVDraw(
                        encoder: enc,
                        luma: lumaTex,
                        chroma: chromaTex,
                        pixelBuffer: pixelBuffer,
                        frame: frame,
                        edrHeadroom: edrHeadroom,
                        uvScale: SIMD2<Float>(1, 1),
                        uvOffset: .zero,
                        texelSize: .zero,
                        tuning: PictureTuningConfig()
                    )
                    enc.endEncoding()
                }
                scaler.colorTexture = intermediate
                scaler.outputTexture = upscaled
                scaler.encode(commandBuffer: commandBuffer)

                let blitRP = renderPassDescriptor
                blitRP.colorAttachments[0].texture = drawable.texture
                blitRP.colorAttachments[0].loadAction = drawableLoadAction
                blitRP.colorAttachments[0].clearColor = clearColor
                blitRP.colorAttachments[0].storeAction = .store
                if let enc = commandBuffer.makeRenderCommandEncoder(descriptor: blitRP) {
                    enc.setViewport(viewport)
                    var rgbUniforms = makeRGBUniforms(
                        texWidth: targetW,
                        texHeight: targetH,
                        uvScale: layout.uvScale,
                        uvOffset: layout.uvOffset,
                        tuning: quality.pictureTuning,
                        edgeFeather: edge.feather,
                        cornerRadius: edge.cornerRadius,
                        aspect: edge.aspect
                    )
                    enc.setRenderPipelineState(rgbPipeline)
                    enc.setFragmentTexture(upscaled, index: 0)
                    enc.setFragmentBytes(&rgbUniforms, length: MemoryLayout<RGBUniforms>.stride, index: 0)
                    enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
                    enc.endEncoding()
                }
                return (true, actualIs10Bit, srcW, srcH)
            }
            #endif

            let rp = renderPassDescriptor
            rp.colorAttachments[0].texture = drawable.texture
            rp.colorAttachments[0].loadAction = drawableLoadAction
            rp.colorAttachments[0].clearColor = clearColor
            rp.colorAttachments[0].storeAction = .store
            guard let enc = commandBuffer.makeRenderCommandEncoder(descriptor: rp) else {
                return (false, actualIs10Bit, srcW, srcH)
            }
            enc.setViewport(viewport)
            encodeYUVDraw(
                encoder: enc,
                luma: lumaTex,
                chroma: chromaTex,
                pixelBuffer: pixelBuffer,
                frame: frame,
                edrHeadroom: edrHeadroom,
                uvScale: layout.uvScale,
                uvOffset: layout.uvOffset,
                texelSize: SIMD2<Float>(1.0 / Float(max(srcW, 1)), 1.0 / Float(max(srcH, 1))),
                tuning: quality.pictureTuning,
                edgeFeather: edge.feather,
                cornerRadius: edge.cornerRadius,
                aspect: edge.aspect
            )
            enc.endEncoding()
            return (false, actualIs10Bit, srcW, srcH)
        } else {
            let w = CVPixelBufferGetWidth(pixelBuffer)
            let h = CVPixelBufferGetHeight(pixelBuffer)
            var cvTex: CVMetalTexture?
            guard CVMetalTextureCacheCreateTextureFromImage(
                kCFAllocatorDefault, textureCache, pixelBuffer, nil, .bgra8Unorm, w, h, 0, &cvTex
            ) == kCVReturnSuccess,
            let cvTex, let tex = CVMetalTextureGetTexture(cvTex)
            else { return (false, false, w, h) }

            let edge = Self.spatialEdgeParameters(
                quality: quality,
                viewportWidth: viewport.width,
                viewportHeight: viewport.height
            )
            let rp = renderPassDescriptor
            rp.colorAttachments[0].texture = drawable.texture
            rp.colorAttachments[0].loadAction = (!edge.transparentClear && Self.fillsDrawable(viewport, drawableSize: drawableSize))
                ? .dontCare
                : .clear
            rp.colorAttachments[0].clearColor = edge.transparentClear
                ? MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
                : MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
            rp.colorAttachments[0].storeAction = .store
            guard let enc = commandBuffer.makeRenderCommandEncoder(descriptor: rp) else {
                return (false, false, w, h)
            }
            enc.setViewport(viewport)
            var rgbUniforms = makeRGBUniforms(
                texWidth: w,
                texHeight: h,
                uvScale: layout.uvScale,
                uvOffset: layout.uvOffset,
                tuning: quality.pictureTuning,
                edgeFeather: edge.feather,
                cornerRadius: edge.cornerRadius,
                aspect: edge.aspect
            )
            enc.setRenderPipelineState(rgbPipeline)
            enc.setFragmentTexture(tex, index: 0)
            enc.setFragmentBytes(&rgbUniforms, length: MemoryLayout<RGBUniforms>.stride, index: 0)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            enc.endEncoding()
            return (false, false, w, h)
        }
    }

    private static func computeViewportAndUV(
        sourceWidth: Int,
        sourceHeight: Int,
        drawableSize: CGSize,
        scalingMode: StreamScalingMode
    ) -> (viewport: MTLViewport, uvScale: SIMD2<Float>, uvOffset: SIMD2<Float>) {
        let dw = max(Double(drawableSize.width), 2.0)
        let dh = max(Double(drawableSize.height), 2.0)
        let fullViewport = MTLViewport(originX: 0, originY: 0, width: dw, height: dh, znear: 0, zfar: 1)
        guard sourceWidth > 0, sourceHeight > 0 else {
            return (fullViewport, SIMD2<Float>(1, 1), .zero)
        }

        switch scalingMode {
        case .stretch:
            return (fullViewport, SIMD2<Float>(1, 1), .zero)
        case .fill:
            let srcAspect = Double(sourceWidth) / Double(sourceHeight)
            let dstAspect = dw / dh
            if abs(srcAspect - dstAspect) < 0.001 {
                return (fullViewport, SIMD2<Float>(1, 1), .zero)
            }
            if srcAspect > dstAspect {
                let scaleX = Float(dstAspect / srcAspect)
                return (fullViewport, SIMD2<Float>(scaleX, 1), SIMD2<Float>((1 - scaleX) * 0.5, 0))
            } else {
                let scaleY = Float(srcAspect / dstAspect)
                return (fullViewport, SIMD2<Float>(1, scaleY), SIMD2<Float>(0, (1 - scaleY) * 0.5))
            }
        case .fit:
            return (
                aspectFitViewport(sourceWidth: sourceWidth, sourceHeight: sourceHeight, drawableSize: drawableSize),
                SIMD2<Float>(1, 1),
                .zero
            )
        }
    }

    private static func aspectFitViewport(sourceWidth: Int, sourceHeight: Int, drawableSize: CGSize) -> MTLViewport {
        let dw = max(Double(drawableSize.width), 2.0)
        let dh = max(Double(drawableSize.height), 2.0)
        guard sourceWidth > 0, sourceHeight > 0 else {
            return MTLViewport(originX: 0, originY: 0, width: dw, height: dh, znear: 0, zfar: 1)
        }
        let srcAspect = Double(sourceWidth) / Double(sourceHeight)
        let dstAspect = dw / dh
        let w: Double
        let h: Double
        if dstAspect > srcAspect {
            h = dh
            w = dh * srcAspect
        } else {
            w = dw
            h = dw / srcAspect
        }
        return MTLViewport(
            originX: (dw - w) * 0.5,
            originY: (dh - h) * 0.5,
            width: w,
            height: h,
            znear: 0,
            zfar: 1
        )
    }

    private static func fillsDrawable(_ viewport: MTLViewport, drawableSize: CGSize) -> Bool {
        viewport.originX <= 0.5
            && viewport.originY <= 0.5
            && viewport.width >= Double(drawableSize.width) - 0.5
            && viewport.height >= Double(drawableSize.height) - 0.5
    }

    private static func spatialEdgeParameters(
        quality: StreamQualityConfig,
        viewportWidth: Double,
        viewportHeight: Double
    ) -> (feather: Float, cornerRadius: Float, aspect: Float, transparentClear: Bool) {
        #if os(visionOS)
        let feather = Float(max(0.0, quality.visionSpatial.edgeBlend) * 0.35)
        let cornerRadius = Float(max(0.0, quality.visionSpatial.cornerRadius))
        let aspect = Float(max(viewportWidth, 1.0) / max(viewportHeight, 1.0))
        let transparentClear = feather > 0.0005 || cornerRadius > 0.0005
        return (feather, cornerRadius, aspect, transparentClear)
        #else
        return (0, 0, 1.0, false)
        #endif
    }

    private func makeRGBUniforms(
        texWidth: Int,
        texHeight: Int,
        uvScale: SIMD2<Float>,
        uvOffset: SIMD2<Float>,
        tuning: PictureTuningConfig,
        edgeFeather: Float = 0,
        cornerRadius: Float = 0,
        aspect: Float = 1
    ) -> RGBUniforms {
        RGBUniforms(
            uvScale: uvScale,
            uvOffset: uvOffset,
            texelSize: SIMD2<Float>(1.0 / Float(max(texWidth, 1)), 1.0 / Float(max(texHeight, 1))),
            sharpness: Float(tuning.sharpness),
            vibrance: Float(tuning.vibrance),
            brightness: Float(tuning.brightness),
            contrast: Float(tuning.contrast),
            edgeFeather: edgeFeather,
            cornerRadius: cornerRadius,
            aspect: aspect
        )
    }

    private func encodeYUVDraw(
        encoder: MTLRenderCommandEncoder,
        luma: MTLTexture,
        chroma: MTLTexture,
        pixelBuffer: CVPixelBuffer,
        frame: DecodedPixelFrame,
        edrHeadroom: Double,
        uvScale: SIMD2<Float>,
        uvOffset: SIMD2<Float>,
        texelSize: SIMD2<Float>,
        tuning: PictureTuningConfig,
        edgeFeather: Float = 0,
        cornerRadius: Float = 0,
        aspect: Float = 1
    ) {
        encoder.setRenderPipelineState(yuvPipeline)
        encoder.setFragmentTexture(luma, index: 0)
        encoder.setFragmentTexture(chroma, index: 1)

        var uniforms = makeYUVUniforms(
            pixelBuffer: pixelBuffer,
            frame: frame,
            edrHeadroom: edrHeadroom,
            uvScale: uvScale,
            uvOffset: uvOffset,
            texelSize: texelSize,
            tuning: tuning,
            edgeFeather: edgeFeather,
            cornerRadius: cornerRadius,
            aspect: aspect
        )
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<YUVUniforms>.stride, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
    }

    private func makeYUVUniforms(
        pixelBuffer: CVPixelBuffer,
        frame: DecodedPixelFrame,
        edrHeadroom: Double,
        uvScale: SIMD2<Float>,
        uvOffset: SIMD2<Float>,
        texelSize: SIMD2<Float>,
        tuning: PictureTuningConfig,
        edgeFeather: Float = 0,
        cornerRadius: Float = 0,
        aspect: Float = 1
    ) -> YUVUniforms {
        let fmt = CVPixelBufferGetPixelFormatType(pixelBuffer)
        let is10Bit = PrismVideoPixelFormat.isDirectMetalBiPlanar10Bit(fmt)
        let isFullRange = PrismVideoPixelFormat.isFullRange(fmt)
        let isBT2020: Bool = if frame.colorSpace == .hdr10PQ || frame.colorSpace == .hdrHLG {
            true
        } else {
            (CVBufferCopyAttachment(pixelBuffer, kCVImageBufferYCbCrMatrixKey, nil) as? String)
                == (kCVImageBufferYCbCrMatrix_ITU_R_2020 as String)
        }

        let transferMode: Int32 = switch frame.colorSpace {
        case .hdr10PQ: 1
        case .hdrHLG: 2
        case .sdr709, .linearP3: 0
        }

        let yOffset: Float
        let yScale: Float
        let cOffset: Float
        let cScaleFactor: Float
        if isFullRange {
            yOffset = 0.0
            yScale = 1.0
            cOffset = is10Bit ? (32768.0 / 65535.0) : (128.0 / 255.0)
            cScaleFactor = 1.0
        } else if is10Bit {
            yOffset = 4096.0 / 65535.0
            yScale = 65535.0 / 56064.0
            cOffset = 32768.0 / 65535.0
            cScaleFactor = 65535.0 / 57344.0
        } else {
            yOffset = 16.0 / 255.0
            yScale = 255.0 / 219.0
            cOffset = 128.0 / 255.0
            cScaleFactor = 255.0 / 224.0
        }

        let matrix: simd_float3x3 = if isBT2020 {
            simd_float3x3(
                SIMD3<Float>(yScale, yScale, yScale),
                SIMD3<Float>(0.0, -0.164553 * cScaleFactor, 1.881400 * cScaleFactor),
                SIMD3<Float>(1.474600 * cScaleFactor, -0.571353 * cScaleFactor, 0.0)
            )
        } else {
            simd_float3x3(
                SIMD3<Float>(yScale, yScale, yScale),
                SIMD3<Float>(0.0, -0.187324 * cScaleFactor, 1.855600 * cScaleFactor),
                SIMD3<Float>(1.574800 * cScaleFactor, -0.468124 * cScaleFactor, 0.0)
            )
        }
        return YUVUniforms(
            matrix: matrix,
            offset: SIMD3<Float>(yOffset, cOffset, cOffset),
            uvScale: uvScale,
            uvOffset: uvOffset,
            texelSize: texelSize,
            transferMode: transferMode,
            edrHeadroom: Float(max(edrHeadroom, 1.0)),
            sharpness: Float(tuning.sharpness),
            vibrance: Float(tuning.vibrance),
            brightness: Float(tuning.brightness),
            contrast: Float(tuning.contrast),
            edgeFeather: edgeFeather,
            cornerRadius: cornerRadius,
            aspect: aspect
        )
    }

    #if canImport(MetalFX) && !os(tvOS)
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
        if fpsRingCount < 256 {
            fpsRing[(fpsRingHead + fpsRingCount) & 255] = now
            fpsRingCount += 1
        } else {
            fpsRing[fpsRingHead] = now
            fpsRingHead = (fpsRingHead + 1) & 255
        }
        while fpsRingCount > 0 && (now - fpsRing[fpsRingHead]) > 1.0 {
            fpsRingHead = (fpsRingHead + 1) & 255
            fpsRingCount -= 1
        }
        guard now - lastMetricsEmit >= 0.25 else { return }
        lastMetricsEmit = now
        let measuredFPS = Double(fpsRingCount)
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
    private let normalizer = PrismPixelBufferNormalizer()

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
        guard let frame else { return }

        let cvBuffer: CVPixelBuffer
        if let nativeBuffer = (frame.buffer as? LKRTCCVPixelBuffer)?.pixelBuffer {
            cvBuffer = nativeBuffer
        } else {
            let i420 = frame.buffer.toI420()
            guard let converted = normalizer.convertPlanarI420ToNV12(
                width: Int(i420.width),
                height: Int(i420.height),
                dataY: i420.dataY,
                strideY: Int(i420.strideY),
                dataU: i420.dataU,
                strideU: Int(i420.strideU),
                dataV: i420.dataV,
                strideV: Int(i420.strideV)
            ) else {
                return
            }
            cvBuffer = converted
        }

        let fmt = CVPixelBufferGetPixelFormatType(cvBuffer)
        let is10Bit = PrismVideoPixelFormat.isLikely10Bit(fmt, pixelBuffer: cvBuffer)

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
