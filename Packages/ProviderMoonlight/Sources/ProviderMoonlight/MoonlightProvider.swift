import Foundation
import Observation
import PrismCore
import PrismMedia

@Observable
public final class MoonlightProvider: NSObject, HostManagementCapability, @unchecked Sendable {
    public let descriptor = ProviderDescriptor(
        id: .moonlight,
        displayName: "Moonlight & Sunshine",
        shortTag: "Home PC",
        subtitle: "Stream directly from your own home gaming PC",
        sfSymbolName: "moon.stars",
        accentHex: 0x5E5CE6,
        maturity: .ready,
        supportsWebOAuth: false,
        supportsDeviceCodeAuth: false,
        supportsCatalog: true,
        supportsConsoleTargets: true,
        supportsHDR10Bit: true,
        supports120Hz: true,
        maxResolutionLabel: "5K 120Hz HDR"
    )

    @MainActor public private(set) var authState: ProviderAuthState = .signedOut
    @MainActor public private(set) var sessionState: StreamSessionState = .idle
    @MainActor public private(set) var latestMetrics = StreamMetrics()
    @MainActor public private(set) var knownHosts: [ManualHostEntry] = []

    private let hostClient = MoonlightHostClient()
    private var transport: MoonlightStreamTransport?
    private weak var activeInputSource: (any InputEventSource)?
    private weak var activeVideoSink: (any VideoFrameSink)?
    private var inputTokens: (UUID?, UUID?, UUID?) = (nil, nil, nil)

    public override init() {
        super.init()
    }

    public func restoreSession() async {
        let saved = await hostClient.loadHosts()
        await MainActor.run {
            knownHosts = saved
            updateAuthSummary(from: saved)
        }
    }

    public func exportKnownHosts() async -> [ManualHostEntry] {
        await hostClient.loadHosts()
    }

    public func importKnownHosts(_ incoming: [ManualHostEntry]) async throws {
        var merged = await hostClient.loadHosts()
        for host in incoming {
            if let idx = merged.firstIndex(where: { $0.hostAddress == host.hostAddress && $0.port == host.port }) {
                if host.isPaired && !merged[idx].isPaired {
                    merged[idx] = host
                }
            } else {
                merged.append(host)
            }
        }
        try await hostClient.saveHosts(merged)
        await MainActor.run {
            knownHosts = merged
            updateAuthSummary(from: merged)
        }
    }

    public func signInInteractive(authenticate: @escaping InteractiveAuthCallback) async throws {
        throw ProviderError.unsupportedAction("Use Host Pairing or LAN Discovery for Moonlight / Sunshine.")
    }

    public func startDeviceCodeSignIn() async throws -> DeviceCodePromptInfo {
        throw ProviderError.unsupportedAction("Use Host Pairing PIN for Moonlight / Sunshine.")
    }

    public func completeDeviceCodeSignIn(prompt: DeviceCodePromptInfo) async throws {}

    public func signOut() async {
        await stopSession()
        try? await hostClient.saveHosts([])
        await MainActor.run {
            knownHosts = []
            authState = .signedOut
        }
    }

    @discardableResult
    public func discoverHosts() async throws -> [ManualHostEntry] {
        let saved = await hostClient.loadHosts()
        let discovered = await hostClient.discoverBonjourHosts()
        var merged = saved
        for candidate in discovered where !merged.contains(where: { $0.hostAddress == candidate.hostAddress }) {
            merged.append(candidate)
        }
        try await hostClient.saveHosts(merged)
        await MainActor.run {
            knownHosts = merged
            updateAuthSummary(from: merged)
        }
        return merged
    }

    public func addManualHost(name: String?, address: String, port: Int) async throws -> ManualHostEntry {
        let trimmedAddress = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedAddress.isEmpty else {
            throw ProviderError.networkError("Host address cannot be empty.")
        }
        var resolvedPort = port
        var resolvedName = name?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? name! : trimmedAddress
        var paired = false
        var macAddress: String?
        if let info = try? await hostClient.fetchServerInfo(address: trimmedAddress, port: port) {
            if name?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false {
                resolvedName = info.hostname
            }
            resolvedPort = info.externalPort
            paired = info.isPaired
            macAddress = info.macAddress
        }
        let entry = ManualHostEntry(
            id: "moonlight:\(trimmedAddress):\(resolvedPort)",
            providerID: .moonlight,
            name: resolvedName,
            hostAddress: trimmedAddress,
            port: resolvedPort,
            isPaired: paired
        )
        if let macAddress {
            await hostClient.saveMAC(macAddress, for: entry.id)
        }
        var current = await hostClient.loadHosts()
        current.removeAll { $0.id == entry.id }
        current.append(entry)
        try await hostClient.saveHosts(current)
        await MainActor.run {
            knownHosts = current
            updateAuthSummary(from: current)
        }
        return entry
    }

    public func pairHost(hostID: String, pin: String) async throws {
        var hosts = await hostClient.loadHosts()
        guard let index = hosts.firstIndex(where: { $0.id == hostID }) else {
            throw ProviderError.sessionFailed("Moonlight host not found.")
        }
        let paired = try await hostClient.pairHost(hosts[index], pin: pin)
        hosts[index] = paired
        try await hostClient.saveHosts(hosts)
        await MainActor.run {
            knownHosts = hosts
            updateAuthSummary(from: hosts)
        }
    }

    public func removeHost(hostID: String) async {
        var hosts = await hostClient.loadHosts()
        hosts.removeAll { $0.id == hostID }
        try? await hostClient.saveHosts(hosts)
        await MainActor.run {
            knownHosts = hosts
            updateAuthSummary(from: hosts)
        }
    }

    public func wakeHost(hostID: String) async throws {
        try await hostClient.sendWakeOnLAN(hostID: hostID)
    }

    public func fetchCatalog(query: String?) async throws -> [CatalogItem] {
        let hosts = await hostClient.loadHosts()
        guard !hosts.isEmpty else {
            throw ProviderError.notSignedIn("Add or discover a Sunshine / Apollo host first.")
        }
        var items: [CatalogItem] = []
        for host in hosts {
            let apps = try await hostClient.fetchAppList(host: host)
            items.append(contentsOf: apps)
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
        let hostID = item.metadata["hostId"] ?? ""
        let appID = item.metadata["appId"] ?? "0"

        let hosts = await hostClient.loadHosts()
        guard let host = hosts.first(where: { $0.id == hostID }) ?? hosts.first else {
            throw ProviderError.notSignedIn("No Sunshine / Moonlight host selected.")
        }

        await stopSession()
        activeVideoSink = videoSink
        activeInputSource = inputSource

        await MainActor.run {
            sessionState = .allocating(status: "Launching \(item.title) on \(host.name)…")
            StreamAudioCoordinator.shared.configureForStreaming(enableMicrophone: quality.enableMicrophone)
        }

        let launched = try await hostClient.launchSession(host: host, appID: appID, quality: quality)
        await MainActor.run { sessionState = .connecting }

        let stream = MoonlightStreamTransport(
            host: host.hostAddress,
            rtspURL: launched.rtspURL,
            aesKey: launched.aesKey,
            quality: quality,
            videoSink: videoSink
        )
        transport = stream
        try await stream.start()
        attachInputBridge(stream: stream, source: inputSource)
        await MainActor.run { sessionState = .streaming }
    }

    public func stopSession() async {
        if let source = activeInputSource {
            if let g = inputTokens.0 { source.removeGamepadHandler(g) }
            if let m = inputTokens.1 { source.removeMouseHandler(m) }
            if let k = inputTokens.2 { source.removeKeyboardHandler(k) }
        }
        inputTokens = (nil, nil, nil)
        transport?.stop()
        transport = nil
        if let host = await hostClient.loadHosts().first {
            await hostClient.cancelSession(host: host)
        }
        activeVideoSink?.resetVideoSurface()
        await MainActor.run {
            StreamAudioCoordinator.shared.deactivate()
            sessionState = .ended
        }
    }

    private func attachInputBridge(stream: MoonlightStreamTransport, source: any InputEventSource) {
        let g = source.addGamepadHandler { state in
            stream.sendInput(MoonlightInputPacket.encodeGamepad(state))
        }
        let m = source.addMouseHandler { event in
            stream.sendInput(MoonlightInputPacket.encodeMouse(event))
        }
        let k = source.addKeyboardHandler { event in
            stream.sendInput(MoonlightInputPacket.encodeKeyboard(event))
        }
        inputTokens = (g, m, k)
    }

    @MainActor
    private func updateAuthSummary(from hosts: [ManualHostEntry]) {
        if let paired = hosts.first(where: \.isPaired) {
            authState = .signedIn(accountName: paired.name, tier: "\(hosts.count) Host(s)")
        } else if let first = hosts.first {
            authState = .signedIn(accountName: first.name, tier: "Unpaired Host")
        } else {
            authState = .signedOut
        }
    }
}
