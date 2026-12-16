import Foundation

public enum FeedbackCategory: String, CaseIterable, Identifiable, Codable, Hashable, Sendable {
    case bugReport = "bug_report"
    case streamingIssue = "streaming_issue"
    case featureRequest = "feature_request"
    case controllerInput = "controller_input"
    case general = "general"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .bugReport:
            "Bug Report"
        case .streamingIssue:
            "Streaming Quality"
        case .featureRequest:
            "Feature Idea"
        case .controllerInput:
            "Controller & Input"
        case .general:
            "General Feedback"
        }
    }

    public var sfSymbol: String {
        switch self {
        case .bugReport:
            "ladybug"
        case .streamingIssue:
            "antenna.radiowaves.left.and.right"
        case .featureRequest:
            "lightbulb"
        case .controllerInput:
            "gamecontroller"
        case .general:
            "bubble.left.and.bubble.right"
        }
    }
}

public struct FeedbackDiagnostics: Codable, Hashable, Sendable {
    public let appVersion: String
    public let platform: String
    public let osVersion: String
    public let qualitySummary: String

    public init(
        appVersion: String,
        platform: String,
        osVersion: String,
        qualitySummary: String
    ) {
        self.appVersion = appVersion
        self.platform = platform
        self.osVersion = osVersion
        self.qualitySummary = qualitySummary
    }

    public var summaryLine: String {
        [appVersion, platform, osVersion, qualitySummary]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
    }
}

public struct FeedbackSubmission: Codable, Identifiable, Hashable, Sendable {
    public let id: String
    public let createdAtISO: String
    public let category: FeedbackCategory
    public let message: String
    public let reporterName: String?
    public let contactEmail: String?
    public let relatedService: String?
    public let diagnostics: FeedbackDiagnostics?

    public init(
        id: String = "prismplay-\(UUID().uuidString.lowercased())",
        createdAtISO: String = ISO8601DateFormatter().string(from: Date()),
        category: FeedbackCategory,
        message: String,
        reporterName: String? = nil,
        contactEmail: String? = nil,
        relatedService: String? = nil,
        diagnostics: FeedbackDiagnostics? = nil
    ) {
        self.id = id
        self.createdAtISO = createdAtISO
        self.category = category
        self.message = message
        self.reporterName = reporterName
        self.contactEmail = contactEmail
        self.relatedService = relatedService
        self.diagnostics = diagnostics
    }

    public func encodePayload() throws -> Data {
        var body: [String: String] = [
            "category": category.rawValue,
            "priority": "medium",
            "message": message.trimmingCharacters(in: .whitespacesAndNewlines),
            "subject": "[PrismPlay Feedback] \(category.title)",
        ]

        if let name = Self.cleanedOptional(reporterName) {
            body["name"] = name
        }
        if let email = Self.cleanedOptional(contactEmail) {
            body["email"] = email
        }
        if let relatedService = Self.cleanedOptional(relatedService) {
            body["relatedService"] = relatedService
        }
        if let diagnostics {
            if let platform = Self.cleanedOptional(diagnostics.platform) {
                body["platform"] = platform
            }
            if let appVersion = Self.cleanedOptional(diagnostics.appVersion) {
                body["appVersion"] = appVersion
            }
            if let osVersion = Self.cleanedOptional(diagnostics.osVersion) {
                body["osVersion"] = osVersion
            }
            if let qualitySummary = Self.cleanedOptional(diagnostics.qualitySummary) {
                body["qualitySummary"] = qualitySummary
            }
        }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(body)
    }

    private static func cleanedOptional(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

public enum FeedbackSubmitResult: Equatable, Sendable {
    case sent(recordId: String?)
    case queuedOffline
    case validationError(String)
}
