import Foundation

public enum ProviderAuthState: Equatable, Sendable {
    case signedOut
    case signingIn(String)
    case signedIn(accountName: String, tier: String?)
    case error(String)

    public var isSignedIn: Bool {
        if case .signedIn = self { return true }
        return false
    }

    public var statusLabel: String {
        switch self {
        case .signedOut: "Signed Out"
        case let .signingIn(detail): detail
        case let .signedIn(accountName, tier):
            if let tier, !tier.isEmpty {
                "\(accountName) (\(tier))"
            } else {
                accountName
            }
        case let .error(message): "Auth Error: \(message)"
        }
    }
}

public struct DeviceCodePromptInfo: Identifiable, Equatable, Sendable {
    public let id: String
    public let providerID: ProviderID
    public let userCode: String
    public let verificationURL: URL
    public let verificationURLComplete: URL?
    public let expiresAt: Date
    public let detailText: String

    public init(
        id: String = UUID().uuidString,
        providerID: ProviderID,
        userCode: String,
        verificationURL: URL,
        verificationURLComplete: URL? = nil,
        expiresAt: Date,
        detailText: String = "Open the verification link on any device and enter the code below."
    ) {
        self.id = id
        self.providerID = providerID
        self.userCode = userCode
        self.verificationURL = verificationURL
        self.verificationURLComplete = verificationURLComplete
        self.expiresAt = expiresAt
        self.detailText = detailText
    }
}

public enum StreamSessionState: Equatable, Sendable {
    case idle
    case authenticating
    case allocating(status: String)
    case queued(position: Int, etaSeconds: Int?)
    case connecting
    case streaming
    case reconnecting
    case failed(String)
    case ended

    public var isActive: Bool {
        switch self {
        case .authenticating, .allocating, .queued, .connecting, .streaming, .reconnecting:
            true
        case .idle, .failed, .ended:
            false
        }
    }

    public var displayText: String {
        switch self {
        case .idle: "Idle"
        case .authenticating: "Authenticating…"
        case let .allocating(status): status
        case let .queued(position, eta):
            if let eta {
                "Queue position #\(position) (~\(eta)s)"
            } else {
                "Queue position #\(position)"
            }
        case .connecting: "Establishing stream…"
        case .streaming: "Streaming"
        case .reconnecting: "Reconnecting…"
        case let .failed(message): "Failed: \(message)"
        case .ended: "Session Ended"
        }
    }
}
