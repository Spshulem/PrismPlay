import AudioToolbox
import AVFoundation
import Foundation
import os.log
import Synchronization

private nonisolated let opusLog = Logger(subsystem: "org.prismplay", category: "OpusAudio")

/// Native Apple AudioToolbox (`kAudioFormatOpus`) + `AVAudioEngine` real-time PCM player
/// for non-WebRTC direct stream transports (PS5 Remote Play, Moonlight, etc.).
public final nonisolated class PrismOpusAudioPlayer: @unchecked Sendable {
    public let sampleRate: Int
    public let channels: Int
    public let frameSize: Int

    private let pcmFormat: AVAudioFormat
    private let stateLock = Mutex<PlayerState>(PlayerState())
    private static let maxQueuedBuffers = 8
    private static let noMoreInputStatus: OSStatus = 1001

    private struct PlayerState: @unchecked Sendable {
        var converter: AudioConverterRef?
        var engine: AVAudioEngine?
        var playerNode: AVAudioPlayerNode?
        var pendingBuffers: Int = 0
        var isRunning: Bool = false
    }

    public init(sampleRate: Int = 48_000, channels: Int = 2, frameSize: Int = 480) {
        self.sampleRate = max(8_000, sampleRate)
        self.channels = min(max(channels, 1), 8)
        self.frameSize = max(120, frameSize)
        self.pcmFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: Double(self.sampleRate),
            channels: AVAudioChannelCount(self.channels),
            interleaved: false
        ) ?? AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!
    }

    deinit {
        stop()
    }

    /// Initializes the `AudioConverterRef` for Opus -> Linear PCM without starting audio hardware.
    @discardableResult
    public func prepareDecoder() -> Bool {
        var inASBD = AudioStreamBasicDescription(
            mSampleRate: Double(sampleRate),
            mFormatID: kAudioFormatOpus,
            mFormatFlags: 0,
            mBytesPerPacket: 0,
            mFramesPerPacket: UInt32(frameSize),
            mBytesPerFrame: 0,
            mChannelsPerFrame: UInt32(channels),
            mBitsPerChannel: 0,
            mReserved: 0
        )
        var outASBD = pcmFormat.streamDescription.pointee

        return stateLock.withLock { state in
            if state.converter != nil { return true }
            var newConverter: AudioConverterRef?
            let status = AudioConverterNew(&inASBD, &outASBD, &newConverter)
            guard status == noErr, let newConverter else {
                opusLog.error("AudioConverterNew(Opus->PCM) failed: status=\(status)")
                return false
            }
            state.converter = newConverter
            return true
        }
    }

    /// Starts the `AVAudioEngine` playback graph and prepares the Opus decoder.
    public func start() throws {
        guard prepareDecoder() else {
            throw NSError(
                domain: "org.prismplay.audio",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: "Unable to initialize Apple kAudioFormatOpus decoder."]
            )
        }

        let alreadyRunning = stateLock.withLock { $0.isRunning }
        if alreadyRunning { return }

        let engine = AVAudioEngine()
        let node = AVAudioPlayerNode()
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: pcmFormat)
        engine.prepare()
        try engine.start()
        node.play()

        stateLock.withLock { state in
            state.engine = engine
            state.playerNode = node
            state.pendingBuffers = 0
            state.isRunning = true
        }
        opusLog.info("Opus player started: \(self.sampleRate) Hz, \(self.channels) ch, \(self.frameSize) samples/frame")
    }

    /// Decodes a single raw Opus packet into a non-interleaved Float32 `AVAudioPCMBuffer`.
    public func decodeOpusPacket(_ opusPacket: Data) -> AVAudioPCMBuffer? {
        guard !opusPacket.isEmpty else { return nil }
        guard prepareDecoder() else { return nil }

        // Opus packets can hold up to 60ms (e.g., 2880 samples at 48kHz).
        let capacity = AVAudioFrameCount(max(frameSize * 2, sampleRate / 16))
        guard let pcmBuffer = AVAudioPCMBuffer(pcmFormat: pcmFormat, frameCapacity: capacity) else {
            return nil
        }
        pcmBuffer.frameLength = capacity

        var outputFrames = UInt32(capacity)
        let channelsCount = UInt32(channels)

        let status: OSStatus = stateLock.withLock { state in
            guard let converter = state.converter else { return -50 }
            return opusPacket.withUnsafeBytes { rawBuf in
                guard let base = rawBuf.baseAddress else { return -50 }
                var ctx = OpusCallbackContext(
                    dataPointer: base,
                    byteCount: UInt32(rawBuf.count),
                    channelCount: channelsCount,
                    packetDescription: AudioStreamPacketDescription(
                        mStartOffset: 0,
                        mVariableFramesInPacket: 0,
                        mDataByteSize: UInt32(rawBuf.count)
                    ),
                    consumed: false
                )
                return withUnsafeMutablePointer(to: &ctx) { ctxPtr in
                    AudioConverterFillComplexBuffer(
                        converter,
                        Self.opusInputProc,
                        ctxPtr,
                        &outputFrames,
                        pcmBuffer.mutableAudioBufferList,
                        nil
                    )
                }
            }
        }

        guard status == noErr || status == Self.noMoreInputStatus, outputFrames > 0 else {
            return nil
        }
        pcmBuffer.frameLength = AVAudioFrameCount(outputFrames)
        return pcmBuffer
    }

    /// Decodes an Opus packet and schedules it on the `AVAudioPlayerNode` with bounded jitter latency.
    public func enqueueOpusPacket(_ opusPacket: Data) {
        let canQueue = stateLock.withLock { state in
            state.isRunning && state.pendingBuffers < Self.maxQueuedBuffers
        }
        guard canQueue else { return }
        guard let buffer = decodeOpusPacket(opusPacket) else { return }

        stateLock.withLock { state in
            guard state.isRunning, let node = state.playerNode else { return }
            state.pendingBuffers += 1
            node.scheduleBuffer(buffer) { [weak self] in
                self?.stateLock.withLock { st in
                    st.pendingBuffers = max(0, st.pendingBuffers - 1)
                }
            }
        }
    }

    public func stop() {
        stateLock.withLock { state in
            state.playerNode?.stop()
            state.engine?.stop()
            if let converter = state.converter {
                AudioConverterDispose(converter)
            }
            state.converter = nil
            state.engine = nil
            state.playerNode = nil
            state.pendingBuffers = 0
            state.isRunning = false
        }
    }

    private struct OpusCallbackContext {
        let dataPointer: UnsafeRawPointer
        let byteCount: UInt32
        let channelCount: UInt32
        var packetDescription: AudioStreamPacketDescription
        var consumed: Bool
    }

    private static let opusInputProc: AudioConverterComplexInputDataProc = {
        _, ioNumberDataPackets, ioData, outDataPacketDescription, inUserData in
        guard let inUserData else {
            ioNumberDataPackets.pointee = 0
            return noErr
        }
        let ctx = inUserData.assumingMemoryBound(to: OpusCallbackContext.self)
        if ctx.pointee.consumed {
            ioNumberDataPackets.pointee = 0
            return PrismOpusAudioPlayer.noMoreInputStatus
        }
        ctx.pointee.consumed = true
        ioNumberDataPackets.pointee = 1
        ioData.pointee.mNumberBuffers = 1
        ioData.pointee.mBuffers.mNumberChannels = ctx.pointee.channelCount
        ioData.pointee.mBuffers.mData = UnsafeMutableRawPointer(mutating: ctx.pointee.dataPointer)
        ioData.pointee.mBuffers.mDataByteSize = ctx.pointee.byteCount
        if let outDataPacketDescription {
            outDataPacketDescription.pointee = withUnsafeMutablePointer(to: &ctx.pointee.packetDescription) { $0 }
        }
        return noErr
    }
}
