#if !os(tvOS)
import AVFoundation
import Foundation
import Observation
@preconcurrency import Speech

public enum VoiceChatDeliveryMode: String, CaseIterable, Identifiable, Sendable {
    case mmoChatEnterWrap = "MMO Enter"
    case directPlusEnter = "Direct + Enter"
    case directType = "Type Only"

    public var id: String { rawValue }
}

public enum VoiceChatChannelPrefix: String, CaseIterable, Identifiable, Sendable {
    case none = ""
    case party = "/p "
    case guild = "/g "
    case raid = "/r "
    case say = "/s "

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .none: "Direct"
        case .party: "/p"
        case .guild: "/g"
        case .raid: "/r"
        case .say: "/s"
        }
    }
}

@MainActor
@Observable
public final class VoiceDictationController {
    public var isListening = false
    public var draftText = ""
    public var deliveryMode: VoiceChatDeliveryMode = .mmoChatEnterWrap
    public var channelPrefix: VoiceChatChannelPrefix = .none
    public var errorMessage: String?

    private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US")) ?? SFSpeechRecognizer()
    private var audioEngine: AVAudioEngine?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private var onAutoCommit: ((String) -> Void)?

    public init() {}

    public func toggleListening(onAutoCommit: @escaping (String) -> Void) {
        if isListening {
            stopAndCommit(commitCurrent: true)
            return
        }
        self.onAutoCommit = onAutoCommit
        errorMessage = nil

        let currentStatus = SFSpeechRecognizer.authorizationStatus()
        if currentStatus == .authorized {
            beginAudioRecognition()
        } else {
            SFSpeechRecognizer.requestAuthorization { status in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if status == .authorized {
                        self.beginAudioRecognition()
                    } else {
                        self.errorMessage = "Enable Speech Recognition in System Settings to use voice dictation."
                    }
                }
            }
        }
    }

    public func stopAndCommit(commitCurrent: Bool = false) {
        let finalDraft = draftText.trimmingCharacters(in: .whitespacesAndNewlines)
        audioEngine?.stop()
        audioEngine?.inputNode.removeTap(onBus: 0)
        request?.endAudio()
        recognitionTask?.cancel()
        audioEngine = nil
        request = nil
        recognitionTask = nil
        isListening = false

        if commitCurrent, !finalDraft.isEmpty {
            onAutoCommit?(finalDraft)
            draftText = ""
        }
    }

    public func formattedPayload(for text: String) -> (text: String, enterBefore: Bool, enterAfter: Bool) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let full = "\(channelPrefix.rawValue)\(trimmed)"
        switch deliveryMode {
        case .mmoChatEnterWrap:
            return (full, true, true)
        case .directPlusEnter:
            return (full, false, true)
        case .directType:
            return (full, false, false)
        }
    }

    private func beginAudioRecognition() {
        stopAndCommit(commitCurrent: false)
        guard let recognizer, recognizer.isAvailable else {
            errorMessage = "Speech recognizer unavailable right now."
            return
        }

        let engine = AVAudioEngine()
        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        if recognizer.supportsOnDeviceRecognition {
            req.requiresOnDeviceRecognition = true
        }

        let inputNode = engine.inputNode
        let format = inputNode.outputFormat(forBus: 0)
        Self.installAudioTap(on: inputNode, format: format, request: req)

        do {
            engine.prepare()
            try engine.start()
        } catch {
            errorMessage = error.localizedDescription
            return
        }

        self.audioEngine = engine
        self.request = req
        self.isListening = true

        recognitionTask = recognizer.recognitionTask(with: req) { [weak self] result, error in
            let spoken = result?.bestTranscription.formattedString
            let isFinal = result?.isFinal ?? false
            let errText = error?.localizedDescription
            Task { @MainActor [weak self] in
                guard let self else { return }
                if let spoken {
                    self.draftText = spoken
                }
                if isFinal {
                    self.stopAndCommit(commitCurrent: true)
                } else if let errText, self.isListening {
                    self.errorMessage = errText
                    self.stopAndCommit(commitCurrent: false)
                }
            }
        }
    }

    private nonisolated static func installAudioTap(
        on node: AVAudioInputNode,
        format: AVAudioFormat,
        request: SFSpeechAudioBufferRecognitionRequest
    ) {
        node.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            request.append(buffer)
        }
    }
}
#endif
