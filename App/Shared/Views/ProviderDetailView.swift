import PrismCore
import ProviderGFN
import SwiftUI
#if os(macOS)
import AppKit
#endif

private enum MacCatalogLayout: String {
    case grid
    case list
}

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
    @State private var macCatalogLayout: MacCatalogLayout = {
        if let raw = UserDefaults.standard.string(forKey: "prismplay.macCatalogLayout"),
           let layout = MacCatalogLayout(rawValue: raw)
        {
            return layout
        }
        return .grid
    }()
    @State private var hoveredItemID: String?
    @State private var editingProfileItem: CatalogItem?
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
                #if os(macOS)
                if !portalOnly {
                    ToolbarItem(placement: .principal) {
                        modePicker
                            .frame(minWidth: 260, maxWidth: 320)
                    }
                }
                #endif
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
                #if os(macOS)
                if !portalOnly {
                    ToolbarItem(placement: .principal) {
                        modePicker
                            .frame(minWidth: 260, maxWidth: 320)
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    Picker("Layout", selection: Binding(
                        get: { macCatalogLayout },
                        set: { newValue in
                            macCatalogLayout = newValue
                            UserDefaults.standard.set(newValue.rawValue, forKey: "prismplay.macCatalogLayout")
                        }
                    )) {
                        Image(systemName: "square.grid.2x2")
                            .tag(MacCatalogLayout.grid)
                            .help("Grid View")
                        Image(systemName: "list.bullet")
                            .tag(MacCatalogLayout.list)
                            .help("List View")
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 78)
                }
                #endif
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
                    #if os(macOS)
                    .keyboardShortcut("r", modifiers: .command)
                    .help("Refresh Catalog (⌘R)")
                    #endif
                }
            }
            .sheet(item: $editingProfileItem) { item in
                GameProfileEditorSheet(item: item, model: model)
            }
        }
    }

    @ViewBuilder
    private func pinnedHeaderBar(_ provider: any StreamingProvider, compact: Bool) -> some View {
        let portalOnly = Self.isWebPortalOnly(provider)
        #if os(macOS)
        if compact, let gfn = provider as? GFNProvider, gfn.authState.isSignedIn, !gfn.availableServerZones.isEmpty {
            VStack(spacing: 8) {
                gfnOptionsStrip(gfn)
            }
            .padding(.horizontal)
            .padding(.vertical, 8)
        }
        #else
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
        #endif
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
        #if os(macOS)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 14) {
                ProviderBrandIcon(providerID: d.id, size: 40)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        Text(d.displayName)
                            .font(.title3.bold())
                        statusBadges(provider)
                    }
                    Text(d.subtitle)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 12)
                headerActionButtons(provider, hostManager: hostManager)
                if provider.authState.isSignedIn {
                    Button("Sign Out", role: .destructive) {
                        Task { await model.signOut(for: providerID) }
                    }
                    .prismSecondaryGlassButton()
                }
            }

            Text(d.disclaimer)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(14)
        .prismGlassCard(cornerRadius: 12, tint: accent)
        #else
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
        #endif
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
        PrismGlassGroup(spacing: 14) {
            #if os(tvOS)
            HStack(spacing: 28) {
                if let hostManager {
                    Button {
                        model.activeHostManagementProviderID = providerID
                    } label: {
                        Label("Hosts (\(hostManager.knownHosts.count))", systemImage: "server.rack")
                    }
                    .prismProminentGlassButton()
                }
                if d.maturity == .ready, !provider.authState.isSignedIn {
                    if d.supportsDeviceCodeAuth {
                        Button("Code / QR") {
                            Task { await model.startDeviceCodeSignIn(for: providerID) }
                        }
                        .prismProminentGlassButton()
                    }
                    Button {
                        model.isShowingTVPairingSheet = true
                    } label: {
                        Label("Pair with Phone", systemImage: "iphone.and.arrow.forward.inward")
                    }
                    .prismSecondaryGlassButton()
                }
            }
            .focusSection()
            #else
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
            #endif
        }
    }

    private func signedOutPrompt(_ provider: any StreamingProvider, hostManager: (any HostManagementCapability)?) -> some View {
        #if os(tvOS)
        let desc = hostManager != nil
            ? "Scan your local Wi-Fi, add a host IP, or scan a QR code with your iPhone / Mac to transfer your \(provider.descriptor.displayName) account & paired consoles."
            : (provider.descriptor.supportsDeviceCodeAuth
                ? "Choose Sign In with Code / QR to log in using your phone's camera, or Pair with iPhone / Mac to sync an existing login."
                : "Tap Pair with iPhone / Mac to scan a QR code and transfer your \(provider.descriptor.displayName) login over local Wi-Fi.")
        #else
        let desc = hostManager != nil
            ? "Scan your local network or add a manual host IP and PIN to start streaming from \(provider.descriptor.displayName)."
            : "Sign in with your own \(provider.descriptor.displayName) account or switch to Web Portal above."
        #endif

        return ContentUnavailableView {
            Label(
                hostManager != nil ? "Add or Discover a Host" : "Sign In Required",
                systemImage: hostManager != nil ? "desktopcomputer" : "person.crop.circle.badge.questionmark"
            )
        } description: {
            Text(desc)
        } actions: {
            #if os(tvOS)
            HStack(spacing: 28) {
                signedOutActionButtons(provider, hostManager: hostManager)
            }
            .padding(.vertical, 8)
            .focusSection()
            #else
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    signedOutActionButtons(provider, hostManager: hostManager)
                }
                VStack(spacing: 10) {
                    signedOutActionButtons(provider, hostManager: hostManager)
                }
            }
            #endif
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
        #if os(tvOS)
        if provider.descriptor.supportsDeviceCodeAuth {
            Button("Sign In with Code / QR") {
                Task { await model.startDeviceCodeSignIn(for: providerID) }
            }
            .prismProminentGlassButton()
        }
        Button {
            model.isShowingTVPairingSheet = true
        } label: {
            Label("Pair with iPhone / Mac", systemImage: "iphone.and.arrow.forward.inward")
        }
        .prismSecondaryGlassButton()
        #else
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
        #endif
    }

    private var gridColumns: [GridItem] {
        #if os(iOS)
        let minWidth: CGFloat = sizeClass == .compact ? 155 : 210
        return [GridItem(.adaptive(minimum: minWidth), spacing: 12)]
        #elseif os(tvOS)
        return [GridItem(.adaptive(minimum: 340), spacing: 32)]
        #else
        return [GridItem(.adaptive(minimum: 210), spacing: 12)]
        #endif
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
            itemsContainer(favs)
        }
    }

    @ViewBuilder
    private func catalogSection(_ provider: any StreamingProvider) -> some View {
        let items = model.catalogsByProvider[providerID] ?? []
        let isLoading = model.loadingProviders.contains(providerID)
        let isUnfiltered = (model.searchQueries[providerID] ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .isEmpty

        if items.isEmpty && !isLoading {
            ContentUnavailableView(
                provider.descriptor.supportsConsoleTargets ? "No Hosts or Consoles Ready" : "No Matching Titles",
                systemImage: "tray",
                description: Text("Try another search query, click Refresh (⌘R), or switch to Web Portal above.")
            )
        } else if providerID == .geforceNow && isUnfiltered {
            let recentRemote = items
                .filter { !($0.metadata["gfnLastPlayedDate"] ?? "").isEmpty }
                .sorted { ($0.metadata["gfnLastPlayedDate"] ?? "") > ($1.metadata["gfnLastPlayedDate"] ?? "") }
            let libraryOnly = items
                .filter { ($0.metadata["gfnLastPlayedDate"] ?? "").isEmpty && $0.metadata["gfnInLibrary"] == "true" }
            let otherCatalog = items
                .filter { ($0.metadata["gfnLastPlayedDate"] ?? "").isEmpty && $0.metadata["gfnInLibrary"] != "true" }

            if recentRemote.isEmpty && libraryOnly.isEmpty {
                itemsContainer(items)
            } else {
                VStack(alignment: .leading, spacing: 18) {
                    if !recentRemote.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            Label("Recently Played on GeForce NOW", systemImage: "clock.arrow.circlepath")
                                .font(.headline)
                            itemsContainer(recentRemote)
                        }
                    }
                    if !libraryOnly.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            Label("Your GeForce NOW Library", systemImage: "books.vertical.fill")
                                .font(.headline)
                            itemsContainer(libraryOnly)
                        }
                    }
                    if !otherCatalog.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            Label("Browse Catalog", systemImage: "square.grid.2x2")
                                .font(.headline)
                            itemsContainer(otherCatalog)
                        }
                    }
                }
            }
        } else {
            itemsContainer(items)
        }
    }

    @ViewBuilder
    private func itemsContainer(_ items: [CatalogItem]) -> some View {
        #if os(macOS)
        if macCatalogLayout == .list {
            LazyVStack(spacing: 6) {
                ForEach(items) { item in
                    catalogListRow(item)
                }
            }
        } else {
            LazyVGrid(columns: gridColumns, spacing: 12) {
                ForEach(items) { item in
                    catalogCard(item)
                }
            }
        }
        #elseif os(tvOS)
        LazyVGrid(columns: gridColumns, spacing: 32) {
            ForEach(items) { item in
                tvCatalogCard(item)
            }
        }
        .padding(.vertical, 16)
        .padding(.horizontal, 8)
        #else
        LazyVGrid(columns: gridColumns, spacing: 12) {
            ForEach(items) { item in
                catalogCard(item)
            }
        }
        #endif
    }

    #if os(tvOS)
    private func tvCatalogCard(_ item: CatalogItem) -> some View {
        let starred = model.isFavorite(item)
        return Button {
            Task { await model.startStream(providerID: providerID, item: item) }
        } label: {
            VStack(alignment: .leading, spacing: 12) {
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
                        .frame(height: 185)
                        .frame(maxWidth: .infinity)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    } else {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(.quaternary.opacity(0.45))
                            .frame(height: 120)
                            .overlay {
                                Image(systemName: item.isConsoleTarget ? "gamecontroller" : "rectangle.on.rectangle.angled")
                                    .font(.largeTitle)
                                    .foregroundStyle(.secondary)
                            }
                    }
                    if starred {
                        Image(systemName: "star.fill")
                            .foregroundStyle(.yellow)
                            .padding(10)
                            .background(.black.opacity(0.6), in: Circle())
                            .padding(8)
                    }
                }

                Text(item.title)
                    .font(.headline)
                    .lineLimit(1)

                HStack(spacing: 8) {
                    Text(item.subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer()
                    if let badge = gfnStatusBadge(for: item) {
                        gfnBadgePill(label: badge.label, tint: badge.tint)
                    }
                }
            }
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(.card)
        .contextMenu {
            Button(item.isConsoleTarget ? "Connect" : "Stream", systemImage: "play.fill") {
                Task { await model.startStream(providerID: providerID, item: item) }
            }
            Button(starred ? "Remove from Favorites" : "Save to Favorites", systemImage: starred ? "star.slash" : "star.fill") {
                model.toggleFavorite(item)
            }
            Button("Per-Game Stream Profile", systemImage: "slider.horizontal.3") {
                editingProfileItem = item
            }
        }
    }
    #endif

    private func catalogCard(_ item: CatalogItem) -> some View {
        let starred = model.isFavorite(item)
        let isHovered = hoveredItemID == item.id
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
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                } else {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(.quaternary.opacity(0.45))
                        .frame(height: 60)
                        .overlay {
                            Image(systemName: item.isConsoleTarget ? "gamecontroller" : "rectangle.on.rectangle.angled")
                                .foregroundStyle(.secondary)
                        }
                }

                #if os(macOS)
                if isHovered && item.artworkURL != nil {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(.black.opacity(0.32))
                        .frame(height: 118)
                        .overlay {
                            Image(systemName: "play.circle.fill")
                                .font(.system(size: 36))
                                .foregroundStyle(.white)
                                .shadow(radius: 4)
                        }
                        .allowsHitTesting(false)
                }
                #endif

                HStack {
                    Button {
                        editingProfileItem = item
                    } label: {
                        let hasOv = model.gameProfile(for: item) != nil
                        Image(systemName: "slider.horizontal.3")
                            .foregroundStyle(hasOv ? Color.accentColor : .white)
                            .padding(7)
                            .background(.black.opacity(0.55), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .help("Per-Game Stream Profile")

                    Spacer()

                    Button {
                        model.toggleFavorite(item)
                    } label: {
                        Image(systemName: starred ? "star.fill" : "star")
                            .foregroundStyle(starred ? .yellow : .white)
                            .padding(7)
                            .background(.black.opacity(0.55), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .help(starred ? "Remove from Favorites" : "Save to Favorites")
                }
                .padding(6)
            }

            Text(item.title)
                .font(.headline)
                .lineLimit(1)
            HStack(spacing: 6) {
                Text(item.subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                if let badge = gfnStatusBadge(for: item) {
                    gfnBadgePill(label: badge.label, tint: badge.tint)
                }
            }
            Button {
                Task { await model.startStream(providerID: providerID, item: item) }
            } label: {
                Label(item.isConsoleTarget ? "Connect" : "Stream", systemImage: "play.fill")
                    .frame(maxWidth: .infinity)
            }
            .prismProminentGlassButton()
        }
        .padding(12)
        .prismGlassCard(cornerRadius: 14, interactive: false)
        .prismDesktopHoverHighlight(cornerRadius: 14)
        #if os(macOS)
        .onHover { hovered in
            hoveredItemID = hovered ? item.id : (hoveredItemID == item.id ? nil : hoveredItemID)
        }
        .onTapGesture(count: 2) {
            Task { await model.startStream(providerID: providerID, item: item) }
        }
        .contextMenu {
            itemContextMenu(item, isFavorite: starred)
        }
        #endif
    }

    private func gfnStatusBadge(for item: CatalogItem) -> (label: String, tint: Color)? {
        if !(item.metadata["gfnLastPlayedDate"] ?? "").isEmpty {
            return ("Played", .accentColor)
        }
        if item.metadata["gfnInLibrary"] == "true" {
            return ("In Library", .green)
        }
        return nil
    }

    private func gfnBadgePill(label: String, tint: Color) -> some View {
        Text(label)
            .font(.caption2.weight(.medium))
            .foregroundStyle(tint)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(tint.opacity(0.14), in: Capsule())
    }

    #if os(macOS)
    private func catalogListRow(_ item: CatalogItem) -> some View {
        let starred = model.isFavorite(item)
        return HStack(spacing: 12) {
            if let art = item.artworkURL {
                AsyncImage(url: art) { phase in
                    switch phase {
                    case let .success(image):
                        image.resizable().scaledToFill()
                    default:
                        Rectangle().fill(.quaternary)
                    }
                }
                .frame(width: 68, height: 38)
                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            } else {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(.quaternary.opacity(0.45))
                    .frame(width: 68, height: 38)
                    .overlay {
                        Image(systemName: item.isConsoleTarget ? "gamecontroller" : "rectangle.on.rectangle.angled")
                            .foregroundStyle(.secondary)
                    }
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(item.title)
                    .font(.body.weight(.semibold))
                    .lineLimit(1)
                HStack(spacing: 6) {
                    Text(item.subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    if let badge = gfnStatusBadge(for: item) {
                        gfnBadgePill(label: badge.label, tint: badge.tint)
                    }
                }
            }

            Spacer(minLength: 8)

            Button {
                model.toggleFavorite(item)
            } label: {
                Image(systemName: starred ? "star.fill" : "star")
                    .foregroundStyle(starred ? .yellow : .secondary)
            }
            .buttonStyle(.borderless)
            .help(starred ? "Remove from Favorites" : "Save to Favorites")

            Button {
                Task { await model.startStream(providerID: providerID, item: item) }
            } label: {
                Label(item.isConsoleTarget ? "Connect" : "Stream", systemImage: "play.fill")
            }
            .prismProminentGlassButton()
            .controlSize(.small)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .prismGlassCard(cornerRadius: 10, interactive: false)
        .prismDesktopHoverHighlight(cornerRadius: 10)
        .onTapGesture(count: 2) {
            Task { await model.startStream(providerID: providerID, item: item) }
        }
        .contextMenu {
            itemContextMenu(item, isFavorite: starred)
        }
    }

    @ViewBuilder
    private func itemContextMenu(_ item: CatalogItem, isFavorite: Bool) -> some View {
        Button {
            Task { await model.startStream(providerID: providerID, item: item) }
        } label: {
            Label(item.isConsoleTarget ? "Connect Now" : "Stream Now", systemImage: "play.fill")
        }

        Button {
            model.toggleFavorite(item)
        } label: {
            Label(isFavorite ? "Remove from Favorites" : "Add to Favorites", systemImage: isFavorite ? "star.slash" : "star")
        }

        Divider()

        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(item.title, forType: .string)
        } label: {
            Label("Copy Title", systemImage: "doc.on.doc")
        }

        Button {
            editingProfileItem = item
        } label: {
            Label("Per-Game Profile…", systemImage: "slider.horizontal.3")
        }
    }
    #endif
}

private struct GameProfileEditorSheet: View {
    let item: CatalogItem
    @Bindable var model: AppViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var resolution: StreamResolution?
    @State private var frameRate: StreamFrameRate?
    @State private var preferHDR: Bool?

    init(item: CatalogItem, model: AppViewModel) {
        self.item = item
        self.model = model
        let existing = model.gameProfile(for: item)
        _resolution = State(initialValue: existing?.resolution)
        _frameRate = State(initialValue: existing?.frameRate)
        _preferHDR = State(initialValue: existing?.preferHDR10Bit)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section(item.title) {
                    Picker("Resolution", selection: $resolution) {
                        Text("Use Global Default").tag(Optional<StreamResolution>.none)
                        ForEach(StreamResolution.allCases) { r in
                            Text(r.displayName).tag(Optional(r))
                        }
                    }

                    Picker("Frame Rate", selection: $frameRate) {
                        Text("Use Global Default").tag(Optional<StreamFrameRate>.none)
                        ForEach(StreamFrameRate.allCases) { f in
                            Text(f.displayName).tag(Optional(f))
                        }
                    }

                    Picker("10-bit HDR10", selection: $preferHDR) {
                        Text("Use Global Default").tag(Optional<Bool>.none)
                        Text("Force HDR10").tag(Optional(true))
                        Text("Force SDR 8-bit").tag(Optional(false))
                    }
                }
            }
            .navigationTitle("Game Profile")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Reset") {
                        model.setGameProfile(nil, for: item)
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        let ov = GameProfileOverride(
                            resolution: resolution,
                            frameRate: frameRate,
                            preferHDR10Bit: preferHDR
                        )
                        model.setGameProfile(ov, for: item)
                        dismiss()
                    }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 380, minHeight: 280)
        #endif
    }
}
