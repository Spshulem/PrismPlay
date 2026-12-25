import PrismCore
#if !os(tvOS)
import StoreKit
#endif
import SwiftUI

private enum CompactNavTab: Hashable {
    case home
    case providers
    case videoLab
    case settings
}

public struct MainShellView: View {
    @Bindable var model: AppViewModel
    @Environment(\.displayScale) private var displayScale
    #if !os(tvOS)
    @Environment(\.requestReview) private var requestReview
    #endif
    @State private var columnVisibility: NavigationSplitViewVisibility = .automatic
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var compactTab: CompactNavTab = .home
    @State private var compactProviderPath: [ProviderID] = []
    #endif

    public init(model: AppViewModel) {
        self.model = model
    }

    public var body: some View {
        Group {
            #if os(iOS)
            if sizeClass == .compact {
                compactTabShell
            } else {
                splitShell
            }
            #else
            splitShell
            #endif
        }
        .onGeometryChange(for: CGSize.self) { proxy in
            proxy.size
        } action: { newSize in
            model.updateDisplaySize(points: newSize, scale: displayScale)
        }
        #if os(iOS)
        .onChange(of: model.selectedTab) { _, tab in
            syncCompactNavigation(to: tab)
        }
        #endif
        .sheet(isPresented: $model.isShowingOnboarding) {
            OnboardingView(model: model)
        }
        .sheet(isPresented: $model.isShowingFeedbackSheet) {
            FeedbackSheetView(model: model)
        }
        .sheet(item: $model.activeDeviceCodePrompt) { prompt in
            DeviceCodeAuthSheet(
                prompt: prompt,
                onCancel: { model.cancelDeviceCodeSignIn() }
            )
        }
        .sheet(item: $model.activeWebAuthRequest) { request in
            PrismWebAuthSheet(request: request)
        }
        .sheet(item: $model.activeHostManagementProviderID) { providerID in
            if let hostProvider = model.registry.provider(for: providerID) as? any HostManagementCapability {
                HostPairingSheet(model: model, provider: hostProvider)
            }
        }
        #if !os(tvOS)
        .sheet(isPresented: $model.isShowingPhoneToTVSheet) {
            PhoneToTVTransferSheet(model: model)
        }
        #endif
        .alert("Notice", isPresented: Binding(
            get: { model.lastErrorMessage != nil },
            set: { if !$0 { model.lastErrorMessage = nil } }
        )) {
            Button("OK", role: .cancel) { model.lastErrorMessage = nil }
        } message: {
            Text(model.lastErrorMessage ?? "")
        }
        #if os(iOS)
        .fullScreenCover(isPresented: Binding(
            get: { model.isPresentingStream || model.fullScreenPortalProviderID != nil },
            set: { presented in
                if !presented {
                    if model.isPresentingStream {
                        Task { await model.stopActiveStream() }
                    } else {
                        model.fullScreenPortalProviderID = nil
                    }
                }
            }
        )) {
            if model.isPresentingStream {
                StreamSessionView(model: model)
            } else if let portalPID = model.fullScreenPortalProviderID,
                      let portalURL = ProviderWebPortalConfig.url(for: portalPID)
            {
                ProviderWebPortalView(model: model, providerID: portalPID, portalURL: portalURL, isFullScreen: true)
            }
        }
        #else
        .onChange(of: model.fullScreenPortalProviderID) { _, newValue in
            columnVisibility = (newValue != nil) ? .detailOnly : .automatic
        }
        #endif
        #if !os(tvOS)
        .onChange(of: model.pendingReviewRequestID) { _, newValue in
            guard newValue != nil else { return }
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(1200))
                if model.consumePendingReviewRequest() {
                    requestReview()
                }
            }
        }
        #endif
    }

    @ViewBuilder
    private var splitShell: some View {
        #if DEBUG && os(macOS)
        if ProcessInfo.processInfo.arguments.contains("-qa-capture") {
            qaOpaqueSplitShell
        } else {
            nativeSplitShell
        }
        #else
        nativeSplitShell
        #endif
    }

    #if DEBUG && os(macOS)
    private var qaOpaqueSplitShell: some View {
        HStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    Text(AppBrandInfo.appName)
                        .font(.title3.bold())
                        .padding(.horizontal, 12)
                        .padding(.top, 14)
                        .padding(.bottom, 6)

                    qaSectionTitle("Overview")
                    qaSidebarRow("Home Hub", systemImage: "square.grid.2x2", selected: model.selectedTab == .home)
                    qaSidebarRow("5K / HDR Video Lab", systemImage: "sparkles.tv", selected: model.selectedTab == .videoLab)

                    qaSectionTitle("Streaming Providers")
                        .padding(.top, 10)
                    ForEach(model.visibleProviders, id: \.descriptor.id) { provider in
                        HStack(spacing: 10) {
                            ProviderBrandIcon(providerID: provider.descriptor.id, size: 20)
                            Text(provider.descriptor.displayName)
                                .font(.callout)
                                .lineLimit(1)
                            Spacer()
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(
                            model.selectedTab == .provider(provider.descriptor.id)
                                ? Color.accentColor.opacity(0.24)
                                : Color.clear,
                            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                        )
                    }
                    HStack(spacing: 10) {
                        Image(systemName: "slider.horizontal.3")
                        Text("Customize Services…")
                    }
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)

                    qaSectionTitle("App")
                        .padding(.top, 10)
                    qaSidebarRow("Settings & About", systemImage: "gearshape", selected: model.selectedTab == .settings)
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 16)
            }
            .frame(width: 248)
            .background(Color(red: 0.10, green: 0.11, blue: 0.15))

            Divider()

            detailContent(for: model.selectedTab)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func qaSectionTitle(_ text: String) -> some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 10)
            .padding(.top, 4)
    }

    private func qaSidebarRow(_ title: String, systemImage: String, selected: Bool) -> some View {
        Label(title, systemImage: systemImage)
            .font(.callout)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(
                selected ? Color.accentColor.opacity(0.24) : Color.clear,
                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
            )
    }
    #endif

    private var nativeSplitShell: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            #if os(macOS)
            List(selection: Binding<AppNavigationTab?>(
                get: { model.selectedTab },
                set: { if let tab = $0 { model.selectedTab = tab } }
            )) {
                Section("Overview") {
                    Label("Home Hub", systemImage: "square.grid.2x2")
                        .tag(AppNavigationTab.home)
                    Label("5K / HDR Video Lab", systemImage: "sparkles.tv")
                        .tag(AppNavigationTab.videoLab)
                }

                Section("Streaming Providers") {
                    ForEach(model.visibleProviders, id: \.descriptor.id) { provider in
                        providerRowLabel(provider)
                            .tag(AppNavigationTab.provider(provider.descriptor.id))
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
                    }
                    Button {
                        model.presentOnboarding(startingAt: .services)
                    } label: {
                        Label("Customize Services…", systemImage: "slider.horizontal.3")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }

                Section("App") {
                    Label("Settings & About", systemImage: "gearshape")
                        .tag(AppNavigationTab.settings)
                }
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 210, ideal: 232, max: 280)
            .safeAreaInset(edge: .bottom) {
                macSidebarFooter
            }
            .navigationTitle(AppBrandInfo.appName)
            #else
            List {
                Section("Overview") {
                    navButton("Home Hub", systemImage: "square.grid.2x2", tab: .home)
                    navButton("5K / HDR Video Lab", systemImage: "sparkles.tv", tab: .videoLab)
                }

                Section("Streaming Providers") {
                    ForEach(model.visibleProviders, id: \.descriptor.id) { provider in
                        sidebarRow(for: provider)
                    }
                    Button {
                        model.presentOnboarding(startingAt: .services)
                    } label: {
                        Label("Customize Services…", systemImage: "slider.horizontal.3")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }

                Section("App") {
                    navButton("Settings & About", systemImage: "gearshape", tab: .settings)
                }
            }
            .navigationTitle(AppBrandInfo.appName)
            #endif
        } detail: {
            detailContent(for: model.selectedTab)
        }
        .navigationSplitViewStyle(.balanced)
    }

    #if os(macOS)
    private var macSidebarFooter: some View {
        let controllerCount = model.inputHub.connectedControllerNames.count
        let caps = model.hardwareCapabilities
        return VStack(spacing: 0) {
            Divider()
            HStack(spacing: 8) {
                Image(systemName: controllerCount > 0 ? "gamecontroller.fill" : "gamecontroller")
                    .foregroundStyle(controllerCount > 0 ? .green : .secondary)
                    .font(.caption)
                Text(controllerCount > 0
                    ? (model.inputHub.connectedControllerNames.first ?? "\(controllerCount) Controller")
                    : "No Controller")
                    .font(.caption)
                    .foregroundStyle(controllerCount > 0 ? .primary : .secondary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text("\(caps.maxDisplayRefreshRate)Hz\(caps.supportsHDRDisplay ? " · HDR" : "")")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(.bar)
        }
    }
    #endif

    private func navButton(_ title: String, systemImage: String, tab: AppNavigationTab) -> some View {
        Button {
            model.selectedTab = tab
        } label: {
            Label(title, systemImage: systemImage)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowBackground(model.selectedTab == tab ? Color.accentColor.opacity(0.18) : nil)
    }

    #if os(iOS)
    private func syncCompactNavigation(to tab: AppNavigationTab) {
        switch tab {
        case .home:
            compactTab = .home
            compactProviderPath = []
        case let .provider(id):
            compactTab = .providers
            compactProviderPath = [id]
        case .videoLab:
            compactTab = .videoLab
        case .settings:
            compactTab = .settings
        }
    }

    private var compactTabShell: some View {
        TabView(selection: $compactTab) {
            NavigationStack {
                HomeHubView(model: model)
                    .navigationDestination(for: ProviderID.self) { id in
                        ProviderDetailView(model: model, providerID: id)
                    }
            }
            .tabItem {
                Label("Home", systemImage: "square.grid.2x2")
            }
            .tag(CompactNavTab.home)

            NavigationStack(path: $compactProviderPath) {
                List {
                    Section("Streaming Engines") {
                        ForEach(model.visibleProviders, id: \.descriptor.id) { provider in
                            NavigationLink(value: provider.descriptor.id) {
                                providerRowLabel(provider)
                            }
                        }
                    }
                    Section {
                        Button {
                            model.presentOnboarding(startingAt: .services)
                        } label: {
                            Label("Customize Active Services", systemImage: "slider.horizontal.3")
                        }
                    }
                }
                .navigationTitle("Providers")
                .navigationDestination(for: ProviderID.self) { id in
                    ProviderDetailView(model: model, providerID: id)
                }
            }
            .tabItem {
                Label("Providers", systemImage: "cloud")
            }
            .tag(CompactNavTab.providers)

            NavigationStack {
                VideoLabView(model: model)
            }
            .tabItem {
                Label("Video Lab", systemImage: "sparkles.tv")
            }
            .tag(CompactNavTab.videoLab)

            NavigationStack {
                SettingsView(model: model)
            }
            .tabItem {
                Label("Settings", systemImage: "gearshape")
            }
            .tag(CompactNavTab.settings)
        }
        .tabViewStyle(.sidebarAdaptable)
        .modifier(CompactTabBarMinimizeModifier())
    }
    #endif

    @ViewBuilder
    private func detailContent(for tab: AppNavigationTab) -> some View {
        switch tab {
        case .home:
            HomeHubView(model: model)
        case let .provider(id):
            ProviderDetailView(model: model, providerID: id)
        case .videoLab:
            VideoLabView(model: model)
        case .settings:
            SettingsView(model: model)
        }
    }

    private func sidebarRow(for provider: any StreamingProvider) -> some View {
        let tab = AppNavigationTab.provider(provider.descriptor.id)
        return Button {
            model.selectedTab = tab
        } label: {
            providerRowLabel(provider)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowBackground(model.selectedTab == tab ? Color.accentColor.opacity(0.18) : nil)
    }

    private func providerRowLabel(_ provider: any StreamingProvider) -> some View {
        HStack(spacing: 10) {
            ProviderBrandIcon(providerID: provider.descriptor.id, size: 22)
            Text(provider.descriptor.displayName)
                .lineLimit(1)
            Spacer()
            if provider.authState.isSignedIn {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .font(.caption)
            }
        }
    }
}

#if os(iOS)
private struct CompactTabBarMinimizeModifier: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.tabBarMinimizeBehavior(.onScrollDown)
        } else {
            content
        }
    }
}
#endif
