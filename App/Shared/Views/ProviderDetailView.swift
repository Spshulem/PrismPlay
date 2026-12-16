import PrismCore
import ProviderGFN
import SwiftUI

public enum ProviderViewMode: String, CaseIterable, Identifiable {
    case webPortal
    case nativeLibrary
    case favorites

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .webPortal: "Web Portal"
        case .nativeLibrary: "Native Library"
        case .favorites: "Favorites"
        }
    }
}

public struct ProviderDetailView: View {
    @Bindable var model: AppViewModel
    public let providerID: ProviderID
    @State private var displayMode: ProviderViewMode = .nativeLibrary
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    #endif

    public init(model: AppViewModel, providerID: ProviderID) {
        self.model = model
        self.providerID = providerID
    }

    public var body: some View {
        if let provider = model.registry.provider(for: providerID) {
            baseView(provider)
                .navigationTitle(provider.descriptor.displayName)
                .task(id: providerID) {
                    if Self.isWebPortalOnly(provider) {
                        displayMode = .webPortal
                    } else {
                        displayMode = Self.loadSavedMode(for: providerID)
                    }
                    if ProviderWebPortalConfig.url(for: providerID) == nil && displayMode == .webPortal {
                        displayMode = .nativeLibrary
                    }
                    let hasHosts = (provider as? any HostManagementCapability)?.knownHosts.isEmpty == false
                    if (provider.authState.isSignedIn || hasHosts),
                       provider.descriptor.supportsCatalog,
                       (model.catalogsByProvider[providerID] ?? []).isEmpty
                    {
                        await model.refreshCatalog(for: providerID)
                    }
                }
                .onChange(of: displayMode) { _, newMode in
                    if Self.isWebPortalOnly(provider), newMode != .webPortal {
                        displayMode = .webPortal
                        return
                    }
                    Self.saveMode(newMode, for: providerID)
                    if newMode != .webPortal && model.fullScreenPortalProviderID == providerID {
                        model.fullScreenPortalProviderID = nil
                    }
                }
        } else {
            ContentUnavailableView("Provider Unavailable", systemImage: "exclamationmark.triangle")
        }
    }

    private static func isWebPortalOnly(_ provider: any StreamingProvider) -> Bool {
        !provider.descriptor.supportsCatalog && ProviderWebPortalConfig.url(for: provider.descriptor.id) != nil
    }

    private static func modeDefaultsKey(for providerID: ProviderID) -> String {
        "prismplay.providerViewMode.\(providerID.rawValue)"
    }

    private static func loadSavedMode(for providerID: ProviderID) -> ProviderViewMode {
        if let raw = UserDefaults.standard.string(forKey: modeDefaultsKey(for: providerID)),
           let mode = ProviderViewMode(rawValue: raw)
        {
            if mode == .webPortal && ProviderWebPortalConfig.url(for: providerID) == nil {
                return .nativeLibrary
            }
            return mode
        }
        return .nativeLibrary
    }

    private static func saveMode(_ mode: ProviderViewMode, for providerID: ProviderID) {
        UserDefaults.standard.set(mode.rawValue, forKey: modeDefaultsKey(for: providerID))
    }

    @ViewBuilder
    private func baseView(_ provider: any StreamingProvider) -> some View {
        let supportsPortal = ProviderWebPortalConfig.url(for: providerID) != nil
        let portalOnly = Self.isWebPortalOnly(provider)
        if (portalOnly || displayMode == .webPortal), let portalURL = ProviderWebPortalConfig.url(for: providerID) {
            let isPortalFullScreen = model.fullScreenPortalProviderID == providerID
            Group {
                #if os(iOS)
                if isPortalFullScreen {
                    Color.black.ignoresSafeArea()
                } else {
                    VStack(spacing: 0) {
                        if !portalOnly || (provider is GFNProvider) {
                            pinnedHeaderBar(provider, compact: true)
                        }
                        ProviderWebPortalView(model: model, providerID: providerID, portalURL: portalURL, isFullScreen: false)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                #else
                if isPortalFullScreen {
                    ProviderWebPortalView(model: model, providerID: providerID, portalURL: portalURL, isFullScreen: true)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    VStack(spacing: 0) {
                        if !portalOnly || (provider is GFNProvider) {
                            pinnedHeaderBar(provider, compact: true)
                        }
                        ProviderWebPortalView(model: model, providerID: providerID, portalURL: portalURL, isFullScreen: false)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                #endif
            }
            #if !os(iOS)
            .toolbar(isPortalFullScreen ? .hidden : .automatic)
            #endif
            .toolbar {
                ToolbarItemGroup(placement: .primaryAction) {
                    Button {
                        model.fullScreenPortalProviderID = providerID
                    } label: {
                        Label("Full Screen", systemImage: "arrow.up.left.and.arrow.down.right")
                    }
                    if !portalOnly {
                        Button {
                            displayMode = .nativeLibrary
                        } label: {
                            Label("Library", systemImage: "square.grid.2x2")
                        }
                    }
                }
            }
        } else {
            VStack(spacing: 0) {
                pinnedHeaderBar(provider, compact: false)
                scrollableLibraryView(provider)
            }
            .searchable(
                text: Binding(
                    get: { model.searchQueries[providerID] ?? "" },
                    set: { model.searchQueries[providerID] = $0 }
                ),
                prompt: provider.descriptor.supportsConsoleTargets ? "Filter hosts or titles…" : "Search catalog…"
            )
            .onSubmit(of: .search) {
                Task { await model.refreshCatalog(for: providerID) }
            }
            .task(id: "\(providerID.rawValue)|\(model.searchQueries[providerID] ?? "")|\(displayMode.rawValue)") {
                guard displayMode == .nativeLibrary else { return }
                let hasHosts = (provider as? any HostManagementCapability)?.knownHosts.isEmpty == false
                guard provider.authState.isSignedIn || hasHosts else { return }
                try? await Task.sleep(for: .milliseconds(350))
                guard !Task.isCancelled else { return }
                await model.refreshCatalog(for: providerID)
            }
            .toolbar {
                if supportsPortal {
                    ToolbarItem(placement: .primaryAction) {
                        Button {
                            displayMode = .webPortal
                        } label: {
                            Label("Web Portal", systemImage: "globe")
                        }
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        Task { await model.refreshCatalog(for: providerID) }
                    } label: {
                        if model.loadingProviders.contains(providerID) {
                            ProgressView().controlSize(.small)
                        } else {
                            Label("Refresh", systemImage: "arrow.clockwise")
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func pinnedHeaderBar(_ provider: any StreamingProvider, compact: Bool) -> some View {
        let portalOnly = Self.isWebPortalOnly(provider)
        VStack(spacing: 8) {
            if !portalOnly {
                modePicker
            }
            if compact, let gfn = provider as? GFNProvider, gfn.authState.isSignedIn, !gfn.availableServerZones.isEmpty {
                gfnOptionsStrip(gfn)
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
    }

    @ViewBuilder
    private func scrollableLibraryView(_ provider: any StreamingProvider) -> some View {
        let hostManager = provider as? any HostManagementCapability
        let hasReadyTargets = provider.authState.isSignedIn || (hostManager?.knownHosts.isEmpty == false)

        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                headerCard(provider, hostManager: hostManager)

                if let gfn = provider as? GFNProvider {
                    gfnOptionsStrip(gfn)
                }

                if displayMode == .favorites {
                    favoritesSection()
                } else if !hasReadyTargets {
                    signedOutPrompt(provider, hostManager: hostManager)
                } else {
                    catalogSection(provider)
                }
            }
            .padding()
        }
    }

    @ViewBuilder
    private var modePicker: some View {
        let availableModes: [ProviderViewMode] = ProviderWebPortalConfig.url(for: providerID) != nil
            ? [.webPortal, .nativeLibrary, .favorites]
            : [.nativeLibrary, .favorites]
        Picker("View Mode", selection: $displayMode) {
            ForEach(availableModes) { mode in
                Text(mode.title).tag(mode)
            }
        }
        .pickerStyle(.segmented)
    }

    private func loginPartnerIDBinding(for gfn: GFNProvider) -> Binding<String> {
        Binding(
            get: { gfn.selectedLoginProvider.idpId },
            set: { newID in
                if let match = gfn.availableLoginProviders.first(where: { $0.idpId == newID }) {
                    gfn.selectedLoginProvider = match
                }
            }
        )
    }

    @ViewBuilder
    private func gfnOptionsStrip(_ gfn: GFNProvider) -> some View {
        let shouldShow = (!gfn.authState.isSignedIn && !gfn.availableLoginProviders.isEmpty)
            || (gfn.authState.isSignedIn && !gfn.availableServerZones.isEmpty)
        if shouldShow {
            HStack(spacing: 12) {
                if !gfn.authState.isSignedIn, !gfn.availableLoginProviders.isEmpty {
                    Picker("Login Partner", selection: loginPartnerIDBinding(for: gfn)) {
                        ForEach(gfn.availableLoginProviders) { partner in
                            Text(partner.displayName).tag(partner.idpId)
                        }
                    }
                }
                if gfn.authState.isSignedIn, !gfn.availableServerZones.isEmpty {
                    Picker("Server Zone", selection: Binding(
                        get: { gfn.selectedServerZone },
                        set: { gfn.selectedServerZone = $0 }
                    )) {
                        Text("Auto").tag(GFNServerZone?.none)
                        ForEach(gfn.availableServerZones) { zone in
                            Text(zone.name).tag(Optional(zone))
                        }
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .prismGlassCard(cornerRadius: 14)
        }
    }

    private func headerCard(_ provider: any StreamingProvider, hostManager: (any HostManagementCapability)?) -> some View {
        let d = provider.descriptor
        let accent = Color(hex: d.accentHex)
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 14) {
                ProviderBrandIcon(providerID: d.id, size: 48)
                VStack(alignment: .leading, spacing: 4) {
                    Text(d.displayName)
                        .font(.title3.bold())
                    Text(d.subtitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if provider.authState.isSignedIn {
                    Button("Sign Out", role: .destructive) {
                        Task { await model.signOut(for: providerID) }
                    }
                    .prismSecondaryGlassButton()
                }
            }

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    statusBadges(provider)
                    Spacer()
                    headerActionButtons(provider, hostManager: hostManager)
                }
                VStack(alignment: .leading, spacing: 10) {
                    statusBadges(provider)
                    headerActionButtons(provider, hostManager: hostManager)
                }
            }

            Text(d.disclaimer)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(16)
        .prismGlassCard(cornerRadius: 18, tint: accent)
    }

    @ViewBuilder
    private func statusBadges(_ provider: any StreamingProvider) -> some View {
        let d = provider.descriptor
        HStack(spacing: 8) {
            PrismStatusBadge(
                provider.authState.statusLabel,
                systemImage: provider.authState.isSignedIn ? "checkmark.circle.fill" : "person.crop.circle",
                tint: provider.authState.isSignedIn ? .green : .secondary
            )
            PrismStatusBadge(d.maxResolutionLabel, systemImage: "display")
        }
    }

    @ViewBuilder
    private func headerActionButtons(_ provider: any StreamingProvider, hostManager: (any HostManagementCapability)?) -> some View {
        let d = provider.descriptor
        PrismGlassGroup(spacing: 8) {
            HStack(spacing: 8) {
                if let hostManager {
                    Button {
                        model.activeHostManagementProviderID = providerID
                    } label: {
                        Label("Hosts (\(hostManager.knownHosts.count))", systemImage: "server.rack")
                    }
                    .prismProminentGlassButton()
                }
                if d.maturity == .ready, !provider.authState.isSignedIn {
                    if d.supportsWebOAuth {
                        Button("Web Sign-In") {
                            Task { await model.signInWeb(for: providerID) }
                        }
                        .prismSecondaryGlassButton()
                    }
                    if d.supportsDeviceCodeAuth {
                        Button("Code / QR") {
                            Task { await model.startDeviceCodeSignIn(for: providerID) }
                        }
                        .prismProminentGlassButton()
                    }
                }
            }
        }
    }

    private func signedOutPrompt(_ provider: any StreamingProvider, hostManager: (any HostManagementCapability)?) -> some View {
        ContentUnavailableView {
            Label(
                hostManager != nil ? "Add or Discover a Host" : "Sign In Required",
                systemImage: hostManager != nil ? "desktopcomputer" : "person.crop.circle.badge.questionmark"
            )
        } description: {
            Text(hostManager != nil
                ? "Scan your local network or add a manual host IP and PIN to start streaming from \(provider.descriptor.displayName)."
                : "Sign in with your own \(provider.descriptor.displayName) account or switch to Web Portal above.")
        } actions: {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    signedOutActionButtons(provider, hostManager: hostManager)
                }
                VStack(spacing: 10) {
                    signedOutActionButtons(provider, hostManager: hostManager)
                }
            }
        }
        .frame(maxWidth: .infinity, minHeight: 220)
    }

    @ViewBuilder
    private func signedOutActionButtons(_ provider: any StreamingProvider, hostManager: (any HostManagementCapability)?) -> some View {
        if hostManager != nil {
            Button("Manage & Pair Hosts") {
                model.activeHostManagementProviderID = providerID
            }
            .prismProminentGlassButton()
        }
        if provider.descriptor.supportsWebOAuth {
            Button("Web Sign-In") {
                Task { await model.signInWeb(for: providerID) }
            }
            .prismSecondaryGlassButton()
        }
        if provider.descriptor.supportsDeviceCodeAuth {
            Button("Sign In with Code / QR") {
                Task { await model.startDeviceCodeSignIn(for: providerID) }
            }
            .prismProminentGlassButton()
        }
    }

    private var gridColumns: [GridItem] {
        #if os(iOS)
        let minWidth: CGFloat = sizeClass == .compact ? 155 : 210
        #else
        let minWidth: CGFloat = 210
        #endif
        return [GridItem(.adaptive(minimum: minWidth), spacing: 12)]
    }

    @ViewBuilder
    private func favoritesSection() -> some View {
        let favs = model.favorites(for: providerID)
        if favs.isEmpty {
            ContentUnavailableView(
                "No Saved Favorites",
                systemImage: "star",
                description: Text("Tap the star on any game card (or Save Game after launching from Web Portal) to pin it here and on Home.")
            )
            .frame(maxWidth: .infinity, minHeight: 220)
        } else {
            LazyVGrid(columns: gridColumns, spacing: 12) {
                ForEach(favs) { item in
                    catalogCard(item)
                }
            }
        }
    }

    @ViewBuilder
    private func catalogSection(_ provider: any StreamingProvider) -> some View {
        let items = model.catalogsByProvider[providerID] ?? []
        let isLoading = model.loadingProviders.contains(providerID)

        if items.isEmpty && !isLoading {
            ContentUnavailableView(
                provider.descriptor.supportsConsoleTargets ? "No Hosts or Consoles Ready" : "No Matching Titles",
                systemImage: "tray",
                description: Text("Try another search query, tap Refresh, or browse directly in Web Portal above.")
            )
        } else {
            LazyVGrid(columns: gridColumns, spacing: 12) {
                ForEach(items) { item in
                    catalogCard(item)
                }
            }
        }
    }

    private func catalogCard(_ item: CatalogItem) -> some View {
        let starred = model.isFavorite(item)
        return VStack(alignment: .leading, spacing: 10) {
            ZStack(alignment: .topTrailing) {
                if let art = item.artworkURL {
                    AsyncImage(url: art) { phase in
                        switch phase {
                        case let .success(image):
                            image.resizable().scaledToFill()
                        default:
                            Rectangle().fill(.quaternary)
                        }
                    }
                    .frame(height: 118)
                    .frame(maxWidth: .infinity)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                } else {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(.quaternary.opacity(0.45))
                        .frame(height: 60)
                        .overlay {
                            Image(systemName: item.isConsoleTarget ? "gamecontroller" : "rectangle.on.rectangle.angled")
                                .foregroundStyle(.secondary)
                        }
                }

                Button {
                    model.toggleFavorite(item)
                } label: {
                    Image(systemName: starred ? "star.fill" : "star")
                        .foregroundStyle(starred ? .yellow : .white)
                        .padding(7)
                        .background(.black.opacity(0.55), in: Circle())
                }
                .buttonStyle(.plain)
                .padding(6)
                .help(starred ? "Remove from Favorites" : "Save to Favorites")
            }

            Text(item.title)
                .font(.headline)
                .lineLimit(1)
            Text(item.subtitle)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Button {
                Task { await model.startStream(providerID: providerID, item: item) }
            } label: {
                Label(item.isConsoleTarget ? "Connect" : "Stream", systemImage: "play.fill")
                    .frame(maxWidth: .infinity)
            }
            .prismProminentGlassButton()
        }
        .padding(12)
        .prismGlassCard(cornerRadius: 16, interactive: false)
    }
}
