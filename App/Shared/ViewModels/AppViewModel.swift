#if !os(tvOS)
import AuthenticationServices
#endif
import Foundation
import Observation
import PrismCore
import PrismMedia
import ProviderBoosteroid
import ProviderGFN
import ProviderLuna
import ProviderMoonlight
import ProviderPlayStation
import ProviderXbox
#if canImport(UIKit)
import UIKit
#endif

public enum AppNavigationTab: Hashable, Sendable {
    case home
    case provider(ProviderID)
    case videoLab
    case settings
}

public enum OnboardingStartStep: Int, Hashable, Sendable {
    case welcome = 0
    case services = 1
    case ready = 2
}

@MainActor
@Observable
public final class AppViewModel {
    public let registry: ProviderRegistry
    public let inputHub: UnifiedInputHub
    public let renderer: PrismMetalRenderer?
    public let tipJar = TipJarStore()
    public let feedbackClient = BuildBetterFeedbackClient(endpoint: AppBrandInfo.feedbackEndpointURL)
    public private(set) var hardwareCapabilities: HardwareVideoCapabilities
    private let awakeAssertion = StreamAwakeAssertion()
    #if os(iOS)
    public let externalDisplay = ExternalDisplayCoordinator()
    public var useExternalDisplayWhenConnected = true {
        didSet {
            UserDefaults.standard.set(useExternalDisplayWhenConnected, forKey: externalDisplayKey)
            if !useExternalDisplayWhenConnected {
                externalDisplay.detach()
            } else if isPresentingStream {
                externalDisplay.attach(renderer: renderer, targetFPS: activeEffectiveQuality.frameRate.rawValue)
            }
        }
    }
    #endif

    public var selectedTab: AppNavigationTab = .home
    public var qualityConfig: StreamQualityConfig {
        didSet {
            saveQualityConfig()
            syncRendererAndInputConfig()
        }
    }
    public private(set) var qualityOverridesByProvider: [ProviderID: StreamQualityConfig] = [:]
    public private(set) var gameProfilesByKey: [String: GameProfileOverride] = [:]

    public private(set) var catalogsByProvider: [ProviderID: [CatalogItem]] = [:]
    public private(set) var favoriteItems: [CatalogItem] = []
    public private(set) var recentItems: [CatalogItem] = []
    public private(set) var lastInterceptedPortalItem: CatalogItem?
    public private(set) var loadingProviders: Set<ProviderID> = []
    public var searchQueries: [ProviderID: String] = [:]
    public var lastErrorMessage: String?

    public var activeDeviceCodePrompt: DeviceCodePromptInfo?
    public var activeWebAuthRequest: PrismWebAuthRequest?
    public var activeHostManagementProviderID: ProviderID?
    public var fullScreenPortalProviderID: ProviderID?
    private var deviceCodeTask: Task<Void, Never>?

    public private(set) var isPresentingStream = false
    public private(set) var isSelfTestActive = false
    public private(set) var activeStreamProviderID: ProviderID?
    public private(set) var activeStreamItem: CatalogItem?
    public private(set) var streamErrorMessage: String?
    public private(set) var liveMetrics = StreamMetrics()
    public var showTelemetryHUD = true
    public var showVirtualGamepad = false

    public private(set) var hasCompletedOnboarding: Bool
    public var isShowingOnboarding = false
    public var onboardingStartStep: OnboardingStartStep = .welcome
    public private(set) var enabledProviderIDs: Set<ProviderID>
    public var isShowingFeedbackSheet = false
    public var feedbackInitialProviderID: ProviderID?
    public var isShowingTVPairingSheet = false
    public var isShowingPhoneToTVSheet = false
    public var activePhoneToTVTarget: TVPairingTarget?
    public var pendingReviewRequestID: UUID?

    private let reviewTracker = ReviewPromptTracker()

    private let qualityDefaultsKey = "prismplay.qualityConfig.v2"
    private let qualityOverridesKey = "prismplay.qualityOverrides.v1"
    private let gameProfilesKey = "prismplay.gameProfiles.v1"
    private let externalDisplayKey = "prismplay.externalDisplay.v1"
    private let favoritesDefaultsKey = "prismplay.favorites.v1"
    private let recentsDefaultsKey = "prismplay.recents.v1"
    private let onboardingCompletedKey = "prismplay.onboarding.completed.v1"
    private let enabledProvidersKey = "prismplay.enabledProviders.v1"
    private let maxRecentItems = 12
    private var streamStartTask: Task<Void, Never>?

    public var visibleProviders: [any StreamingProvider] {
        let filtered = registry.providers.filter { enabledProviderIDs.contains($0.descriptor.id) }
        return filtered.isEmpty ? registry.providers : filtered
    }

    public var visibleFavoriteItems: [CatalogItem] {
        favoriteItems.filter { registry.provider(for: $0.providerID) != nil }
    }

    public var visibleRecentItems: [CatalogItem] {
        recentItems.filter { registry.provider(for: $0.providerID) != nil }
    }

    public static func recommendedQuality(for caps: HardwareVideoCapabilities) -> StreamQualityConfig {
        let defaultBitrateMbps: Int
        let defaultPointerLock: Bool
        #if os(iOS)
        defaultBitrateMbps = 50
        defaultPointerLock = false
        #else
        defaultBitrateMbps = 75
        defaultPointerLock = true
        #endif
        return StreamQualityConfig(
            resolution: .auto,
            frameRate: caps.maxDisplayRefreshRate >= 120 ? .fps120 : .fps60,
            colorMode: .auto,
            codec: .auto,
            chromaSubsampling: .yuv420,
            audioChannels: .stereo,
            maxBitrateMbps: defaultBitrateMbps,
            enableMetalFXUpscaling: caps.supportsMetalFX,
            lowLatencyPacing: true,
            enableHaptics: true,
            enablePointerLock: defaultPointerLock,
            enableMicrophone: false,
            enableVirtualGamepad: false,
            transportPreference: .auto,
            displayNativeWidth: caps.displayPixelWidth,
            displayNativeHeight: caps.displayPixelHeight,
            displaySupportsHDR: caps.supportsHDRDisplay
        )
    }

    public init() {
        let reg = ProviderRegistry()
        reg.register(GFNProvider())
        reg.register(XboxProvider(mode: .xboxCloud))
        reg.register(XboxProvider(mode: .xboxRemote))
        reg.register(BoosteroidProvider())
        reg.register(MoonlightProvider())
        reg.register(PlayStationRemoteProvider())
        reg.register(LunaProvider())
        self.registry = reg
        let allProviderIDs = Set(reg.providers.map(\.descriptor.id))
        let storedOnboarding = UserDefaults.standard.bool(forKey: onboardingCompletedKey)
        self.hasCompletedOnboarding = storedOnboarding
        if let rawIDs = UserDefaults.standard.stringArray(forKey: enabledProvidersKey) {
            let parsed = Set(rawIDs.compactMap(ProviderID.init(rawValue:))).intersection(allProviderIDs)
            self.enabledProviderIDs = parsed.isEmpty ? allProviderIDs : parsed
        } else {
            self.enabledProviderIDs = allProviderIDs
        }
        self.inputHub = UnifiedInputHub()
        self.renderer = PrismMetalRenderer()
        let caps = HardwareVideoCapabilities.detect()
        self.hardwareCapabilities = caps

        if let data = UserDefaults.standard.data(forKey: qualityDefaultsKey),
           var decoded = try? JSONDecoder().decode(StreamQualityConfig.self, from: data)
        {
            decoded.displayNativeWidth = caps.displayPixelWidth
            decoded.displayNativeHeight = caps.displayPixelHeight
            decoded.displaySupportsHDR = caps.supportsHDRDisplay
            self.qualityConfig = decoded
        } else {
            self.qualityConfig = Self.recommendedQuality(for: caps)
        }

        if let ovData = UserDefaults.standard.data(forKey: qualityOverridesKey),
           let ovDecoded = try? JSONDecoder().decode([String: StreamQualityConfig].self, from: ovData)
        {
            var map: [ProviderID: StreamQualityConfig] = [:]
            for (k, var v) in ovDecoded {
                if let pid = ProviderID(rawValue: k) {
                    v.displayNativeWidth = caps.displayPixelWidth
                    v.displayNativeHeight = caps.displayPixelHeight
                    v.displaySupportsHDR = caps.supportsHDRDisplay
                    map[pid] = v
                }
            }
            self.qualityOverridesByProvider = map
        }

        if let gpData = UserDefaults.standard.data(forKey: gameProfilesKey),
           let gpDecoded = try? JSONDecoder().decode([String: GameProfileOverride].self, from: gpData)
        {
            self.gameProfilesByKey = gpDecoded
        }

        #if os(iOS)
        if UserDefaults.standard.object(forKey: externalDisplayKey) != nil {
            self.useExternalDisplayWhenConnected = UserDefaults.standard.bool(forKey: externalDisplayKey)
        }
        #endif

        inputHub.setHapticsEnabled(qualityConfig.enableHaptics)
        inputHub.controllerProfile = qualityConfig.controllerProfile
        renderer?.configure(quality: qualityConfig)
        renderer?.setMetricsHandler { [weak self] metrics in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.liveMetrics = metrics
                if self.isPresentingStream && !self.isSelfTestActive {
                    self.reviewTracker.recordLiveFrameIfNeeded(
                        metrics: metrics,
                        hasError: self.streamErrorMessage != nil
                    )
                }
            }
        }
        if let favData = UserDefaults.standard.data(forKey: favoritesDefaultsKey),
           let favDecoded = try? JSONDecoder().decode([CatalogItem].self, from: favData)
        {
            self.favoriteItems = favDecoded.filter { reg.provider(for: $0.providerID) != nil }
        }
        if let recData = UserDefaults.standard.data(forKey: recentsDefaultsKey),
           let recDecoded = try? JSONDecoder().decode([CatalogItem].self, from: recData)
        {
            self.recentItems = Array(recDecoded.filter { reg.provider(for: $0.providerID) != nil }.prefix(maxRecentItems))
        }

        if self.favoriteItems.isEmpty, let cloudFavs = CloudSyncHelper.shared.pullFavoritesIfAvailable() {
            self.favoriteItems = cloudFavs.filter { reg.provider(for: $0.providerID) != nil }
        }
        if self.recentItems.isEmpty, let cloudRecents = CloudSyncHelper.shared.pullRecentsIfAvailable() {
            self.recentItems = Array(cloudRecents.filter { reg.provider(for: $0.providerID) != nil }.prefix(maxRecentItems))
        }
        if UserDefaults.standard.stringArray(forKey: enabledProvidersKey) == nil,
           let cloudProviders = CloudSyncHelper.shared.pullEnabledProvidersIfAvailable()
        {
            let valid = cloudProviders.intersection(allProviderIDs)
            if !valid.isEmpty {
                self.enabledProviderIDs = valid
            }
        }
    }

    public func recordRecent(_ item: CatalogItem) {
        recentItems.removeAll { $0.id == item.id && $0.providerID == item.providerID }
        recentItems.insert(item, at: 0)
        if recentItems.count > maxRecentItems {
            recentItems = Array(recentItems.prefix(maxRecentItems))
        }
        saveRecents()
    }

    public func removeRecent(_ item: CatalogItem) {
        recentItems.removeAll { $0.id == item.id && $0.providerID == item.providerID }
        saveRecents()
    }

    public func clearRecents() {
        recentItems = []
        UserDefaults.standard.removeObject(forKey: recentsDefaultsKey)
    }

    private func saveRecents() {
        if let encoded = try? JSONEncoder().encode(recentItems) {
            UserDefaults.standard.set(encoded, forKey: recentsDefaultsKey)
        }
        CloudSyncHelper.shared.pushRecents(recentItems)
    }

    public func isFavorite(_ item: CatalogItem) -> Bool {
        favoriteItems.contains(where: { $0.id == item.id && $0.providerID == item.providerID })
    }

    public func toggleFavorite(_ item: CatalogItem) {
        if let idx = favoriteItems.firstIndex(where: { $0.id == item.id && $0.providerID == item.providerID }) {
            favoriteItems.remove(at: idx)
        } else {
            favoriteItems.insert(item, at: 0)
        }
        if let encoded = try? JSONEncoder().encode(favoriteItems) {
            UserDefaults.standard.set(encoded, forKey: favoritesDefaultsKey)
        }
        CloudSyncHelper.shared.pushFavorites(favoriteItems)
    }

    public func favorites(for providerID: ProviderID) -> [CatalogItem] {
        favoriteItems.filter { $0.providerID == providerID }
    }

    public func adoptWebPortalToken(providerID: ProviderID, jwt: String) async {
        if providerID == .geforceNow {
            await gfnProvider?.adoptWebPortalToken(jwt)
            if gfnProvider?.authState.isSignedIn == true {
                Task { await self.refreshCatalog(for: .geforceNow) }
            }
        }
    }

    public func launchFromWebPortal(providerID: ProviderID, appId: String, title: String) async {
        let item = CatalogItem(
            id: appId,
            providerID: providerID,
            title: title,
            subtitle: "Launched from Web Portal",
            supportsHDR: true,
            supports120Hz: true,
            metadata: ["launchAppId": appId]
        )
        lastInterceptedPortalItem = item
        await startStream(providerID: providerID, item: item)
    }

    public var gfnProvider: GFNProvider? {
        registry.provider(for: .geforceNow) as? GFNProvider
    }

    public func bootstrap() async {
        tipJar.start()
        hardwareCapabilities = HardwareVideoCapabilities.detect()
        qualityConfig.displayNativeWidth = hardwareCapabilities.displayPixelWidth
        qualityConfig.displayNativeHeight = hardwareCapabilities.displayPixelHeight
        qualityConfig.displaySupportsHDR = hardwareCapabilities.supportsHDRDisplay
        #if DEBUG
        if !ProcessInfo.processInfo.arguments.contains("-qa-capture") {
            await registry.restoreAllSessions()
            if gfnProvider?.authState.isSignedIn == true {
                Task { await self.refreshCatalog(for: .geforceNow) }
            }
            let client = feedbackClient
            Task {
                _ = await client.flushPendingQueue()
            }
        }
        #else
        await registry.restoreAllSessions()
        if gfnProvider?.authState.isSignedIn == true {
            Task { await self.refreshCatalog(for: .geforceNow) }
        }
        let client = feedbackClient
        Task {
            _ = await client.flushPendingQueue()
        }
        #endif

        if !hasCompletedOnboarding {
            let hasExistingActivity = !favoriteItems.isEmpty
                || !recentItems.isEmpty
                || registry.providers.contains { provider in
                    provider.authState.isSignedIn
                        || ((provider as? any HostManagementCapability)?.knownHosts.contains(where: \.isPaired) ?? false)
                }
            if hasExistingActivity {
                hasCompletedOnboarding = true
                UserDefaults.standard.set(true, forKey: onboardingCompletedKey)
            } else {
                let hasNonOnboardingQA: Bool
                #if DEBUG
                hasNonOnboardingQA = ProcessInfo.processInfo.arguments.contains("-qa-screen")
                #else
                hasNonOnboardingQA = false
                #endif
                if !hasNonOnboardingQA {
                    onboardingStartStep = .welcome
                    isShowingOnboarding = true
                }
            }
        }
    }

    public func isProviderEnabled(_ id: ProviderID) -> Bool {
        enabledProviderIDs.contains(id)
    }

    public func setEnabledProviders(_ ids: Set<ProviderID>) {
        let allProviderIDs = Set(registry.providers.map(\.descriptor.id))
        let valid = ids.intersection(allProviderIDs)
        let resolved = valid.isEmpty ? allProviderIDs : valid
        enabledProviderIDs = resolved
        if valid.isEmpty {
            UserDefaults.standard.removeObject(forKey: enabledProvidersKey)
        } else {
            UserDefaults.standard.set(resolved.map(\.rawValue).sorted(), forKey: enabledProvidersKey)
        }
        CloudSyncHelper.shared.pushEnabledProviders(resolved)
    }

    public func handleIncomingURL(_ url: URL) {
        if let target = TVPairingTarget.parseDeepLink(url) {
            activePhoneToTVTarget = target
            #if !os(tvOS)
            isShowingPhoneToTVSheet = true
            #endif
        }
    }

    public func exportCompanionPayload(
        includeGFN: Bool,
        includeXbox: Bool,
        includePlayStation: Bool,
        includeMoonlight: Bool,
        includeFavoritesAndSettings: Bool
    ) async -> TVCompanionTransferPayload {
        let gfnTokens = includeGFN ? await gfnProvider?.exportSavedSession() : nil
        let xboxAccount = includeXbox ? await (registry.provider(for: .xboxCloud) as? XboxProvider)?.exportSavedAccount() : nil
        let psnSnapshot = includePlayStation ? await (registry.provider(for: .playStationRemote) as? PlayStationRemoteProvider)?.exportCompanionSnapshot() : nil
        let moonlightHosts = includeMoonlight ? await (registry.provider(for: .moonlight) as? MoonlightProvider)?.exportKnownHosts() : nil

        let devName: String
        #if os(macOS)
        devName = Host.current().localizedName ?? "Mac"
        #elseif canImport(UIKit)
        devName = UIDevice.current.name
        #else
        devName = "Apple Companion"
        #endif

        return TVCompanionTransferPayload(
            senderName: devName,
            gfnTokens: gfnTokens,
            xboxAccount: xboxAccount,
            psnSnapshot: psnSnapshot,
            moonlightHosts: moonlightHosts,
            favorites: includeFavoritesAndSettings ? favoriteItems : nil,
            enabledProviderIDs: includeFavoritesAndSettings ? enabledProviderIDs.map(\.rawValue) : nil,
            qualityConfig: includeFavoritesAndSettings ? qualityConfig : nil
        )
    }

    public func applyCompanionPayload(_ payload: TVCompanionTransferPayload) async throws -> String {
        var imported: [String] = []

        if let gfnTokens = payload.gfnTokens, let gfn = gfnProvider {
            try await gfn.importSavedSession(gfnTokens)
            imported.append("GeForce NOW")
            Task { await self.refreshCatalog(for: .geforceNow) }
        } else if let jwt = payload.gfnPortalJWT?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !jwt.isEmpty,
                  let gfn = gfnProvider
        {
            await gfn.adoptWebPortalToken(jwt)
            if gfn.authState.isSignedIn {
                imported.append("GeForce NOW")
                Task { await self.refreshCatalog(for: .geforceNow) }
            }
        }

        if let xboxAccount = payload.xboxAccount {
            for pid in [ProviderID.xboxCloud, .xboxRemote] {
                if let xbox = registry.provider(for: pid) as? XboxProvider {
                    try await xbox.importSavedAccount(xboxAccount)
                    Task { await self.refreshCatalog(for: pid) }
                }
            }
            imported.append("Xbox")
        }

        if let psn = payload.psnSnapshot,
           let ps = registry.provider(for: .playStationRemote) as? PlayStationRemoteProvider
        {
            try await ps.importCompanionSnapshot(psn)
            imported.append("PlayStation")
            Task { await self.refreshCatalog(for: .playStationRemote) }
        }

        if let psnRedirect = payload.psnRedirectURL?.trimmingCharacters(in: .whitespacesAndNewlines),
           !psnRedirect.isEmpty,
           let duid = payload.psnClientDUID,
           let ps = registry.provider(for: .playStationRemote) as? PlayStationRemoteProvider
        {
            try await ps.completeSignInFromRedirectURL(psnRedirect, clientDUID: duid)
            imported.append("PlayStation PSN")
            Task { await self.refreshCatalog(for: .playStationRemote) }
        }

        if let mlHosts = payload.moonlightHosts,
           !mlHosts.isEmpty,
           let ml = registry.provider(for: .moonlight) as? MoonlightProvider
        {
            try await ml.importKnownHosts(mlHosts)
            imported.append("Moonlight")
            Task { await self.refreshCatalog(for: .moonlight) }
        }

        if let favs = payload.favorites, !favs.isEmpty {
            var added = 0
            for item in favs where !favoriteItems.contains(where: { $0.id == item.id && $0.providerID == item.providerID }) {
                favoriteItems.append(item)
                added += 1
            }
            if added > 0 {
                if let encoded = try? JSONEncoder().encode(favoriteItems) {
                    UserDefaults.standard.set(encoded, forKey: favoritesDefaultsKey)
                }
                CloudSyncHelper.shared.pushFavorites(favoriteItems)
                imported.append("\(added) Favorites")
            }
        }

        if let enabledRaw = payload.enabledProviderIDs, !enabledRaw.isEmpty {
            setEnabledProviders(Set(enabledRaw.compactMap(ProviderID.init(rawValue:))))
        }

        if var incomingQuality = payload.qualityConfig {
            incomingQuality.displayNativeWidth = hardwareCapabilities.displayPixelWidth
            incomingQuality.displayNativeHeight = hardwareCapabilities.displayPixelHeight
            incomingQuality.displaySupportsHDR = hardwareCapabilities.supportsHDRDisplay
            qualityConfig = incomingQuality
        }

        if !hasCompletedOnboarding && !imported.isEmpty {
            hasCompletedOnboarding = true
            UserDefaults.standard.set(true, forKey: onboardingCompletedKey)
            isShowingOnboarding = false
        }

        guard !imported.isEmpty else {
            return "Connected cleanly (no new accounts selected)."
        }
        return "Synced \(imported.joined(separator: ", "))"
    }

    public func presentOnboarding(startingAt step: OnboardingStartStep = .welcome) {
        onboardingStartStep = step
        isShowingOnboarding = true
    }

    public func completeOnboarding(selectedProviders: Set<ProviderID>, launchSelfTest: Bool = false) {
        setEnabledProviders(selectedProviders)
        hasCompletedOnboarding = true
        UserDefaults.standard.set(true, forKey: onboardingCompletedKey)
        isShowingOnboarding = false
        if launchSelfTest {
            startSelfTest()
        }
    }

    public func skipOnboarding() {
        hasCompletedOnboarding = true
        UserDefaults.standard.set(true, forKey: onboardingCompletedKey)
        isShowingOnboarding = false
    }

    public func presentFeedbackSheet(providerID: ProviderID? = nil) {
        if let providerID {
            feedbackInitialProviderID = providerID
        } else if let activeStreamProviderID {
            feedbackInitialProviderID = activeStreamProviderID
        } else if case let .provider(selectedID) = selectedTab {
            feedbackInitialProviderID = selectedID
        } else {
            feedbackInitialProviderID = nil
        }
        isShowingFeedbackSheet = true
    }

    public func currentFeedbackDiagnostics() -> FeedbackDiagnostics {
        let platform: String
        #if os(macOS)
        platform = "macOS"
        #elseif os(visionOS)
        platform = "visionOS"
        #elseif canImport(UIKit)
        platform = UIDevice.current.userInterfaceIdiom == .pad ? "iPadOS" : "iOS"
        #else
        platform = "Apple"
        #endif

        let os = ProcessInfo.processInfo.operatingSystemVersion
        let osVersion = "\(platform) \(os.majorVersion).\(os.minorVersion).\(os.patchVersion)"
        let qualitySummary = "\(qualityConfig.effectiveResolutionSummary) · \(qualityConfig.frameRate.displayName) · \(qualityConfig.codec.displayName)"

        return FeedbackDiagnostics(
            appVersion: AppBrandInfo.versionDisplay,
            platform: platform,
            osVersion: osVersion,
            qualitySummary: qualitySummary
        )
    }

    public func resetQualityToRecommended() {
        hardwareCapabilities = HardwareVideoCapabilities.detect()
        qualityConfig = Self.recommendedQuality(for: hardwareCapabilities)
    }

    public func updateDisplaySize(points: CGSize, scale: CGFloat) {
        guard points.width > 0, points.height > 0, scale > 0 else { return }
        let pxW = Int((points.width * scale).rounded())
        let pxH = Int((points.height * scale).rounded())
        let longSide = max(pxW, pxH)
        let shortSide = min(pxW, pxH)
        if qualityConfig.displayNativeWidth != longSide || qualityConfig.displayNativeHeight != shortSide {
            qualityConfig.displayNativeWidth = longSide
            qualityConfig.displayNativeHeight = shortSide
        }
    }

    public func signInWeb(for providerID: ProviderID) async {
        #if os(tvOS)
        lastErrorMessage = "Web OAuth sign-in is not available on Apple TV. Use Code / QR Sign-In or Host Pairing instead."
        #else
        guard let provider = registry.provider(for: providerID) else { return }
        lastErrorMessage = nil
        do {
            let title = provider.descriptor.displayName
            try await provider.signInInteractive { [weak self] url, callbackScheme in
                guard let self else { throw CancellationError() }
                let lower = callbackScheme.lowercased()
                if lower.hasPrefix("https://") || lower.hasPrefix("http://") || lower == "http" || lower == "localhost" {
                    return try await self.runInAppWebAuthSheet(
                        title: "Sign In to \(title)",
                        url: url,
                        callbackScheme: callbackScheme
                    )
                }
                return try await Self.runWebAuthSession(url: url, callbackScheme: callbackScheme)
            }
            await refreshCatalog(for: providerID)
        } catch {
            activeWebAuthRequest = nil
            if !Self.isUserCancellation(error) {
                lastErrorMessage = error.localizedDescription
            }
        }
        #endif
    }

    #if !os(tvOS)
    private func runInAppWebAuthSheet(
        title: String,
        url: URL,
        callbackScheme: String
    ) async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            var settled = false
            activeWebAuthRequest = PrismWebAuthRequest(
                title: title,
                url: url,
                callbackScheme: callbackScheme
            ) { [weak self] result in
                guard !settled else { return }
                settled = true
                self?.activeWebAuthRequest = nil
                continuation.resume(with: result)
            }
        }
    }

    private static func isUserCancellation(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        let nsError = error as NSError
        return nsError.domain == ASWebAuthenticationSessionError.errorDomain
            && nsError.code == ASWebAuthenticationSessionError.canceledLogin.rawValue
    }
    #endif

    public func startDeviceCodeSignIn(for providerID: ProviderID) async {
        guard let provider = registry.provider(for: providerID) else { return }
        lastErrorMessage = nil
        deviceCodeTask?.cancel()
        do {
            let prompt = try await provider.startDeviceCodeSignIn()
            activeDeviceCodePrompt = prompt
            deviceCodeTask = Task { [weak self] in
                guard let self else { return }
                do {
                    try await provider.completeDeviceCodeSignIn(prompt: prompt)
                    await MainActor.run {
                        self.activeDeviceCodePrompt = nil
                    }
                    await self.refreshCatalog(for: providerID)
                } catch is CancellationError {
                    // Cancelled by user
                } catch {
                    await MainActor.run {
                        self.activeDeviceCodePrompt = nil
                        self.lastErrorMessage = error.localizedDescription
                    }
                }
            }
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    public func cancelDeviceCodeSignIn() {
        deviceCodeTask?.cancel()
        deviceCodeTask = nil
        activeDeviceCodePrompt = nil
    }

    public func signOut(for providerID: ProviderID) async {
        guard let provider = registry.provider(for: providerID) else { return }
        await provider.signOut()
        catalogsByProvider[providerID] = []
    }

    public func discoverHosts(for providerID: ProviderID) async {
        guard let provider = registry.provider(for: providerID) as? any HostManagementCapability else { return }
        lastErrorMessage = nil
        do {
            _ = try await provider.discoverHosts()
            await refreshCatalog(for: providerID)
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    public func addManualHost(for providerID: ProviderID, name: String?, address: String, port: Int) async {
        guard let provider = registry.provider(for: providerID) as? any HostManagementCapability else { return }
        lastErrorMessage = nil
        do {
            _ = try await provider.addManualHost(name: name, address: address, port: port)
            await refreshCatalog(for: providerID)
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    public func pairHost(for providerID: ProviderID, hostID: String, pin: String, accountIDOverride: String? = nil) async {
        guard let provider = registry.provider(for: providerID) as? any HostManagementCapability else { return }
        lastErrorMessage = nil
        do {
            if let psRemote = provider as? PlayStationRemoteProvider,
               let accountIDOverride,
               !accountIDOverride.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            {
                await psRemote.setManualAccountID(accountIDOverride)
            }
            try await provider.pairHost(hostID: hostID, pin: pin)
            await refreshCatalog(for: providerID)
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    public func removeHost(for providerID: ProviderID, hostID: String) async {
        guard let provider = registry.provider(for: providerID) as? any HostManagementCapability else { return }
        await provider.removeHost(hostID: hostID)
        await refreshCatalog(for: providerID)
    }

    public func wakeHost(for providerID: ProviderID, host: ManualHostEntry) async {
        lastErrorMessage = nil
        do {
            if let moonlight = registry.provider(for: providerID) as? MoonlightProvider {
                try await moonlight.wakeHost(hostID: host.id)
            } else if let psRemote = registry.provider(for: providerID) as? PlayStationRemoteProvider {
                await psRemote.wakeConsole(address: host.hostAddress, hostID: host.id)
            }
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    public func refreshCatalog(for providerID: ProviderID) async {
        guard let provider = registry.provider(for: providerID) else { return }
        lastErrorMessage = nil
        loadingProviders.insert(providerID)
        defer { loadingProviders.remove(providerID) }
        do {
            let isUnfiltered = (searchQueries[providerID] ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .isEmpty
            let items = try await provider.fetchCatalog(query: searchQueries[providerID])
            catalogsByProvider[providerID] = items
            if isUnfiltered {
                mergeRemoteRecentsIfAvailable(providerID: providerID, items: items)
            }
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    private func mergeRemoteRecentsIfAvailable(providerID: ProviderID, items: [CatalogItem]) {
        guard !items.isEmpty else { return }
        var updated = recentItems
        var changed = false

        let matchingCatalogItem: (CatalogItem) -> CatalogItem? = { existing in
            items.first { candidate in
                candidate.id == existing.id
                    || candidate.metadata["launchAppId"] == existing.id
                    || existing.metadata["launchAppId"] == candidate.id
            }
        }

        for index in updated.indices where updated[index].providerID == providerID {
            let existing = updated[index]
            guard let matched = matchingCatalogItem(existing) else { continue }
            var mergedMetadata = existing.metadata
            for (k, v) in matched.metadata where mergedMetadata[k] == nil {
                mergedMetadata[k] = v
            }
            let nextArtwork = existing.artworkURL ?? matched.artworkURL
            let nextStorefront = existing.storefront ?? matched.storefront
            let nextSubtitle = existing.subtitle == "Launched from Web Portal" ? matched.subtitle : existing.subtitle
            if nextArtwork != existing.artworkURL
                || nextStorefront != existing.storefront
                || nextSubtitle != existing.subtitle
                || mergedMetadata != existing.metadata
            {
                updated[index] = CatalogItem(
                    id: existing.id,
                    providerID: existing.providerID,
                    title: existing.title,
                    subtitle: nextSubtitle,
                    artworkURL: nextArtwork,
                    storefront: nextStorefront,
                    isConsoleTarget: existing.isConsoleTarget,
                    supportsHDR: existing.supportsHDR,
                    supports120Hz: existing.supports120Hz,
                    metadata: mergedMetadata
                )
                changed = true
            }
        }

        let remotePlayed = items
            .filter { !($0.metadata["gfnLastPlayedDate"] ?? "").isEmpty }
            .sorted {
                ($0.metadata["gfnLastPlayedDate"] ?? "") > ($1.metadata["gfnLastPlayedDate"] ?? "")
            }

        for candidate in remotePlayed {
            if updated.count >= maxRecentItems { break }
            let alreadyPresent = updated.contains { existing in
                existing.providerID == providerID && (
                    existing.id == candidate.id
                        || existing.id == candidate.metadata["launchAppId"]
                        || existing.metadata["launchAppId"] == candidate.id
                )
            }
            if !alreadyPresent {
                updated.append(candidate)
                changed = true
            }
        }

        if updated.count > maxRecentItems {
            updated = Array(updated.prefix(maxRecentItems))
            changed = true
        }

        if changed {
            recentItems = updated
            saveRecents()
        }
    }

    public static func gameProfileKey(for item: CatalogItem) -> String {
        "\(item.providerID.rawValue):\(item.id)"
    }

    public func gameProfile(for item: CatalogItem) -> GameProfileOverride? {
        gameProfilesByKey[Self.gameProfileKey(for: item)]
    }

    public func setGameProfile(_ profile: GameProfileOverride?, for item: CatalogItem) {
        let key = Self.gameProfileKey(for: item)
        if let profile {
            gameProfilesByKey[key] = profile
        } else {
            gameProfilesByKey.removeValue(forKey: key)
        }
        if let encoded = try? JSONEncoder().encode(gameProfilesByKey) {
            UserDefaults.standard.set(encoded, forKey: gameProfilesKey)
        }
    }

    public func exportSyncBundleJSON() -> String {
        let allHosts = registry.providers.compactMap { $0 as? any HostManagementCapability }
            .flatMap(\.knownHosts)
        let bundle = PrismSyncBundle(
            version: 1,
            exportedAt: ISO8601DateFormatter().string(from: Date()),
            quality: qualityConfig,
            favorites: favoriteItems,
            hosts: allHosts,
            gameProfiles: gameProfilesByKey
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(bundle),
              let text = String(data: data, encoding: .utf8)
        else { return "{}" }
        return text
    }

    public func importSyncBundleJSON(_ raw: String) -> Result<Int, Error> {
        do {
            guard let data = raw.data(using: .utf8) else {
                return .failure(NSError(domain: "PrismPlay", code: 1, userInfo: [NSLocalizedDescriptionKey: "Invalid UTF-8 text"]))
            }
            let bundle = try JSONDecoder().decode(PrismSyncBundle.self, from: data)
            var nextQuality = bundle.quality
            nextQuality.displayNativeWidth = qualityConfig.displayNativeWidth
            nextQuality.displayNativeHeight = qualityConfig.displayNativeHeight
            nextQuality.displaySupportsHDR = qualityConfig.displaySupportsHDR
            qualityConfig = nextQuality

            var addedCount = 0
            for fav in bundle.favorites where !isFavorite(fav) {
                favoriteItems.append(fav)
                addedCount += 1
            }
            if let encodedFavs = try? JSONEncoder().encode(favoriteItems) {
                UserDefaults.standard.set(encodedFavs, forKey: favoritesDefaultsKey)
            }
            CloudSyncHelper.shared.pushFavorites(favoriteItems)

            for (k, v) in bundle.gameProfiles {
                gameProfilesByKey[k] = v
            }
            if let encodedProfiles = try? JSONEncoder().encode(gameProfilesByKey) {
                UserDefaults.standard.set(encodedProfiles, forKey: gameProfilesKey)
            }
            return .success(addedCount)
        } catch {
            return .failure(error)
        }
    }

    public var activeEffectiveQuality: StreamQualityConfig {
        let base = effectiveQuality(for: activeStreamProviderID)
        if let item = activeStreamItem, let ov = gameProfilesByKey[Self.gameProfileKey(for: item)] {
            return base.applying(ov)
        }
        return base
    }

    public func effectiveQuality(for providerID: ProviderID?) -> StreamQualityConfig {
        if let providerID, var custom = qualityOverridesByProvider[providerID] {
            custom.displayNativeWidth = qualityConfig.displayNativeWidth
            custom.displayNativeHeight = qualityConfig.displayNativeHeight
            custom.displaySupportsHDR = qualityConfig.displaySupportsHDR
            return custom
        }
        return qualityConfig
    }

    public func setQualityOverride(_ overrideConfig: StreamQualityConfig?, for providerID: ProviderID) {
        if var overrideConfig {
            overrideConfig.displayNativeWidth = qualityConfig.displayNativeWidth
            overrideConfig.displayNativeHeight = qualityConfig.displayNativeHeight
            overrideConfig.displaySupportsHDR = qualityConfig.displaySupportsHDR
            qualityOverridesByProvider[providerID] = overrideConfig
        } else {
            qualityOverridesByProvider.removeValue(forKey: providerID)
        }
        saveQualityOverrides()
        syncRendererAndInputConfig()
    }

    public func cycleActiveScalingMode() {
        if let pid = activeStreamProviderID, var overrideConfig = qualityOverridesByProvider[pid] {
            overrideConfig.scalingMode = overrideConfig.scalingMode.next
            setQualityOverride(overrideConfig, for: pid)
        } else {
            qualityConfig.scalingMode = qualityConfig.scalingMode.next
        }
    }

    public func updateActiveVisionSpatial(_ mutate: (inout VisionSpatialConfig) -> Void) {
        if let pid = activeStreamProviderID, var overrideConfig = qualityOverridesByProvider[pid] {
            mutate(&overrideConfig.visionSpatial)
            setQualityOverride(overrideConfig, for: pid)
        } else {
            var copy = qualityConfig
            mutate(&copy.visionSpatial)
            qualityConfig = copy
        }
    }

    public func toggleStreamMicrophone() {
        let nextEnabled: Bool
        if let pid = activeStreamProviderID, var overrideConfig = qualityOverridesByProvider[pid] {
            overrideConfig.enableMicrophone.toggle()
            nextEnabled = overrideConfig.enableMicrophone
            setQualityOverride(overrideConfig, for: pid)
        } else {
            qualityConfig.enableMicrophone.toggle()
            nextEnabled = qualityConfig.enableMicrophone
        }
        StreamAudioCoordinator.shared.configureForStreaming(enableMicrophone: nextEnabled)
    }

    public func startStream(providerID: ProviderID, item: CatalogItem) async {
        streamStartTask?.cancel()
        streamStartTask = nil
        lastErrorMessage = nil
        streamErrorMessage = nil
        activeStreamProviderID = providerID
        activeStreamItem = item
        isSelfTestActive = false
        reviewTracker.beginSession(isSelfTest: false)
        recordRecent(item)

        let sessionQuality = effectiveQuality(for: providerID)
            .applying(gameProfilesByKey[Self.gameProfileKey(for: item)])

        guard let renderer else {
            streamErrorMessage = "Metal rendering device unavailable on this platform."
            isPresentingStream = true
            return
        }

        awakeAssertion.acquire()
        renderer.setSelfTestEnabled(false)
        renderer.configure(quality: sessionQuality)
        inputHub.setHapticsEnabled(sessionQuality.enableHaptics)
        inputHub.controllerProfile = sessionQuality.controllerProfile
        isPresentingStream = true
        showVirtualGamepad = sessionQuality.enableVirtualGamepad
        #if !os(macOS)
        if sessionQuality.enablePointerLock {
            inputHub.setPointerLocked(true)
        }
        #endif
        #if os(iOS)
        if useExternalDisplayWhenConnected {
            externalDisplay.attach(renderer: renderer, targetFPS: sessionQuality.frameRate.rawValue)
        }
        #endif

        let task = Task { [weak self] in
            guard let self else { return }
            do {
                try await self.registry.startSession(
                    providerID: providerID,
                    item: item,
                    quality: sessionQuality,
                    videoSink: renderer,
                    inputSource: self.inputHub
                )
            } catch is CancellationError {
                // Cancelled intentionally by user or newer launch
            } catch {
                self.streamErrorMessage = error.localizedDescription
            }
        }
        streamStartTask = task
        await task.value
    }

    public func retryActiveStream() async {
        guard let providerID = activeStreamProviderID,
              let item = activeStreamItem
        else { return }
        await startStream(providerID: providerID, item: item)
    }

    public func retryActiveStreamSafeProfile() async {
        if let pid = activeStreamProviderID {
            var safe = effectiveQuality(for: pid)
            safe.resolution = .p1080
            safe.frameRate = .fps60
            safe.colorMode = .sdr8Bit
            safe.transportPreference = .webrtc
            if qualityOverridesByProvider[pid] != nil {
                setQualityOverride(safe, for: pid)
            } else {
                qualityConfig = safe
            }
        } else {
            qualityConfig.resolution = .p1080
            qualityConfig.frameRate = .fps60
            qualityConfig.colorMode = .sdr8Bit
            qualityConfig.transportPreference = .webrtc
        }
        await retryActiveStream()
    }

    public func startSelfTest() {
        streamStartTask?.cancel()
        streamStartTask = nil
        streamErrorMessage = nil
        activeStreamProviderID = nil
        activeStreamItem = nil
        guard let renderer else {
            lastErrorMessage = "Metal rendering device unavailable."
            return
        }
        awakeAssertion.acquire()
        lastErrorMessage = nil
        isSelfTestActive = true
        reviewTracker.beginSession(isSelfTest: true)
        renderer.configure(quality: qualityConfig)
        renderer.setSelfTestEnabled(true)
        isPresentingStream = true
        #if os(iOS)
        if useExternalDisplayWhenConnected {
            externalDisplay.attach(renderer: renderer, targetFPS: qualityConfig.frameRate.rawValue)
        }
        #endif
    }

    public func stopActiveStream(putPlayStationInRestMode: Bool = false) async {
        let hadStreamError = (streamErrorMessage != nil)
        streamStartTask?.cancel()
        streamStartTask = nil
        inputHub.setPointerLocked(false)
        awakeAssertion.release()
        #if os(iOS)
        externalDisplay.detach()
        #endif
        if isSelfTestActive {
            renderer?.setSelfTestEnabled(false)
            isSelfTestActive = false
        }
        if putPlayStationInRestMode,
           let psRemote = registry.activeProvider as? PlayStationRemoteProvider
        {
            await psRemote.stopSession(putInRestMode: true)
        }
        await registry.stopActiveSession()
        streamErrorMessage = nil
        activeStreamProviderID = nil
        activeStreamItem = nil
        isPresentingStream = false
        showVirtualGamepad = false
        let shouldPromptForReview = reviewTracker.endSession(hadError: hadStreamError)
        #if !os(tvOS)
        if shouldPromptForReview, pendingReviewRequestID == nil {
            pendingReviewRequestID = UUID()
        }
        #else
        _ = shouldPromptForReview
        #endif
    }

    public func consumePendingReviewRequest() -> Bool {
        guard pendingReviewRequestID != nil,
              !isPresentingStream,
              lastErrorMessage == nil
        else { return false }
        pendingReviewRequestID = nil
        reviewTracker.markPrompted()
        return true
    }

    public func triggerHapticTest() {
        inputHub.triggerHaptics(
            HapticCommand(
                controllerIndex: 0,
                leftMotor: 0.75,
                rightMotor: 0.55,
                leftTrigger: 0.4,
                rightTrigger: 0.4,
                durationSeconds: 0.25
            )
        )
    }

    private func syncRendererAndInputConfig() {
        let activeQuality = activeEffectiveQuality
        renderer?.configure(quality: activeQuality)
        inputHub.setHapticsEnabled(activeQuality.enableHaptics)
        inputHub.controllerProfile = activeQuality.controllerProfile
    }

    private func saveQualityConfig() {
        if let data = try? JSONEncoder().encode(qualityConfig) {
            UserDefaults.standard.set(data, forKey: qualityDefaultsKey)
        }
    }

    private func saveQualityOverrides() {
        let raw = Dictionary(uniqueKeysWithValues: qualityOverridesByProvider.map { ($0.key.rawValue, $0.value) })
        if let data = try? JSONEncoder().encode(raw) {
            UserDefaults.standard.set(data, forKey: qualityOverridesKey)
        }
    }

    #if !os(tvOS)
    private static func runWebAuthSession(url: URL, callbackScheme: String) async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            let session = ASWebAuthenticationSession(
                url: url,
                callbackURLScheme: callbackScheme
            ) { callbackURL, error in
                if let callbackURL {
                    continuation.resume(returning: callbackURL)
                } else {
                    continuation.resume(throwing: error ?? ProviderError.sessionFailed("Authentication cancelled."))
                }
            }
            session.presentationContextProvider = PlatformAuthAnchor.shared
            session.prefersEphemeralWebBrowserSession = false
            session.start()
        }
    }
    #endif
}
