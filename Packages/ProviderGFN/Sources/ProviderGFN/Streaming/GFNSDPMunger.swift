import Foundation
import PrismCore

public nonisolated enum GFNSDPMunger {
    public static func videoCodecSummary(from sdp: String) -> String {
        let sep = sdp.contains("\r\n") ? "\r\n" : "\n"
        let lines = sdp.components(separatedBy: sep)
        var inVideo = false
        var entries: [String] = []
        for line in lines {
            if line.hasPrefix("m=video") {
                inVideo = true
                continue
            }
            if line.hasPrefix("m=") {
                inVideo = false
                continue
            }
            if inVideo && (line.hasPrefix("a=rtpmap:") || line.hasPrefix("a=fmtp:")) {
                entries.append(line)
            }
        }
        return entries.isEmpty ? "none" : entries.joined(separator: "; ")
    }

    public static func normalizeRemoteOffer(_ sdp: String) -> String {
        let sep = sdp.contains("\r\n") ? "\r\n" : "\n"
        let h265Normalized = rewriteH265Safety(sdp)
        let h264Regex = try? NSRegularExpression(pattern: #"profile-level-id=([0-9a-fA-F]{4})([0-9a-fA-F]{2})"#)
        let av1Regex = try? NSRegularExpression(pattern: #"level-idx=(\d+)"#)

        return h265Normalized.components(separatedBy: sep).map { line in
            guard line.hasPrefix("a=fmtp:") else { return line }
            var out = line

            if let h264Regex {
                let ns = out as NSString
                let matches = h264Regex.matches(in: out, range: NSRange(location: 0, length: ns.length))
                for match in matches.reversed() {
                    let prefix = ns.substring(with: match.range(at: 1))
                    let levelHex = ns.substring(with: match.range(at: 2))
                    if let levelVal = UInt8(levelHex, radix: 16), levelVal > 0x34,
                       let swiftRange = Range(match.range, in: out)
                    {
                        out.replaceSubrange(swiftRange, with: "profile-level-id=\(prefix)34")
                    }
                }
            }

            if let av1Regex {
                let ns = out as NSString
                let matches = av1Regex.matches(in: out, range: NSRange(location: 0, length: ns.length))
                for match in matches.reversed() {
                    let levelStr = ns.substring(with: match.range(at: 1))
                    if let levelVal = Int(levelStr), levelVal > 16,
                       let swiftRange = Range(match.range, in: out)
                    {
                        out.replaceSubrange(swiftRange, with: "level-idx=16")
                    }
                }
            }

            return out
        }.joined(separator: sep)
    }

    public static func preferCodec(
        _ sdp: String,
        codec: StreamVideoCodec,
        preferTenBit: Bool
    ) -> String {
        let targetName: String = switch codec {
        case .h264: "h264"
        case .auto, .hevcMain10: "h265"
        case .av1: "av1"
        }
        let sep = sdp.contains("\r\n") ? "\r\n" : "\n"
        let lines = sdp.components(separatedBy: sep)

        var allowedPTs = Set<String>()
        var inVideoScan = false
        for line in lines {
            if line.hasPrefix("m=video") {
                inVideoScan = true
                continue
            }
            if line.hasPrefix("m=") {
                inVideoScan = false
                continue
            }
            guard inVideoScan, line.hasPrefix("a=rtpmap:") else { continue }
            let parts = line.dropFirst("a=rtpmap:".count).components(separatedBy: " ")
            guard parts.count >= 2 else { continue }
            let pt = String(parts[0])
            let name = parts[1].components(separatedBy: "/").first?.lowercased() ?? ""
            if name == targetName || (targetName == "h265" && name == "hevc") {
                allowedPTs.insert(pt)
            }
        }

        guard !allowedPTs.isEmpty else {
            if codec == .auto {
                return preferCodec(sdp, codec: .av1, preferTenBit: false)
            }
            return codec == .h264 ? sdp : preferCodec(sdp, codec: .h264, preferTenBit: false)
        }

        inVideoScan = false
        for line in lines {
            if line.hasPrefix("m=video") {
                inVideoScan = true
                continue
            }
            if line.hasPrefix("m=") {
                inVideoScan = false
                continue
            }
            guard inVideoScan, line.hasPrefix("a=fmtp:") else { continue }
            let parts = line.dropFirst("a=fmtp:".count).components(separatedBy: " ")
            guard parts.count >= 2 else { continue }
            let rtxPT = String(parts[0])
            let params = parts.dropFirst().joined(separator: " ")
            if let aptRange = params.range(of: "apt=") {
                let apt = String(params[aptRange.upperBound...])
                    .components(separatedBy: CharacterSet(charactersIn: "; ")).first ?? ""
                if allowedPTs.contains(apt) {
                    allowedPTs.insert(rtxPT)
                }
            }
        }

        let preferredProfile = preferTenBit ? "profile-id=2" : "profile-id=1"
        var h265PreferredSet = Set<String>()
        if targetName == "h265" {
            for pt in allowedPTs {
                if lines.contains(where: { $0.hasPrefix("a=fmtp:\(pt) ") && $0.contains(preferredProfile) }) {
                    h265PreferredSet.insert(pt)
                }
            }
        }

        var result: [String] = []
        var inVideo = false
        for line in lines {
            if line.hasPrefix("m=video") {
                inVideo = true
                let parts = line.components(separatedBy: " ")
                if parts.count > 3, parts[1] != "0" {
                    let header = Array(parts.prefix(3))
                    let offeredPTs = Array(parts.dropFirst(3))
                    let ordered: [String] = if targetName == "h265" {
                        offeredPTs.filter { h265PreferredSet.contains($0) }
                            + offeredPTs.filter { allowedPTs.contains($0) && !h265PreferredSet.contains($0) }
                    } else {
                        offeredPTs.filter { allowedPTs.contains($0) }
                    }
                    if !ordered.isEmpty {
                        result.append((header + ordered).joined(separator: " "))
                    } else {
                        result.append(line)
                    }
                } else {
                    result.append(line)
                }
                continue
            }
            if line.hasPrefix("m=") {
                inVideo = false
            }
            if inVideo, let pt = attributeLinePT(line), !allowedPTs.contains(pt) {
                continue
            }
            result.append(line)
        }
        return result.joined(separator: sep)
    }

    public static func injectBandwidth(_ sdp: String, videoKbps: Int, audioKbps: Int = 256) -> String {
        let sep = sdp.contains("\r\n") ? "\r\n" : "\n"
        let lines = sdp.components(separatedBy: sep)
        var result: [String] = []

        var pendingBandwidth: String?
        var hasBandwidth = false
        var injected = false

        func flushPendingIfNeeded() {
            if let bw = pendingBandwidth, !hasBandwidth, !injected {
                result.append(bw)
                injected = true
            }
        }

        for line in lines {
            if line.hasPrefix("m=") {
                flushPendingIfNeeded()
                let parts = line.components(separatedBy: " ")
                let isRejected = parts.count > 1 && parts[1] == "0"
                if !isRejected && line.hasPrefix("m=video") {
                    pendingBandwidth = "b=AS:\(videoKbps)"
                } else if !isRejected && line.hasPrefix("m=audio") {
                    pendingBandwidth = "b=AS:\(audioKbps)"
                } else {
                    pendingBandwidth = nil
                }
                hasBandwidth = false
                injected = false
                result.append(line)
                continue
            }

            if pendingBandwidth != nil {
                if line.hasPrefix("b=") {
                    hasBandwidth = true
                    injected = true
                    result.append(line)
                    continue
                }
                if line.hasPrefix("c=") {
                    result.append(line)
                    flushPendingIfNeeded()
                    continue
                }
                if line.hasPrefix("a=") || line.hasPrefix("k=") {
                    flushPendingIfNeeded()
                }
            }

            if line.hasPrefix("a=fmtp:") && line.contains("minptime=") && !line.contains("stereo=1") {
                result.append(line + ";stereo=1")
                continue
            }
            result.append(line)
        }
        flushPendingIfNeeded()
        return result.joined(separator: sep)
    }

    public static func rewriteH265Safety(_ sdp: String) -> String {
        let sep = sdp.contains("\r\n") ? "\r\n" : "\n"
        return sdp.components(separatedBy: sep).map { line in
            guard line.hasPrefix("a=fmtp:") else { return line }
            var out = line.replacingOccurrences(of: "tier-flag=1", with: "tier-flag=0", options: .caseInsensitive)
            if out.contains("profile-id=2"), let range = out.range(of: #"level-id=(\d+)"#, options: .regularExpression) {
                let numStr = String(out[range]).replacingOccurrences(of: "level-id=", with: "")
                if let level = Int(numStr), level > 153 {
                    out = out.replacingCharacters(in: range, with: "level-id=153")
                }
            }
            return out
        }.joined(separator: sep)
    }

    public static func buildNvstSdp(
        quality: StreamQualityConfig,
        iceUfrag: String,
        icePwd: String,
        dtlsFingerprint: String
    ) -> String {
        let dims = quality.effectiveDimensions
        let maxBitrate = quality.maxBitrateKbps
        let minBitrate = max(5000, maxBitrate * 35 / 100)
        let initialBitrate = max(minBitrate, maxBitrate * 70 / 100)
        let chroma = quality.chromaSubsampling == .yuv444 ? 1 : 0

        let lines: [String] = [
            "v=0",
            "o=SdpTest test_id_13 14 IN IPv4 127.0.0.1",
            "s=-",
            "t=0 0",
            "a=general.icePassword:\(icePwd)",
            "a=general.iceUserNameFragment:\(iceUfrag)",
            "a=general.dtlsFingerprint:\(dtlsFingerprint)",
            "m=video 0 RTP/AVP",
            "a=msid:fbc-video-0",
            "a=vqos.fec.rateDropWindow:10",
            "a=vqos.fec.repairPercent:5",
            "a=vqos.drc.enable:0",
            "a=vqos.dfc.enable:0",
            "a=video.enableRtpNack:1",
            "a=video.packetSize:1140",
            "a=bwe.useOwdCongestionControl:1",
            "a=vqos.resControl.cpmRtc.enable:0",
            "a=vqos.resControl.cpmRtc.minResolutionPercent:100",
            "a=video.clientViewportWd:\(dims.width)",
            "a=video.clientViewportHt:\(dims.height)",
            "a=video.maxFPS:\(quality.frameRate.rawValue)",
            "a=video.initialBitrateKbps:\(initialBitrate)",
            "a=video.initialPeakBitrateKbps:\(maxBitrate)",
            "a=vqos.bw.maximumBitrateKbps:\(maxBitrate)",
            "a=vqos.bw.minimumBitrateKbps:\(minBitrate)",
            "a=vqos.bw.peakBitrateKbps:\(maxBitrate)",
            "a=video.bitDepth:\(quality.effectiveBitDepth)",
            "a=video.chromaFormat:\(chroma)",
            "m=audio 0 RTP/AVP",
            "a=msid:audio",
            "m=application 0 RTP/AVP",
            "a=msid:input_1",
            "a=ri.partialReliableThresholdMs:300",
            "a=ri.hidDeviceMask:4",
            "a=ri.enablePartiallyReliableTransferGamepad:65535",
            "a=ri.enablePartiallyReliableTransferHid:0",
            "",
        ]
        return lines.joined(separator: "\r\n")
    }

    private static func attributeLinePT(_ line: String) -> String? {
        for prefix in ["a=rtpmap:", "a=fmtp:", "a=rtcp-fb:"] {
            if line.hasPrefix(prefix) {
                return line.dropFirst(prefix.count).components(separatedBy: " ").first.map { String($0) }
            }
        }
        return nil
    }
}
