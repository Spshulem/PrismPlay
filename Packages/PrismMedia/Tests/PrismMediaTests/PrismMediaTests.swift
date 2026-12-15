import Foundation
import Testing
@testable import PrismMedia
@testable import PrismCore

@Suite("PrismMedia Tests")
struct PrismMediaTests {
    @Test("H.265 Annex-B parser detects VPS, SPS, PPS, and IDR NAL units")
    func h265AnnexBParsing() {
        // 4-byte start codes for VPS(32 -> 0x40), SPS(33 -> 0x42), PPS(34 -> 0x44), IDR(19 -> 0x26)
        let stream = Data([
            0x00, 0x00, 0x00, 0x01, 0x40, 0x01, 0xAA,
            0x00, 0x00, 0x00, 0x01, 0x42, 0x01, 0xBB, 0xCC,
            0x00, 0x00, 0x01, 0x44, 0x01, 0xDD,
            0x00, 0x00, 0x00, 0x01, 0x26, 0x01, 0xEE, 0xFF,
        ])
        let nalus = H265AnnexBConverter.nalUnits(in: stream)
        #expect(nalus.count == 4)
        #expect(nalus.map(\.type) == [32, 33, 34, 19])

        let params = H265AnnexBConverter.parameterSets(in: stream, nalus: nalus)
        #expect(params?.units.count == 3)

        let avcc = H265AnnexBConverter.makeAVCCBlockBuffer(data: stream, nalus: nalus)
        #expect(avcc != nil)
    }

    @Test("Metal renderer compiles PrismShaders.metal and initializes pipelines")
    func metalRendererPipelineInit() {
        let renderer = PrismMetalRenderer()
        #expect(renderer != nil)
    }

    @Test("HardwareVideoCapabilities detects current host capabilities")
    @MainActor
    func hardwareCapabilitiesDetection() {
        let caps = HardwareVideoCapabilities.detect()
        #expect(!caps.gpuName.isEmpty)
        #expect(caps.maxDisplayRefreshRate >= 60)
    }
}
