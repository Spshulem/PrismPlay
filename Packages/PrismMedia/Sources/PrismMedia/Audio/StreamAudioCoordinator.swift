import AVFoundation
import Foundation
import os.log

private nonisolated let audioLog = Logger(subsystem: "org.prismplay", category: "Audio")

public final class StreamAudioCoordinator: Sendable {
    public static let shared = StreamAudioCoordinator()

    private init() {}

    public func configureForStreaming(enableMicrophone: Bool) {
        #if os(tvOS)
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .default, options: [])
            try session.setPreferredIOBufferDuration(0.005)
            try session.setActive(true)
            audioLog.info("AVAudioSession active on tvOS playback mode")
        } catch {
            audioLog.warning("tvOS AVAudioSession setup failed: \(error.localizedDescription)")
        }
        #elseif !os(macOS)
        let session = AVAudioSession.sharedInstance()
        do {
            let category: AVAudioSession.Category = enableMicrophone ? .playAndRecord : .playback
            let options: AVAudioSession.CategoryOptions = enableMicrophone
                ? [.allowBluetoothHFP, .allowBluetoothA2DP, .defaultToSpeaker]
                : [.allowBluetoothA2DP]
            try session.setCategory(category, mode: .gameChat, options: options)
            try session.setPreferredIOBufferDuration(0.005)
            try session.setActive(true)
            audioLog.info("AVAudioSession active: category=\(category.rawValue) mic=\(enableMicrophone)")
        } catch {
            audioLog.warning("AVAudioSession setup failed: \(error.localizedDescription)")
        }
        #endif
    }

    public func deactivate() {
        #if !os(macOS)
        let session = AVAudioSession.sharedInstance()
        try? session.setActive(false, options: .notifyOthersOnDeactivation)
        #endif
    }
}
