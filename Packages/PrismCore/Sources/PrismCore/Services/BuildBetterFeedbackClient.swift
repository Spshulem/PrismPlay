import Foundation

public actor BuildBetterFeedbackClient {
    public typealias HTTPTransport = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    public static let defaultEndpoint = URL(string: "https://www.contextlimit.llc/api/prismplay/feedback")!
    public static let maxMessageLength = 4000
    public static let minMessageLength = 3

    private let endpoint: URL
    private let transport: HTTPTransport
    private let defaultsSuiteName: String?
    private let pendingQueueKey = "prismplay.feedback.pendingQueue.v1"
    private let maxQueueSize = 20

    public init(
        endpoint: URL = BuildBetterFeedbackClient.defaultEndpoint,
        defaultsSuiteName: String? = nil,
        transport: @escaping HTTPTransport = { request in
            try await URLSession.shared.data(for: request)
        }
    ) {
        self.endpoint = endpoint
        self.defaultsSuiteName = defaultsSuiteName
        self.transport = transport
    }

    public func submit(_ submission: FeedbackSubmission) async -> FeedbackSubmitResult {
        let trimmedMessage = submission.message.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedMessage.count < Self.minMessageLength {
            return .validationError("Please enter at least 3 characters of feedback.")
        }
        if trimmedMessage.count > Self.maxMessageLength {
            return .validationError("Please keep your feedback under \(Self.maxMessageLength) characters.")
        }

        let trimmedEmail = submission.contactEmail?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !trimmedEmail.isEmpty && !Self.isPlausibleEmail(trimmedEmail) {
            return .validationError("Please enter a valid email address, or leave it blank.")
        }

        let normalized = FeedbackSubmission(
            id: submission.id,
            createdAtISO: submission.createdAtISO,
            category: submission.category,
            message: trimmedMessage,
            reporterName: submission.reporterName,
            contactEmail: trimmedEmail.isEmpty ? nil : trimmedEmail,
            relatedService: submission.relatedService,
            diagnostics: submission.diagnostics
        )

        switch await deliver(normalized) {
        case let .delivered(recordId):
            _ = await flushPendingQueue()
            return .sent(recordId: recordId)
        case let .rejected(message):
            return .validationError(message)
        case .retryLater:
            enqueue(normalized)
            return .queuedOffline
        }
    }

    @discardableResult
    public func flushPendingQueue() async -> Int {
        let queue = loadQueue()
        guard !queue.isEmpty else { return 0 }

        var remaining: [FeedbackSubmission] = []
        var deliveredCount = 0
        var stopSending = false

        for item in queue {
            if stopSending {
                remaining.append(item)
                continue
            }
            switch await deliver(item) {
            case .delivered:
                deliveredCount += 1
            case .rejected:
                // Permanently malformed payload; drop rather than looping forever.
                continue
            case .retryLater:
                remaining.append(item)
                stopSending = true
            }
        }

        saveQueue(remaining)
        return deliveredCount
    }

    public func pendingCount() -> Int {
        loadQueue().count
    }

    // MARK: - Networking & Queue Persistence

    private enum DeliveryOutcome {
        case delivered(recordId: String?)
        case rejected(String)
        case retryLater
    }

    private func deliver(_ submission: FeedbackSubmission) async -> DeliveryOutcome {
        do {
            let payload = try submission.encodePayload()
            var request = URLRequest(url: endpoint)
            request.httpMethod = "POST"
            request.timeoutInterval = 15
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = payload

            let (data, response) = try await transport(request)
            guard let http = response as? HTTPURLResponse else {
                return .retryLater
            }

            if (200 ... 299).contains(http.statusCode) {
                let recordId = Self.parseRecordId(from: data)
                return .delivered(recordId: recordId)
            }

            if http.statusCode == 400 || http.statusCode == 429 {
                let serverMessage = Self.parseErrorMessage(from: data)
                    ?? (http.statusCode == 429
                        ? "Too many feedback submissions. Please wait a few minutes and try again."
                        : "Feedback could not be validated. Please check your message and email.")
                return .rejected(serverMessage)
            }

            return .retryLater
        } catch {
            return .retryLater
        }
    }

    private var defaults: UserDefaults {
        if let defaultsSuiteName, let suite = UserDefaults(suiteName: defaultsSuiteName) {
            return suite
        }
        return .standard
    }

    private func loadQueue() -> [FeedbackSubmission] {
        guard let data = defaults.data(forKey: pendingQueueKey),
              let decoded = try? JSONDecoder().decode([FeedbackSubmission].self, from: data)
        else {
            return []
        }
        return decoded
    }

    private func saveQueue(_ queue: [FeedbackSubmission]) {
        if queue.isEmpty {
            defaults.removeObject(forKey: pendingQueueKey)
            return
        }
        let capped = Array(queue.suffix(maxQueueSize))
        if let encoded = try? JSONEncoder().encode(capped) {
            defaults.set(encoded, forKey: pendingQueueKey)
        }
    }

    private func enqueue(_ submission: FeedbackSubmission) {
        var queue = loadQueue()
        if !queue.contains(where: { $0.id == submission.id }) {
            queue.append(submission)
            saveQueue(queue)
        }
    }

    private static func isPlausibleEmail(_ email: String) -> Bool {
        let parts = email.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty else { return false }
        let domain = parts[1]
        return domain.contains(".") && !domain.hasPrefix(".") && !domain.hasSuffix(".") && !email.contains(" ")
    }

    private static func parseRecordId(from data: Data) -> String? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let recordId = json["recordId"] as? String,
              !recordId.isEmpty
        else {
            return nil
        }
        return recordId
    }

    private static func parseErrorMessage(from data: Data) -> String? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let message = json["error"] as? String,
              !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else {
            return nil
        }
        return message
    }
}
