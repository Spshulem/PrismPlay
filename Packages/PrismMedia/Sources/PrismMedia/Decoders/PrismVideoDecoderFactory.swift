import Foundation
@preconcurrency import LiveKitWebRTC
import VideoToolbox

/// Decoder factory advertising H.265 Main10 (profile-id=2) and hardware AV1 alongside LiveKit defaults.
public final nonisolated class PrismVideoDecoderFactory: NSObject, LKRTCVideoDecoderFactory, @unchecked Sendable {
    private let base = LKRTCDefaultVideoDecoderFactory()
    private let supportsAV1HardwareDecode: Bool

    public init(supportsAV1HardwareDecode: Bool = VTIsHardwareDecodeSupported(kCMVideoCodecType_AV1)) {
        self.supportsAV1HardwareDecode = supportsAV1HardwareDecode
        super.init()
    }

    public func createDecoder(_ info: LKRTCVideoCodecInfo) -> LKRTCVideoDecoder? {
        if isH265(info) {
            return PrismH265Decoder()
        }
        if info.name.uppercased() == "AV1", supportsAV1HardwareDecode {
            return PrismAV1Decoder()
        }
        return base.createDecoder(info)
    }

    public func supportedCodecs() -> [LKRTCVideoCodecInfo] {
        var codecs = base.supportedCodecs()
        guard !codecs.contains(where: { isH265($0) && $0.parameters["profile-id"] == "2" }) else {
            return codecs
        }
        let main10 = codecs
            .filter { isH265($0) && ($0.parameters["profile-id"] ?? "1") == "1" }
            .map { info -> LKRTCVideoCodecInfo in
                var parameters = info.parameters
                parameters["profile-id"] = "2"
                return LKRTCVideoCodecInfo(name: info.name, parameters: parameters)
            }
        codecs.append(contentsOf: main10)
        return codecs
    }

    private func isH265(_ info: LKRTCVideoCodecInfo) -> Bool {
        let name = info.name.uppercased()
        return name == "H265" || name == "HEVC"
    }
}
