import Foundation
import Observation
import PrismCore
import PrismMedia

/// Clean-room MIT PS Plus Cloud catalog & streaming client.
public actor PSPlusCloudClient {
    public static let cloudCatalogEndpoint = URL(string: "https://web.np.playstation.com/api/graphql/v1/op")!
    public static let plusGamesCatalogURL = URL(string: "https://www.playstation.com/bin/imagic/gameslist?locale=en-us&categoryList=plus-games-list")!
    public static let plusClassicsCatalogURL = URL(string: "https://www.playstation.com/bin/imagic/gameslist?locale=en-us&categoryList=plus-classics-list")!
    public static let userGameListURL = URL(string: "https://m.np.playstation.com/api/gamelist/v2/users/me/titles?limit=100")!

    private let urlSession: URLSession

    public init(urlSession: URLSession = .shared) {
        self.urlSession = urlSession
    }

    public func fetchCloudCatalog(accessToken: String, query: String?) async throws -> [CatalogItem] {
        async let gamesFetch = fetchCatalogFeed(Self.plusGamesCatalogURL, label: "PS+ Game Catalog")
        async let classicsFetch = fetchCatalogFeed(Self.plusClassicsCatalogURL, label: "PS+ Classics")
        async let playedFetch = fetchUserPlayedTitles(accessToken: accessToken)

        let gamesItems = await gamesFetch
        let classicsItems = await classicsFetch
        let playedTitles = await playedFetch

        let merged = gamesItems + classicsItems
        guard !merged.isEmpty else {
            throw ProviderError.networkError("Unable to load the PlayStation Plus cloud-streamable game catalog.")
        }

        var seen = Set<String>()
        var deduped: [CatalogItem] = []
        for item in merged {
            let key = item.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if seen.insert(key).inserted {
                let inLibrary = playedTitles.contains(key)
                if inLibrary {
                    var meta = item.metadata
                    meta["inLibrary"] = "true"
                    deduped.append(
                        CatalogItem(
                            id: item.id,
                            providerID: item.providerID,
                            title: item.title,
                            subtitle: "In Your PSN Library · \(item.subtitle)",
                            artworkURL: item.artworkURL,
                            storefront: item.storefront,
                            isConsoleTarget: item.isConsoleTarget,
                            supportsHDR: item.supportsHDR,
                            supports120Hz: item.supports120Hz,
                            metadata: meta
                        )
                    )
                } else {
                    deduped.append(item)
                }
            }
        }

        let sorted = deduped.sorted { lhs, rhs in
            let lhsLib = lhs.metadata["inLibrary"] == "true"
            let rhsLib = rhs.metadata["inLibrary"] == "true"
            if lhsLib != rhsLib { return lhsLib }
            return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
        }

        if let q = query?.trimmingCharacters(in: .whitespacesAndNewlines), !q.isEmpty {
            return sorted.filter { $0.title.localizedCaseInsensitiveContains(q) }
        }
        return sorted
    }

    private func fetchCatalogFeed(_ url: URL, label: String) async -> [CatalogItem] {
        var req = URLRequest(url: url)
        req.timeoutInterval = 15
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        guard let (data, response) = try? await urlSession.data(for: req),
              let http = response as? HTTPURLResponse,
              (200 ..< 300).contains(http.statusCode)
        else { return [] }
        return Self.parsePlayStationPlusCatalog(from: data, categoryLabel: label)
    }

    private func fetchUserPlayedTitles(accessToken: String) async -> Set<String> {
        var req = URLRequest(url: Self.userGameListURL)
        req.timeoutInterval = 8
        req.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        guard let (data, response) = try? await urlSession.data(for: req),
              let http = response as? HTTPURLResponse,
              (200 ..< 300).contains(http.statusCode)
        else { return [] }
        return Self.parseUserPlayedTitles(from: data)
    }

    public static func parsePlayStationPlusCatalog(from data: Data, categoryLabel: String) -> [CatalogItem] {
        struct Group: Decodable {
            struct Game: Decodable {
                let conceptId: Int?
                let name: String?
                let nameEn: String?
                let imageUrl: String?
                let genre: [String]?
                let device: [String]?
                let productId: String?
                let streamingSupported: Bool?
            }
            let games: [Game]?
        }

        guard let groups = try? JSONDecoder().decode([Group].self, from: data) else { return [] }
        var items: [CatalogItem] = []
        for group in groups {
            for game in group.games ?? [] {
                guard game.streamingSupported == true,
                      let rawName = game.name ?? game.nameEn,
                      !rawName.isEmpty
                else { continue }

                let launchId = game.productId ?? game.conceptId.map(String.init) ?? rawName
                let devices = (game.device ?? []).filter { !$0.isEmpty }
                let deviceLabel = devices.joined(separator: "/")
                let subtitle = deviceLabel.isEmpty ? categoryLabel : "\(categoryLabel) · \(deviceLabel)"
                let genreLabel = game.genre?.first(where: { !$0.isEmpty })?.capitalized
                var meta: [String: String] = ["launchId": launchId]
                if let conceptId = game.conceptId {
                    meta["conceptId"] = String(conceptId)
                }

                items.append(
                    CatalogItem(
                        id: "pscloud:\(launchId)",
                        providerID: .playStationCloud,
                        title: rawName,
                        subtitle: subtitle,
                        artworkURL: game.imageUrl.flatMap(URL.init(string:)),
                        storefront: genreLabel,
                        supportsHDR: devices.contains("PS5"),
                        supports120Hz: false,
                        metadata: meta
                    )
                )
            }
        }
        return items
    }

    public static func parseUserPlayedTitles(from data: Data) -> Set<String> {
        struct Resp: Decodable {
            struct TitleEntry: Decodable {
                let name: String?
            }
            let titles: [TitleEntry]?
        }
        guard let decoded = try? JSONDecoder().decode(Resp.self, from: data) else { return [] }
        return Set(
            (decoded.titles ?? [])
                .compactMap { $0.name?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                .filter { !$0.isEmpty }
        )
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
            "resolution": quality.effectiveWireResolution,
            "hdr": quality.effectivePrefersHDR,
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
        displayName: "PlayStation Remote Play",
        shortTag: "PS5 & PS4",
        subtitle: "Stream your PS5 or PS4 at home or over the internet",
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
    private var restModeOnDisconnect = false

    public override init() {
        super.init()
    }

    public struct CompanionSnapshot: Codable, Sendable {
        public let tokens: PSNSessionTokens?
        public let consoles: [ManualHostEntry]
        public let registeredConsoles: [String: PSRegisteredConsole]
        public let cloudConsoles: [PSNCloudConsole]

        public init(
            tokens: PSNSessionTokens?,
            consoles: [ManualHostEntry],
            registeredConsoles: [String: PSRegisteredConsole],
            cloudConsoles: [PSNCloudConsole]
        ) {
            self.tokens = tokens
            self.consoles = consoles
            self.registeredConsoles = registeredConsoles
            self.cloudConsoles = cloudConsoles
        }
    }

    public func restoreSession() async {
        let savedTokens = await authClient.loadTokens()
        var savedConsoles = await authClient.loadConsoles()
        let cachedCloud = await authClient.loadCloudConsoles()
        if !cachedCloud.isEmpty {
            savedConsoles = Self.mergeCloudConsoles(cachedCloud, into: savedConsoles)
        }
        tokens = savedTokens
        await MainActor.run {
            knownHosts = savedConsoles
            if let savedTokens {
                authState = .signedIn(accountName: savedTokens.onlineID, tier: "\(savedConsoles.count) Console(s)")
            }
        }
    }

    public func exportCompanionSnapshot() async -> CompanionSnapshot {
        CompanionSnapshot(
            tokens: await authClient.loadTokens(),
            consoles: await authClient.loadConsoles(),
            registeredConsoles: await authClient.loadAllRegisteredConsoles(),
            cloudConsoles: await authClient.loadCloudConsoles()
        )
    }

    public func importCompanionSnapshot(_ snapshot: CompanionSnapshot) async throws {
        if let incomingTokens = snapshot.tokens {
            try await authClient.saveTokens(incomingTokens)
            tokens = incomingTokens
        }
        var regMap = await authClient.loadAllRegisteredConsoles()
        for (k, v) in snapshot.registeredConsoles {
            regMap[k] = v
        }
        if !regMap.isEmpty {
            try await authClient.saveAllRegisteredConsoles(regMap)
        }
        if !snapshot.cloudConsoles.isEmpty {
            try await authClient.saveCloudConsoles(snapshot.cloudConsoles)
        }
        var merged = await authClient.loadConsoles()
        for host in snapshot.consoles where !merged.contains(where: { $0.id == host.id }) {
            merged.append(host)
        }
        if !snapshot.cloudConsoles.isEmpty {
            merged = Self.mergeCloudConsoles(snapshot.cloudConsoles, into: merged)
        }
        try await authClient.saveConsoles(merged)
        await MainActor.run {
            knownHosts = merged
            if let activeTokens = tokens {
                authState = .signedIn(accountName: activeTokens.onlineID, tier: "\(merged.count) Console(s)")
            }
        }
    }

    public func completeSignInFromRedirectURL(_ urlString: String, clientDUID: String) async throws {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let code = comps.queryItems?.first(where: { $0.name == "code" })?.value
        else {
            throw ProviderError.sessionFailed("PSN authorization code missing from pasted redirect URL.")
        }
        let newTokens = try await authClient.exchangeCode(code, clientDUID: clientDUID)
        try await authClient.saveTokens(newTokens)
        tokens = newTokens

        var existingConsoles = await authClient.loadConsoles()
        if let cloudConsoles = try? await authClient.fetchCloudConsoles(accessToken: newTokens.accessToken) {
            existingConsoles = Self.mergeCloudConsoles(cloudConsoles, into: existingConsoles)
            try? await authClient.saveConsoles(existingConsoles)
        }
        await MainActor.run {
            knownHosts = existingConsoles
            authState = .signedIn(accountName: newTokens.onlineID, tier: "\(existingConsoles.count) Console(s)")
        }
    }

    public func signInInteractive(authenticate: @escaping InteractiveAuthCallback) async throws {
        await MainActor.run { authState = .signingIn("Opening PlayStation Network sign-in…") }
        let clientDUID = PSNAuthAndDiscoveryClient.getOrCreateClientDUID()
        guard let url = PSNAuthAndDiscoveryClient.buildAuthorizeURL(clientDUID: clientDUID) else {
            throw ProviderError.sessionFailed("Unable to build PSN authorize URL.")
        }
        do {
            let callbackURL = try await authenticate(url, PSNAuthAndDiscoveryClient.redirectURI)
            guard let comps = URLComponents(url: callbackURL, resolvingAgainstBaseURL: false),
                  let code = comps.queryItems?.first(where: { $0.name == "code" })?.value
            else {
                throw ProviderError.sessionFailed("PSN authorization code missing from callback.")
            }
            let newTokens = try await authClient.exchangeCode(code, clientDUID: clientDUID)
            try await authClient.saveTokens(newTokens)
            tokens = newTokens

            var existingConsoles = await authClient.loadConsoles()
            if let cloudConsoles = try? await authClient.fetchCloudConsoles(accessToken: newTokens.accessToken) {
                existingConsoles = Self.mergeCloudConsoles(cloudConsoles, into: existingConsoles)
                try? await authClient.saveConsoles(existingConsoles)
            }

            await MainActor.run {
                knownHosts = existingConsoles
                authState = .signedIn(accountName: newTokens.onlineID, tier: "\(existingConsoles.count) Console(s)")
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
        throw ProviderError.unsupportedAction("Use PSN Web Sign-In or add a local PS5 by IP + 8-digit PIN.")
    }

    public func completeDeviceCodeSignIn(prompt: DeviceCodePromptInfo) async throws {}

    public func signOut() async {
        await stopSession()
        await authClient.clearTokens()
        await authClient.clearCloudConsoles()
        var list = await authClient.loadConsoles()
        list.removeAll { $0.hostAddress.hasPrefix("psn://") }
        try? await authClient.saveConsoles(list)
        tokens = nil
        await MainActor.run {
            knownHosts = list
            authState = .signedOut
        }
    }

    @discardableResult
    public func discoverHosts() async throws -> [ManualHostEntry] {
        var existing = await authClient.loadConsoles()
        if let validTokens = try? await authClient.ensureValidTokens(),
           let cloudConsoles = try? await authClient.fetchCloudConsoles(accessToken: validTokens.accessToken)
        {
            tokens = validTokens
            existing = Self.mergeCloudConsoles(cloudConsoles, into: existing)
        }
        let discovered = await authClient.discoverConsoles()
        for item in discovered where !existing.contains(where: { $0.id == item.id }) {
            existing.append(item)
        }
        try await authClient.saveConsoles(existing)
        await MainActor.run {
            knownHosts = existing
            if let validTokens = tokens {
                authState = .signedIn(accountName: validTokens.onlineID, tier: "\(existing.count) Console(s)")
            }
        }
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
        let accountID = tokens?.accountID ?? ""
        let paired = try await authClient.registerConsole(host: list[idx], pin: pin, accountID: accountID)
        list[idx] = paired
        try await authClient.saveConsoles(list)
        await MainActor.run { knownHosts = list }
    }

    public func setManualAccountID(_ accountID: String) async {
        await authClient.saveManualAccountID(accountID)
    }

    public func removeHost(hostID: String) async {
        var list = await authClient.loadConsoles()
        list.removeAll { $0.id == hostID }
        try? await authClient.saveConsoles(list)
        await authClient.deleteRegisteredConsole(for: hostID)
        await MainActor.run { knownHosts = list }
    }

    public func wakeConsole(address: String, hostID: String? = nil, isPS5: Bool = true) async {
        await authClient.sendWakeupPacket(address: address, hostID: hostID, isPS5: isPS5)
    }

    public func fetchCatalog(query: String?) async throws -> [CatalogItem] {
        var list = await authClient.loadConsoles()
        if let validTokens = try? await authClient.ensureValidTokens(),
           let cloudConsoles = try? await authClient.fetchCloudConsoles(accessToken: validTokens.accessToken)
        {
            tokens = validTokens
            list = Self.mergeCloudConsoles(cloudConsoles, into: list)
            try? await authClient.saveConsoles(list)
            await MainActor.run { knownHosts = list }
        } else {
            let cachedCloud = await authClient.loadCloudConsoles()
            if !cachedCloud.isEmpty {
                list = Self.mergeCloudConsoles(cachedCloud, into: list)
            }
        }

        let items = list.map { console in
            let isPSNCloud = console.hostAddress.hasPrefix("psn://")
            let subtitle: String = if isPSNCloud {
                console.isPaired ? "PSN Internet Remote Play · Ready" : "PSN Account · Enable Remote Play in PS5 Settings"
            } else {
                console.isPaired ? "Paired LAN · \(console.hostAddress)" : "Needs 8-digit PIN Pairing"
            }
            return CatalogItem(
                id: "psremote:\(console.id)",
                providerID: .playStationRemote,
                title: console.name,
                subtitle: subtitle,
                storefront: isPSNCloud ? "PlayStation Network" : "PlayStation LAN",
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
            throw ProviderError.notSignedIn("Sign in to PlayStation Network or add a console first.")
        }

        await stopSession()
        activeVideoSink = videoSink
        activeInputSource = inputSource

        let transport: PlayStationStreamTransport
        if console.hostAddress.hasPrefix("psn://") {
            let duid = String(console.hostAddress.dropFirst("psn://".count))
            let validTokens = try await authClient.ensureValidTokens()
            tokens = validTokens
            let manualAcc = await authClient.loadManualAccountID()
            guard let accountID = PSAccountID(parsing: validTokens.accountID) ?? manualAcc else {
                throw ProviderError.sessionFailed("Invalid PSN account ID. Sign out and sign in again to refresh account info.")
            }
            await MainActor.run {
                sessionState = .allocating(status: "Connecting to \(console.name) over PlayStation Network…")
                StreamAudioCoordinator.shared.configureForStreaming(enableMicrophone: quality.enableMicrophone)
            }
            transport = PlayStationStreamTransport(
                psnConsoleDuid: duid,
                accountID: accountID,
                accessTokenProvider: { [authClient] in
                    try await authClient.ensureValidTokens().accessToken
                },
                quality: quality,
                videoSink: videoSink
            )
        } else {
            guard let registeredConsole = await authClient.loadRegisteredConsole(for: console.id) else {
                throw ProviderError.sessionFailed("Console is not paired yet. Open Manage & Pair Hosts and enter the 8-digit PIN from your PS5.")
            }
            await MainActor.run {
                sessionState = .allocating(status: "Waking & connecting to \(console.name)…")
                StreamAudioCoordinator.shared.configureForStreaming(enableMicrophone: quality.enableMicrophone)
            }
            await authClient.sendWakeupPacket(address: console.hostAddress, hostID: console.id, isPS5: true)
            transport = PlayStationStreamTransport(
                hostAddress: console.hostAddress,
                port: console.port,
                registeredConsole: registeredConsole,
                quality: quality,
                videoSink: videoSink
            )
        }

        streamTransport = transport
        restModeOnDisconnect = quality.controllerProfile.putPlayStationInRestModeOnDisconnect
        await MainActor.run { sessionState = .connecting }
        try await transport.start(
            hapticsHandler: { haptic in
                inputSource.triggerHaptics(haptic)
            },
            disconnectHandler: { [weak self] reason in
                Task { @MainActor [weak self] in
                    self?.sessionState = .failed(reason ?? "Console disconnected.")
                }
            }
        )
        gamepadToken = inputSource.addGamepadHandler { state in
            transport.sendControllerReport(state)
        }
        await MainActor.run { sessionState = .streaming }
    }

    private static func mergeCloudConsoles(_ cloud: [PSNCloudConsole], into existing: [ManualHostEntry]) -> [ManualHostEntry] {
        var result = existing.filter { !$0.hostAddress.hasPrefix("psn://") }
        let cloudEntries = cloud.map { c in
            ManualHostEntry(
                id: "psn-cloud:\(c.duid)",
                providerID: .playStationRemote,
                name: c.name,
                hostAddress: "psn://\(c.duid)",
                port: 0,
                isPaired: c.isRemotePlayEnabled
            )
        }
        result.insert(contentsOf: cloudEntries, at: 0)
        return result
    }

    public func stopSession() async {
        await stopSession(putInRestMode: restModeOnDisconnect)
    }

    public func stopSession(putInRestMode: Bool) async {
        if let token = gamepadToken {
            activeInputSource?.removeGamepadHandler(token)
        }
        gamepadToken = nil
        if let streamTransport {
            if putInRestMode {
                await streamTransport.stopAndEnterRestMode()
            } else {
                streamTransport.stop()
            }
        }
        streamTransport = nil
        restModeOnDisconnect = false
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
        displayName: "PlayStation Plus Cloud",
        shortTag: "PS+ Catalog",
        subtitle: "Browse the PlayStation Plus Premium cloud catalog",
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
    private var restModeOnDisconnect = false

    public override init() {
        super.init()
    }

    public func restoreSession() async {
        if let valid = try? await authClient.ensureValidTokens() {
            tokens = valid
            await MainActor.run {
                authState = .signedIn(accountName: valid.onlineID, tier: "PS Plus Cloud")
            }
        }
    }

    public func signInInteractive(authenticate: @escaping InteractiveAuthCallback) async throws {
        await MainActor.run { authState = .signingIn("Opening PlayStation Network sign-in…") }
        let clientDUID = PSNAuthAndDiscoveryClient.getOrCreateClientDUID()
        guard let url = PSNAuthAndDiscoveryClient.buildAuthorizeURL(clientDUID: clientDUID) else {
            throw ProviderError.sessionFailed("Unable to build PSN authorize URL.")
        }
        do {
            let callbackURL = try await authenticate(url, PSNAuthAndDiscoveryClient.redirectURI)
            guard let comps = URLComponents(url: callbackURL, resolvingAgainstBaseURL: false),
                  let code = comps.queryItems?.first(where: { $0.name == "code" })?.value
            else {
                throw ProviderError.sessionFailed("PSN authorization code missing from callback.")
            }
            let newTokens = try await authClient.exchangeCode(code, clientDUID: clientDUID)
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
        let validTokens = try await authClient.ensureValidTokens()
        tokens = validTokens
        return try await cloudClient.fetchCloudCatalog(accessToken: validTokens.accessToken, query: query)
    }

    public func startSession(
        item: CatalogItem,
        quality: StreamQualityConfig,
        videoSink: any VideoFrameSink,
        inputSource: any InputEventSource
    ) async throws {
        throw ProviderError.unsupportedAction(
            "PS Plus Premium cloud catalog browsing is live, but Sony locks serverless PlayStation Cloud Streaming (Gaikai/Takion) to PS5 and PlayStation Portal hardware attestation — no web player or open iOS/Mac API exists. To stream PlayStation games on this device, pair your PS5/PS4 under Remote Console (PS)."
        )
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
