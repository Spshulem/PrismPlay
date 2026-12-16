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
        if let direct = base.createDecoder(info) {
            return direct
        }
        if info.name.uppercased() == "H264" {
            return base.createDecoder(LKRTCVideoCodecInfo(name: "H264"))
        }
        return nil
    }

    public func supportedCodecs() -> [LKRTCVideoCodecInfo] {
        var codecs = base.supportedCodecs()
        func appendIfMissing(_ codec: LKRTCVideoCodecInfo) {
            let targetName = codec.name.uppercased()
            if !codecs.contains(where: { $0.name.uppercased() == targetName && $0.parameters == codec.parameters }) {
                codecs.append(codec)
            }
        }

        // H.264: Advertise High, Main, Baseline, High 4:4:4 (max valid WebRTC level 5.2 = 0x34)
        // in both packetization-mode 1 and 0 alongside defaults.
        for profileLevel in ["640034", "4d0034", "420034", "f40034"] {
            for packetizationMode in ["1", "0"] {
                appendIfMissing(
                    LKRTCVideoCodecInfo(
                        name: "H264",
                        parameters: [
                            "level-asymmetry-allowed": "1",
                            "packetization-mode": packetizationMode,
                            "profile-level-id": profileLevel,
                        ]
                    )
                )
            }
        }
        for profileLevel in ["640c34", "42e034"] {
            appendIfMissing(
                LKRTCVideoCodecInfo(
                    name: "H264",
                    parameters: [
                        "level-asymmetry-allowed": "1",
                        "packetization-mode": "0",
                        "profile-level-id": profileLevel,
                    ]
                )
            )
        }

        // H.265 / HEVC: Main (1), Main10 (2), and 4:4:4 Range Extensions (4), tier 0 & 1, level-id=180.
        for profileId in ["1", "2", "4"] {
            for tierFlag in ["0", "1"] {
                appendIfMissing(
                    LKRTCVideoCodecInfo(
                        name: "H265",
                        parameters: [
                            "profile-id": profileId,
                            "tier-flag": tierFlag,
                            "level-id": "180",
                            "tx-mode": "SRST",
                        ]
                    )
                )
                appendIfMissing(
                    LKRTCVideoCodecInfo(
                        name: "H265",
                        parameters: [
                            "profile-id": profileId,
                            "tier-flag": tierFlag,
                            "level-id": "180",
                        ]
                    )
                )
            }
        }

        // AV1: profile 0 (4:2:0) & profile 1 (4:4:4), tier 0 & 1, level-idx=16.
        for profile in ["0", "1"] {
            for tier in ["0", "1"] {
                appendIfMissing(
                    LKRTCVideoCodecInfo(
                        name: "AV1",
                        parameters: [
                            "profile": profile,
                            "level-idx": "16",
                            "tier": tier,
                        ]
                    )
                )
            }
        }

        return codecs
    }

    private func isH265(_ info: LKRTCVideoCodecInfo) -> Bool {
        let name = info.name.uppercased()
        return name == "H265" || name == "HEVC"
    }
}
