import Foundation

public typealias InteractiveAuthCallback = @MainActor @Sendable (URL, String) async throws -> URL

public protocol StreamingProvider: AnyObject, Sendable {
    var descriptor: ProviderDescriptor { get }

    @MainActor var authState: ProviderAuthState { get }
    @MainActor var sessionState: StreamSessionState { get }
    @MainActor var latestMetrics: StreamMetrics { get }

    /// Restore previously saved session credentials from Keychain on launch.
    func restoreSession() async

    /// Interactive web OAuth sign-in using `ASWebAuthenticationSession` supplied by the host app.
    func signInInteractive(authenticate: @escaping InteractiveAuthCallback) async throws

    /// Initiates a QR / PIN device-code login flow.
    func startDeviceCodeSignIn() async throws -> DeviceCodePromptInfo

    /// Polls for completion of an active device-code login flow.
    func completeDeviceCodeSignIn(prompt: DeviceCodePromptInfo) async throws

    /// Signs out and clears stored credentials for this provider.
    func signOut() async

    /// Fetches playable titles or remote consoles for the signed-in account.
    func fetchCatalog(query: String?) async throws -> [CatalogItem]

    /// Starts streaming the chosen catalog item or console target.
    func startSession(
        item: CatalogItem,
        quality: StreamQualityConfig,
        videoSink: any VideoFrameSink,
        inputSource: any InputEventSource
    ) async throws

    /// Cleanly terminates the active streaming session and remote allocation.
    func stopSession() async
}

public struct ManualHostEntry: Identifiable, Hashable, Codable, Sendable {
    public let id: String
    public let providerID: ProviderID
    public var name: String
    public var hostAddress: String
    public var port: Int
    public var isPaired: Bool
    public var certificateFingerprint: String?

    public init(
        id: String,
        providerID: ProviderID,
        name: String,
        hostAddress: String,
        port: Int,
        isPaired: Bool = false,
        certificateFingerprint: String? = nil
    ) {
        self.id = id
        self.providerID = providerID
        self.name = name
        self.hostAddress = hostAddress
        self.port = port
        self.isPaired = isPaired
        self.certificateFingerprint = certificateFingerprint
    }
}

public protocol HostManagementCapability: StreamingProvider {
    @MainActor var knownHosts: [ManualHostEntry] { get }
    func discoverHosts() async throws -> [ManualHostEntry]
    func addManualHost(name: String?, address: String, port: Int) async throws -> ManualHostEntry
    func pairHost(hostID: String, pin: String) async throws
    func removeHost(hostID: String) async
}

public enum ProviderError: Error, LocalizedError, Sendable {
    case unsupportedAction(String)
    case notSignedIn(String)
    case roadmapStub(providerName: String, milestone: String, details: String)
    case sessionFailed(String)
    case networkError(String)

    public var errorDescription: String? {
        switch self {
        case let .unsupportedAction(msg): msg
        case let .notSignedIn(provider): "Sign in to \(provider) first."
        case let .roadmapStub(name, milestone, details):
            "\(name) is scheduled for \(milestone): \(details)"
        case let .sessionFailed(msg): msg
        case let .networkError(msg): msg
        }
    }
}
