import PrismCore
import PrismMedia
import SwiftUI

public struct HomeHubView: View {
    @Bindable var model: AppViewModel
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    #endif

    public init(model: AppViewModel) {
        self.model = model
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                if !hasConnectedService {
                    demoModeCard
                }
                if !model.visibleRecentItems.isEmpty {
                    recentsSection
                }
                if !model.visibleFavoriteItems.isEmpty {
                    favoritesSection
                }
                providerGridSection(title: "Your Services", providers: sortedProviders)
            }
            #if os(macOS)
            .padding(20)
            #else
            .padding()
            #endif
        }
        #if os(macOS)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    model.selectedTab = .videoLab
                } label: {
                    Label("Video Lab", systemImage: "sparkles.tv")
                }
                .help("Configure Resolution, HDR & Controller (⌘2)")

                Button {
                    model.presentOnboarding(startingAt: .services)
                } label: {
                    Label("Customize Services", systemImage: "slider.horizontal.3")
                }
                .help("Customize Visible Services (⇧⌘S)")
            }
        }
        #endif
        .navigationTitle("PrismPlay")
    }

    private var hasConnectedService: Bool {
        model.visibleProviders.contains { provider in
            provider.authState.isSignedIn
                || ((provider as? any HostManagementCapability)?.knownHosts.contains(where: \.isPaired) ?? false)
        }
    }

    private var demoModeCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(systemName: "sparkles.tv.fill")
                    .font(.title2)
                    .foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Interactive Demo Mode")
                        .font(.headline)
                    Text("No account required to explore PrismPlay.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Text("Launch the local interactive demo to test live 120Hz 10-bit HDR Metal rendering, telemetry HUD, controller input, and spatial cinema controls.")
                .font(.subheadline)
                .foregroundStyle(.secondary)

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    demoModeButtons
                }
                VStack(alignment: .leading, spacing: 10) {
                    demoModeButtons
                }
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .prismGlassCard(cornerRadius: 18)
    }

    @ViewBuilder
    private var demoModeButtons: some View {
        Button {
            model.startSelfTest()
        } label: {
            Label("Launch Interactive Demo", systemImage: "play.fill")
        }
        .prismProminentGlassButton()

        Button {
            model.selectedTab = .videoLab
        } label: {
            Label("Open Video & Input Lab", systemImage: "slider.horizontal.3")
        }
        .prismSecondaryGlassButton()
    }

    private var sortedProviders: [any StreamingProvider] {
        model.visibleProviders.sorted { lhs, rhs in
            let lRank = sortPriority(for: lhs)
            let rRank = sortPriority(for: rhs)
            if lRank != rRank { return lRank < rRank }
            return false
        }
    }

    private func sortPriority(for provider: any StreamingProvider) -> Int {
        let isPaired = (provider as? any HostManagementCapability)?.knownHosts.contains(where: \.isPaired) ?? false
        if provider.authState.isSignedIn || isPaired { return 0 }
        if isWebPortalOnly(provider) { return 1 }
        return 2
    }

    private func isWebPortalOnly(_ provider: any StreamingProvider) -> Bool {
        !provider.descriptor.supportsCatalog && ProviderWebPortalConfig.url(for: provider.descriptor.id) != nil
    }

    private func providerDisplayName(for providerID: ProviderID) -> String {
        model.registry.provider(for: providerID)?.descriptor.displayName ?? providerID.rawValue
    }

    private var recentsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Recently Played")
                    .font(.headline)
                Spacer()
                Button("Clear") {
                    model.clearRecents()
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(model.visibleRecentItems) { item in
                        let starred = model.isFavorite(item)
                        Button {
                            Task { await model.startStream(providerID: item.providerID, item: item) }
                        } label: {
                            HStack(spacing: 10) {
                                homeItemThumbnail(item, fallbackSymbol: "clock.arrow.circlepath", fallbackColor: Color.accentColor)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.title)
                                        .font(.subheadline.weight(.semibold))
                                        .lineLimit(1)
                                    Text(providerDisplayName(for: item.providerID))
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                Image(systemName: "play.fill")
                                    .font(.caption)
                                    .foregroundStyle(Color.accentColor)
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            .frame(maxWidth: 240, alignment: .leading)
                            .prismGlassCard(cornerRadius: 12, interactive: true)
                            .prismDesktopHoverHighlight(cornerRadius: 12)
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button {
                                model.toggleFavorite(item)
                            } label: {
                                Label(
                                    starred ? "Remove Favorite" : "Add to Favorites",
                                    systemImage: starred ? "star.slash" : "star"
                                )
                            }
                            Button(role: .destructive) {
                                model.removeRecent(item)
                            } label: {
                                Label("Remove from Recents", systemImage: "trash")
                            }
                        }
                    }
                }
            }
        }
    }

    private var favoritesSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Pinned Favorites")
                .font(.headline)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(model.visibleFavoriteItems) { item in
                        Button {
                            Task { await model.startStream(providerID: item.providerID, item: item) }
                        } label: {
                            HStack(spacing: 10) {
                                homeItemThumbnail(item, fallbackSymbol: "star.fill", fallbackColor: .yellow)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.title)
                                        .font(.subheadline.weight(.semibold))
                                        .lineLimit(1)
                                    Text(item.subtitle)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                Image(systemName: "play.fill")
                                    .font(.caption)
                                    .foregroundStyle(Color.accentColor)
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            .frame(maxWidth: 240, alignment: .leading)
                            .prismGlassCard(cornerRadius: 12, interactive: true)
                            .prismDesktopHoverHighlight(cornerRadius: 12)
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button(role: .destructive) {
                                model.toggleFavorite(item)
                            } label: {
                                Label("Remove Favorite", systemImage: "star.slash")
                            }
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func homeItemThumbnail(_ item: CatalogItem, fallbackSymbol: String, fallbackColor: Color) -> some View {
        if let art = item.artworkURL {
            AsyncImage(url: art) { phase in
                switch phase {
                case let .success(image):
                    image.resizable().scaledToFill()
                default:
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(.quaternary)
                        .overlay {
                            Image(systemName: fallbackSymbol)
                                .font(.caption)
                                .foregroundStyle(fallbackColor)
                        }
                }
            }
            .frame(width: 34, height: 34)
            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        } else {
            Image(systemName: fallbackSymbol)
                .foregroundStyle(fallbackColor)
        }
    }

    private func providerGridSection(title: String, providers: [any StreamingProvider]) -> some View {
        #if os(iOS)
        let minCardWidth: CGFloat = sizeClass == .compact ? 280 : 250
        let gridSpacing: CGFloat = 14
        #elseif os(macOS)
        let minCardWidth: CGFloat = 220
        let gridSpacing: CGFloat = 12
        #else
        let minCardWidth: CGFloat = 250
        let gridSpacing: CGFloat = 14
        #endif
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(title)
                    .font(.headline)
                Spacer()
                #if !os(macOS)
                Button {
                    model.presentOnboarding(startingAt: .services)
                } label: {
                    Label("Customize", systemImage: "slider.horizontal.3")
                        .font(.caption.weight(.medium))
                }
                .prismSecondaryGlassButton()
                .controlSize(.small)
                #endif
            }

            LazyVGrid(columns: [GridItem(.adaptive(minimum: minCardWidth), spacing: gridSpacing)], spacing: gridSpacing) {
                ForEach(providers, id: \.descriptor.id) { provider in
                    providerNavigationTarget(for: provider)
                }
            }

            if model.visibleProviders.count < model.registry.providers.count {
                Text("Showing \(model.visibleProviders.count) of \(model.registry.providers.count) supported services. Customize anytime to add or remove services.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private func providerNavigationTarget(for provider: any StreamingProvider) -> some View {
        #if os(iOS)
        if sizeClass == .compact {
            NavigationLink(value: provider.descriptor.id) {
                providerCard(provider)
            }
            .buttonStyle(.plain)
        } else {
            Button {
                model.selectedTab = .provider(provider.descriptor.id)
            } label: {
                providerCard(provider)
            }
            .buttonStyle(.plain)
        }
        #else
        Button {
            model.selectedTab = .provider(provider.descriptor.id)
        } label: {
            providerCard(provider)
        }
        .buttonStyle(.plain)
        #if os(macOS)
        .contextMenu {
            Button("Open \(provider.descriptor.displayName)") {
                model.selectedTab = .provider(provider.descriptor.id)
            }
            if provider.descriptor.supportsCatalog {
                Button("Refresh Catalog") {
                    Task { await model.refreshCatalog(for: provider.descriptor.id) }
                }
            }
            if provider.authState.isSignedIn {
                Divider()
                Button("Sign Out", role: .destructive) {
                    Task { await model.signOut(for: provider.descriptor.id) }
                }
            }
        }
        #endif
        #endif
    }

    private func providerCard(_ provider: any StreamingProvider) -> some View {
        let d = provider.descriptor
        let accent = Color(hex: d.accentHex)
        let pairedHosts = (provider as? any HostManagementCapability)?.knownHosts.filter(\.isPaired) ?? []
        let webPortalOnly = isWebPortalOnly(provider)
        let statusColor: Color = if provider.authState.isSignedIn || !pairedHosts.isEmpty {
            .green
        } else if webPortalOnly {
            .teal
        } else {
            .secondary.opacity(0.4)
        }
        let statusText: String = if webPortalOnly {
            "Web Portal"
        } else if !pairedHosts.isEmpty && !provider.authState.isSignedIn {
            "\(pairedHosts.count) Paired"
        } else {
            provider.authState.statusLabel
        }
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                ProviderBrandIcon(providerID: d.id, size: 40)
                Spacer()
                Text(d.shortTag)
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .prismGlassPill()
            }
            Text(d.displayName)
                .font(.headline)
                .fixedSize(horizontal: false, vertical: true)
            Text(d.subtitle)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
            HStack {
                Circle()
                    .fill(statusColor)
                    .frame(width: 8, height: 8)
                Text(statusText)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Spacer()
                Text(d.maxResolutionLabel)
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .prismGlassCard(cornerRadius: 14, tint: accent, interactive: true)
        .prismDesktopHoverHighlight(cornerRadius: 14)
    }
}

extension Color {
    init(hex: UInt32) {
        let r = Double((hex >> 16) & 0xFF) / 255.0
        let g = Double((hex >> 8) & 0xFF) / 255.0
        let b = Double(hex & 0xFF) / 255.0
        self.init(red: r, green: g, blue: b)
    }
}
