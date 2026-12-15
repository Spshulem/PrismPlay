import Foundation
import Observation
import PrismCore
import PrismMedia

/// Clean-room MIT PS Plus Cloud catalog & streaming client.
public actor PSPlusCloudClient {
    public static let cloudCatalogEndpoint = URL(string: "https://web.np.playstation.com/api/graphql/v1/op")!

    private let urlSession: URLSession

    public init(urlSession: URLSession = .shared) {
        self.urlSession = urlSession
    }

    public func fetchCloudCatalog(accessToken: String, query: String?) async throws -> [CatalogItem] {
        var req = URLRequest(url: Self.cloudCatalogEndpoint)
        req.httpMethod = "GET"
        req.timeoutInterval = 12
        req.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Accept")

        if let (data, response) = try? await urlSession.data(for: req),
           let http = response as? HTTPURLResponse,
           (200 ..< 300).contains(http.statusCode)
        {
            let parsed = Self.parseCloudCatalog(from: data)
            if !parsed.isEmpty {
                if let q = query?.trimmingCharacters(in: .whitespacesAndNewlines), !q.isEmpty {
                    return parsed.filter { $0.title.localizedCaseInsensitiveContains(q) }
                }
                return parsed
            }
        }
        throw ProviderError.sessionFailed("PS Plus Premium cloud catalog endpoint rejected token or returned no cloud-streamable titles for this PSN region.")
    }

    public static func parseCloudCatalog(from data: Data) -> [CatalogItem] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let dataNode = root["data"] as? [String: Any],
              let titles = (dataNode["cloudTitles"] as? [[String: Any]]) ?? (dataNode["titles"] as? [[String: Any]])
        else { return [] }

        return titles.compactMap { row in
            guard let id = row["id"] as? String,
                  let name = row["name"] as? String
            else { return nil }
            let poster = (row["posterUrl"] as? String).flatMap(URL.init(string:))
            return CatalogItem(
                id: "pscloud:\(id)",
                providerID: .playStationCloud,
                title: name,
                subtitle: "PS Plus Cloud Streaming",
                artworkURL: poster,
                storefront: row["genre"] as? String,
                supportsHDR: true,
                supports120Hz: false,
                metadata: ["launchId": id]
            )
        }
    }

    public func startCloudSession(titleId: String, accessToken: String, quality: StreamQualityConfig) async throws -> URL {
        guard let url = URL(string: "https://cloud.playstation.com/api/v1/sessions") else {
            throw ProviderError.sessionFailed("Invalid PS Cloud session URL.")
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 20
        req.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: [
            "titleId": titleId,
            "resolution": quality.resolution.wireResolutionString,
            "hdr": quality.colorMode.prefersHDR,
        ])
        let (data, response) = try await urlSession.data(for: req)
        guard let http = response as? HTTPURLResponse, (200 ..< 300).contains(http.statusCode),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let endpoint = json["streamUrl"] as? String,
              let streamURL = URL(string: endpoint)
        else {
            throw ProviderError.sessionFailed("PS Plus Cloud session allocation failed (PS Plus Premium entitlement required).")
        }
        return streamURL
    }
}

@Observable
public final class PlayStationRemoteProvider: NSObject, HostManagementCapability, @unchecked Sendable {
    public let descriptor = ProviderDescriptor(
        id: .playStationRemote,
        displayName: "Remote Console (PS)",
        shortTag: "4K · 60Hz · HDR10",
        subtitle: "Clean-room MIT PS4/PS5 LAN & WAN console streaming + DualSense haptics",
        sfSymbolName: "gamecontroller",
        accentHex: 0x00439C,
        maturity: .ready,
        supportsWebOAuth: true,
        supportsDeviceCodeAuth: false,
        supportsCatalog: true,
        supportsConsoleTargets: true,
        supportsHDR10Bit: true,
        supports120Hz: false,
        maxResolutionLabel: "4K 60Hz HDR"
    )

    @MainActor public private(set) var authState: ProviderAuthState = .signedOut
    @MainActor public private(set) var sessionState: StreamSessionState = .idle
    @MainActor public private(set) var latestMetrics = StreamMetrics()
    @MainActor public private(set) var knownHosts: [ManualHostEntry] = []

    private let authClient = PSNAuthAndDiscoveryClient()
    private var tokens: PSNSessionTokens?
    private var streamTransport: PlayStationStreamTransport?
    private weak var activeInputSource: (any InputEventSource)?
    private weak var activeVideoSink: (any VideoFrameSink)?
    private var gamepadToken: UUID?

    public override init() {
        super.init()
    }

    public func restoreSession() async {
        let savedTokens = await authClient.loadTokens()
        let savedConsoles = await authClient.loadConsoles()
        tokens = savedTokens
        await MainActor.run {
            knownHosts = savedConsoles
            if let savedTokens {
                authState = .signedIn(accountName: savedTokens.onlineID, tier: "\(savedConsoles.count) Console(s)")
            }
        }
    }

    public func signInInteractive(authenticate: @escaping InteractiveAuthCallback) async throws {
        await MainActor.run { authState = .signingIn("Opening PlayStation Network sign-in…") }
        let pkce = PSNAuthAndDiscoveryClient.makePKCEPair()
        guard let url = PSNAuthAndDiscoveryClient.buildAuthorizeURL(codeChallenge: pkce.challenge) else {
            throw ProviderError.sessionFailed("Unable to build PSN authorize URL.")
        }
        do {
            let callbackURL = try await authenticate(url, "com.scee.psxandroid.scecompcall")
            guard let comps = URLComponents(url: callbackURL, resolvingAgainstBaseURL: false),
                  let code = comps.queryItems?.first(where: { $0.name == "code" })?.value
            else {
                throw ProviderError.sessionFailed("PSN authorization code missing from callback.")
            }
            let newTokens = try await authClient.exchangeCode(code, verifier: pkce.verifier)
            try await authClient.saveTokens(newTokens)
            tokens = newTokens
            await MainActor.run {
                authState = .signedIn(accountName: newTokens.onlineID, tier: "PSN Linked")
            }
        } catch {
            let nsError = error as NSError
            if error is CancellationError || (nsError.domain == "com.apple.AuthenticationServices.WebAuthenticationSession" && nsError.code == 1) {
                await MainActor.run { authState = .signedOut }
            } else {
                await MainActor.run { authState = .error(error.localizedDescription) }
            }
            throw error
        }
    }

    public func startDeviceCodeSignIn() async throws -> DeviceCodePromptInfo {
        throw ProviderError.unsupportedAction("Use PSN Web Sign-In and 8-digit console PIN pairing.")
    }

    public func completeDeviceCodeSignIn(prompt: DeviceCodePromptInfo) async throws {}

    public func signOut() async {
        await stopSession()
        await authClient.clearTokens()
        tokens = nil
        await MainActor.run { authState = .signedOut }
    }

    @discardableResult
    public func discoverHosts() async throws -> [ManualHostEntry] {
        var existing = await authClient.loadConsoles()
        let discovered = await authClient.discoverConsoles()
        for item in discovered where !existing.contains(where: { $0.id == item.id }) {
            existing.append(item)
        }
        try await authClient.saveConsoles(existing)
        await MainActor.run { knownHosts = existing }
        return existing
    }

    public func addManualHost(name: String?, address: String, port: Int) async throws -> ManualHostEntry {
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw ProviderError.networkError("Console IP address cannot be empty.")
        }
        let resolvedPort = port > 0 ? port : 9295
        let entry = ManualHostEntry(
            id: "psn:\(trimmed):\(resolvedPort)",
            providerID: .playStationRemote,
            name: (name?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false) ? name! : "PS5 (\(trimmed))",
            hostAddress: trimmed,
            port: resolvedPort,
            isPaired: false
        )
        var list = await authClient.loadConsoles()
        list.removeAll { $0.id == entry.id }
        list.append(entry)
        try await authClient.saveConsoles(list)
        await MainActor.run { knownHosts = list }
        return entry
    }

    public func pairHost(hostID: String, pin: String) async throws {
        var list = await authClient.loadConsoles()
        guard let idx = list.firstIndex(where: { $0.id == hostID }) else {
            throw ProviderError.sessionFailed("Console not found.")
        }
        let accountID = tokens?.accountID ?? "psn-local"
        let paired = try await authClient.registerConsole(host: list[idx], pin: pin, accountID: accountID)
        list[idx] = paired
        try await authClient.saveConsoles(list)
        await MainActor.run { knownHosts = list }
    }

    public func removeHost(hostID: String) async {
        var list = await authClient.loadConsoles()
        list.removeAll { $0.id == hostID }
        try? await authClient.saveConsoles(list)
        await MainActor.run { knownHosts = list }
    }

    public func wakeConsole(address: String, isPS5: Bool = true) async {
        await authClient.sendWakeupPacket(address: address, isPS5: isPS5)
    }

    public func fetchCatalog(query: String?) async throws -> [CatalogItem] {
        let list = await authClient.loadConsoles()
        let items = list.map { console in
            CatalogItem(
                id: "psremote:\(console.id)",
                providerID: .playStationRemote,
                title: console.name,
                subtitle: console.isPaired ? "Paired · \(console.hostAddress)" : "Needs 8-digit PIN Pairing",
                storefront: "PlayStation",
                isConsoleTarget: true,
                supportsHDR: true,
                supports120Hz: false,
                metadata: ["hostId": console.id]
            )
        }
        if let q = query?.trimmingCharacters(in: .whitespacesAndNewlines), !q.isEmpty {
            return items.filter { $0.title.localizedCaseInsensitiveContains(q) }
        }
        return items
    }

    public func startSession(
        item: CatalogItem,
        quality: StreamQualityConfig,
        videoSink: any VideoFrameSink,
        inputSource: any InputEventSource
    ) async throws {
        let hostId = item.metadata["hostId"] ?? item.id
        let consoles = await authClient.loadConsoles()
        guard let console = consoles.first(where: { $0.id == hostId }) ?? consoles.first else {
            throw ProviderError.notSignedIn("Add or discover a PlayStation console first.")
        }

        await stopSession()
        activeVideoSink = videoSink
        activeInputSource = inputSource

        await MainActor.run {
            sessionState = .allocating(status: "Waking \(console.name)…")
            StreamAudioCoordinator.shared.configureForStreaming(enableMicrophone: quality.enableMicrophone)
        }

        let transport = PlayStationStreamTransport(
            hostAddress: console.hostAddress,
            port: console.port,
            registKey: console.certificateFingerprint ?? "00000000",
            quality: quality,
            videoSink: videoSink
        )
        streamTransport = transport
        await MainActor.run { sessionState = .connecting }
        try await transport.start { haptic in
            inputSource.triggerHaptics(haptic)
        }
        gamepadToken = inputSource.addGamepadHandler { state in
            transport.sendControllerReport(state)
        }
        await MainActor.run { sessionState = .streaming }
    }

    public func stopSession() async {
        if let token = gamepadToken {
            activeInputSource?.removeGamepadHandler(token)
        }
        gamepadToken = nil
        streamTransport?.stop()
        streamTransport = nil
        activeVideoSink?.resetVideoSurface()
        await MainActor.run {
            StreamAudioCoordinator.shared.deactivate()
            sessionState = .ended
        }
    }
}

@Observable
public final class PlayStationCloudProvider: NSObject, StreamingProvider, @unchecked Sendable {
    public let descriptor = ProviderDescriptor(
        id: .playStationCloud,
        displayName: "Console Cloud (PS+)",
        shortTag: "4K · 60Hz · HDR10",
        subtitle: "Clean-room MIT PSN PKCE + PlayStation Plus cloud library",
        sfSymbolName: "sparkles.tv",
        accentHex: 0x0070D1,
        maturity: .ready,
        supportsWebOAuth: true,
        supportsDeviceCodeAuth: false,
        supportsCatalog: true,
        supportsConsoleTargets: false,
        supportsHDR10Bit: true,
        supports120Hz: false,
        maxResolutionLabel: "4K 60Hz HDR"
    )

    @MainActor public private(set) var authState: ProviderAuthState = .signedOut
    @MainActor public private(set) var sessionState: StreamSessionState = .idle
    @MainActor public private(set) var latestMetrics = StreamMetrics()

    private let authClient = PSNAuthAndDiscoveryClient()
    private let cloudClient = PSPlusCloudClient()
    private var tokens: PSNSessionTokens?
    private var cloudTransport: PlayStationStreamTransport?
    private weak var activeInputSource: (any InputEventSource)?
    private weak var activeVideoSink: (any VideoFrameSink)?
    private var gamepadToken: UUID?

    public override init() {
        super.init()
    }

    public func restoreSession() async {
        if let saved = await authClient.loadTokens(), !saved.isExpired {
            tokens = saved
            await MainActor.run {
                authState = .signedIn(accountName: saved.onlineID, tier: "PS Plus Cloud")
            }
        }
    }

    public func signInInteractive(authenticate: @escaping InteractiveAuthCallback) async throws {
        await MainActor.run { authState = .signingIn("Opening PlayStation Network sign-in…") }
        let pkce = PSNAuthAndDiscoveryClient.makePKCEPair()
        guard let url = PSNAuthAndDiscoveryClient.buildAuthorizeURL(codeChallenge: pkce.challenge) else {
            throw ProviderError.sessionFailed("Unable to build PSN authorize URL.")
        }
        do {
            let callbackURL = try await authenticate(url, "com.scee.psxandroid.scecompcall")
            guard let comps = URLComponents(url: callbackURL, resolvingAgainstBaseURL: false),
                  let code = comps.queryItems?.first(where: { $0.name == "code" })?.value
            else {
                throw ProviderError.sessionFailed("PSN authorization code missing from callback.")
            }
            let newTokens = try await authClient.exchangeCode(code, verifier: pkce.verifier)
            try await authClient.saveTokens(newTokens)
            tokens = newTokens
            await MainActor.run {
                authState = .signedIn(accountName: newTokens.onlineID, tier: "PS Plus Cloud")
            }
        } catch {
            let nsError = error as NSError
            if error is CancellationError || (nsError.domain == "com.apple.AuthenticationServices.WebAuthenticationSession" && nsError.code == 1) {
                await MainActor.run { authState = .signedOut }
            } else {
                await MainActor.run { authState = .error(error.localizedDescription) }
            }
            throw error
        }
    }

    public func startDeviceCodeSignIn() async throws -> DeviceCodePromptInfo {
        throw ProviderError.unsupportedAction("Sign in with PlayStation Network OAuth.")
    }

    public func completeDeviceCodeSignIn(prompt: DeviceCodePromptInfo) async throws {}

    public func signOut() async {
        await stopSession()
        await authClient.clearTokens()
        tokens = nil
        await MainActor.run { authState = .signedOut }
    }

    public func fetchCatalog(query: String?) async throws -> [CatalogItem] {
        guard let tokens else {
            throw ProviderError.notSignedIn(descriptor.displayName)
        }
        return try await cloudClient.fetchCloudCatalog(accessToken: tokens.accessToken, query: query)
    }

    public func startSession(
        item: CatalogItem,
        quality: StreamQualityConfig,
        videoSink: any VideoFrameSink,
        inputSource: any InputEventSource
    ) async throws {
        guard let tokens else {
            throw ProviderError.notSignedIn(descriptor.displayName)
        }
        await stopSession()
        activeVideoSink = videoSink
        activeInputSource = inputSource

        let launchId = item.metadata["launchId"] ?? item.id
        await MainActor.run {
            sessionState = .allocating(status: "Requesting PS Plus Cloud instance…")
            StreamAudioCoordinator.shared.configureForStreaming(enableMicrophone: quality.enableMicrophone)
        }
        let streamURL = try await cloudClient.startCloudSession(
            titleId: launchId,
            accessToken: tokens.accessToken,
            quality: quality
        )
        let host = streamURL.host ?? "cloud.playstation.com"
        let port = streamURL.port ?? 9295
        let transport = PlayStationStreamTransport(
            hostAddress: host,
            port: port,
            registKey: tokens.accessToken,
            quality: quality,
            videoSink: videoSink
        )
        cloudTransport = transport
        await MainActor.run { sessionState = .connecting }
        try await transport.start { haptic in
            inputSource.triggerHaptics(haptic)
        }
        gamepadToken = inputSource.addGamepadHandler { state in
            transport.sendControllerReport(state)
        }
        await MainActor.run { sessionState = .streaming }
    }

    public func stopSession() async {
        if let token = gamepadToken {
            activeInputSource?.removeGamepadHandler(token)
        }
        gamepadToken = nil
        cloudTransport?.stop()
        cloudTransport = nil
        activeVideoSink?.resetVideoSurface()
        await MainActor.run {
            StreamAudioCoordinator.shared.deactivate()
            sessionState = .ended
        }
    }
}
