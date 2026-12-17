import CoreVideo
import Foundation
@preconcurrency import LiveKitWebRTC
import Synchronization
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

    @Test("PrismDirectVideoDecoder scans H.264 Annex-B SPS/PPS/IDR and handles invalid/empty input safely")
    func directVideoDecoderH264ScanAndReset() throws {
        let renderer = try #require(PrismMetalRenderer())
        let decoder = PrismDirectVideoDecoder(codec: .h264, sink: renderer)
        #expect(!decoder.decodeAccessUnit(Data(), timestampNs: 0))
        #expect(!decoder.hasConfiguredFormat)

        let h264Stream = Data([
            0x00, 0x00, 0x00, 0x01, 0x67, 0x42, 0xE0, 0x1E, // SPS (type 7)
            0x00, 0x00, 0x01, 0x68, 0xCE, 0x3C, 0x80,       // PPS (type 8)
            0x00, 0x00, 0x00, 0x01, 0x65, 0x88, 0x84,       // IDR (type 5)
        ])
        let nalus = PrismDirectVideoDecoder.scanAnnexBNALUs(in: h264Stream, isHEVC: false)
        #expect(nalus.map(\.type) == [7, 8, 5])
        decoder.invalidate()
        #expect(!decoder.hasConfiguredFormat)
    }

    @Test("PrismVideoPixelFormat inspects hvcC/av1C bitstreams and selects uncompressed Metal formats")
    func pixelFormatInspectionAndMetalSelection() {
        var hvcC = Data(repeating: 0, count: 19)
        hvcC[16] = 0x01 // 4:2:0
        hvcC[17] = 0x02 // bitDepthLumaMinus8 = 2 -> 10-bit
        let hevc10 = PrismVideoPixelFormat.inspectHEVC(hvcC: hvcC)
        #expect(hevc10.isTenBit)
        #expect(hevc10.bitDepth == 10)
        #expect(hevc10.chroma == .yuv420)
        let hevcFormats = PrismVideoPixelFormat.preferredUncompressedMetalFormats(for: hevc10)
        #expect(hevcFormats.first == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange)
        #expect(hevcFormats.allSatisfy { PrismVideoPixelFormat.isDirectMetalSupported($0) })

        // av1C byte 2: high_bitdepth (0x40), !subsampling_x & !subsampling_y -> 10-bit 4:4:4
        let av1C = Data([0x81, 0x00, 0x40])
        let av1_10_444 = PrismVideoPixelFormat.inspectAV1(av1C: av1C)
        #expect(av1_10_444.isTenBit)
        #expect(av1_10_444.chroma == .yuv444)
        let av1Formats = PrismVideoPixelFormat.preferredUncompressedMetalFormats(for: av1_10_444)
        #expect(av1Formats.first == kCVPixelFormatType_444YpCbCr10BiPlanarVideoRange)
        #expect(av1Formats.allSatisfy { PrismVideoPixelFormat.isDirectMetalSupported($0) })

        #expect(PrismVideoPixelFormat.isDirectMetalSupported(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange))
        #expect(PrismVideoPixelFormat.isDirectMetalSupported(kCVPixelFormatType_420YpCbCr10BiPlanarFullRange))
        #expect(!PrismVideoPixelFormat.isDirectMetalSupported(kCVPixelFormatType_420YpCbCr8Planar))
    }

    @Test("PrismPixelBufferNormalizer converts 3-plane YUV420p CVPixelBuffer into direct Metal biplanar buffer")
    func pixelNormalizerConverts3PlaneToBiPlanar() throws {
        var planarBuffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            64,
            64,
            kCVPixelFormatType_420YpCbCr8Planar,
            [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary,
            &planarBuffer
        )
        #expect(status == kCVReturnSuccess)
        let src = try #require(planarBuffer)

        let normalizer = PrismPixelBufferNormalizer()
        let out = try #require(normalizer.ensureDirectMetalBuffer(from: src))
        let outFmt = CVPixelBufferGetPixelFormatType(out)
        #expect(PrismVideoPixelFormat.isDirectMetalSupported(outFmt))
        #expect(CVPixelBufferGetPlaneCount(out) == 2)
    }

    @Test("PrismVideoDecoderFactory negotiates GFN H264 High/Main/Baseline, H265 Tier-1/4:4:4, and AV1 4:4:4 without rejecting m=video or RTCP mux")
    func webrtcDecoderFactoryNegotiatesGFNProfiles() throws {
        LKRTCInitializeSSL()
        let factory = LKRTCPeerConnectionFactory(
            encoderFactory: LKRTCDefaultVideoEncoderFactory(),
            decoderFactory: PrismVideoDecoderFactory(supportsAV1HardwareDecode: true)
        )

        let fp = "a=fingerprint:sha-256 00:11:22:33:44:55:66:77:88:99:AA:BB:CC:DD:EE:FF:00:11:22:33:44:55:66:77:88:99:AA:BB:CC:DD:EE:FF"
        let header = [
            "v=0",
            "o=- 123456 2 IN IP4 127.0.0.1",
            "s=-",
            "t=0 0",
            "a=ice-lite",
            "a=group:BUNDLE 0 1 2",
        ]
        let audioSection = [
            "m=audio 9 UDP/TLS/RTP/SAVPF 111",
            "c=IN IP4 127.0.0.1",
            "a=ice-ufrag:ufrag1",
            "a=ice-pwd:passwordpasswordpassword1",
            fp,
            "a=setup:actpass",
            "a=mid:1",
            "a=sendonly",
            "a=rtcp-mux",
            "a=rtpmap:111 opus/48000/2",
        ]
        let appSection = [
            "m=application 9 UDP/DTLS/SCTP webrtc-datachannel",
            "c=IN IP4 127.0.0.1",
            "a=ice-ufrag:ufrag2",
            "a=ice-pwd:passwordpasswordpassword2",
            fp,
            "a=setup:actpass",
            "a=mid:2",
            "a=sctp-port:5000",
        ]

        let cases: [(String, [String])] = [
            ("H264 High 640032", ["a=rtpmap:96 H264/90000", "a=fmtp:96 level-asymmetry-allowed=1;packetization-mode=1;profile-level-id=640032"]),
            ("H264 Main/Baseline", ["a=rtpmap:96 H264/90000", "a=fmtp:96 level-asymmetry-allowed=1;packetization-mode=1;profile-level-id=4d0032", "a=rtpmap:97 H264/90000", "a=fmtp:97 level-asymmetry-allowed=1;packetization-mode=1;profile-level-id=42001f"]),
            ("H265 Main10 Tier-1", ["a=rtpmap:96 H265/90000", "a=fmtp:96 level-id=180;profile-id=2;tier-flag=1;tx-mode=SRST"]),
            ("H265 YUV444 Profile-4", ["a=rtpmap:96 H265/90000", "a=fmtp:96 level-id=153;profile-id=4;tier-flag=0;tx-mode=SRST"]),
            ("AV1 Profile-1 4:4:4", ["a=rtpmap:96 AV1/90000", "a=fmtp:96 level-idx=12;profile=1;tier=0"]),
        ]

        for (label, videoFormatLines) in cases {
            let pts = videoFormatLines.compactMap { line -> String? in
                guard line.hasPrefix("a=rtpmap:") else { return nil }
                return line.dropFirst("a=rtpmap:".count).components(separatedBy: " ").first.map { String($0) }
            }.joined(separator: " ")

            let offer = (header + [
                "m=video 9 UDP/TLS/RTP/SAVPF \(pts)",
                "c=IN IP4 127.0.0.1",
                "a=ice-ufrag:ufrag0",
                "a=ice-pwd:passwordpasswordpassword0",
                fp,
                "a=setup:actpass",
                "a=mid:0",
                "a=sendonly",
                "a=rtcp-mux",
            ] + videoFormatLines + audioSection + appSection).joined(separator: "\r\n") + "\r\n"

            let cfg = LKRTCConfiguration()
            cfg.sdpSemantics = .unifiedPlan
            cfg.bundlePolicy = .maxBundle
            cfg.rtcpMuxPolicy = .require
            let pc = try #require(
                factory.peerConnection(
                    with: cfg,
                    constraints: LKRTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil),
                    delegate: nil
                )
            )
            defer { pc.close() }

            let dcCfg = LKRTCDataChannelConfiguration()
            dcCfg.isOrdered = true
            _ = pc.dataChannel(forLabel: "input_channel_v1", configuration: dcCfg)

            let sem = DispatchSemaphore(value: 0)
            let state = Mutex<(failure: String?, videoLine: String)>((nil, ""))

            pc.setRemoteDescription(LKRTCSessionDescription(type: .offer, sdp: offer)) { err in
                if let err {
                    state.withLock { $0.failure = "\(label) setRemoteDescription: \(err.localizedDescription)" }
                    sem.signal()
                    return
                }
                let answerConstraints = LKRTCMediaConstraints(
                    mandatoryConstraints: ["OfferToReceiveVideo": "true", "OfferToReceiveAudio": "true"],
                    optionalConstraints: nil
                )
                pc.answer(for: answerConstraints) { answer, err in
                    if let err {
                        state.withLock { $0.failure = "\(label) answer: \(err.localizedDescription)" }
                        sem.signal()
                        return
                    }
                    guard let answer else {
                        state.withLock { $0.failure = "\(label) nil answer" }
                        sem.signal()
                        return
                    }
                    let line = answer.sdp.components(separatedBy: "\r\n").first { $0.hasPrefix("m=video") } ?? ""
                    state.withLock { $0.videoLine = line }
                    pc.setLocalDescription(answer) { err in
                        if let err {
                            state.withLock { $0.failure = "\(label) setLocalDescription: \(err.localizedDescription)" }
                        }
                        sem.signal()
                    }
                }
            }
            sem.wait()

            let finalState = state.withLock { $0 }
            #expect(finalState.failure == nil, Comment(rawValue: finalState.failure ?? ""))
            #expect(finalState.videoLine.hasPrefix("m=video 9 "), Comment(rawValue: "\(label) answer line: \(finalState.videoLine)"))
        }
    }

    @Test("PrismOpusAudioPlayer decodes 10ms 48kHz stereo Opus packets using native AudioToolbox")
    func opusAudioPlayerDecodePacket() throws {
        let player = PrismOpusAudioPlayer(sampleRate: 48_000, channels: 2, frameSize: 480)
        #expect(player.prepareDecoder())
        let silentOpusPacket = Data([0xF4, 0xFF, 0xFE])
        let first = try #require(player.decodeOpusPacket(silentOpusPacket))
        #expect(first.frameLength > 0)
        #expect(first.format.channelCount == 2)
        let second = try #require(player.decodeOpusPacket(silentOpusPacket))
        #expect(second.frameLength == 480)
        player.stop()
    }

    @Test("UnifiedInputHub injects ordered Enter-wrapped text dictation keystrokes")
    @MainActor
    func unifiedInputHubOrderedTextInjection() async throws {
        let hub = UnifiedInputHub()
        final class Collector: @unchecked Sendable {
            var events: [KeyboardInputEvent] = []
        }
        let collector = Collector()
        let token = hub.addKeyboardHandler { ev in
            collector.events.append(ev)
        }
        defer { hub.removeKeyboardHandler(token) }

        hub.injectTextInput("/p hi", pressEnterBefore: true, pressEnterAfter: true)
        try await Task.sleep(for: .milliseconds(260))

        // 7 keys (Enter + / p space h i + Enter) = 14 down/up events in order
        #expect(collector.events.count == 14)
        #expect(collector.events.first?.hidUsageCode == 40)
        #expect(collector.events.first?.isDown == true)
        #expect(collector.events.last?.hidUsageCode == 40)
        #expect(collector.events.last?.isDown == false)
    }
}
