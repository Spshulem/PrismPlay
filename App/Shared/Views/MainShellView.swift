import PrismCore
import SwiftUI

public struct MainShellView: View {
    @Bindable var model: AppViewModel
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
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
        .sheet(item: $model.activeDeviceCodePrompt) { prompt in
            DeviceCodeAuthSheet(
                prompt: prompt,
                onCancel: { model.cancelDeviceCodeSignIn() }
            )
        }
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
            get: { model.isPresentingStream },
            set: { if !$0 { Task { await model.stopActiveStream() } } }
        )) {
            StreamSessionView(model: model)
        }
        #endif
    }

    private var splitShell: some View {
        NavigationSplitView {
            List {
                Section("Overview") {
                    navButton("Home Hub", systemImage: "square.grid.2x2", tab: .home)
                    navButton("5K / HDR Video Lab", systemImage: "sparkles.tv", tab: .videoLab)
                }

                Section("Ready Providers") {
                    ForEach(model.registry.readyProviders, id: \.descriptor.id) { provider in
                        sidebarRow(for: provider)
                    }
                }

                Section("Clean-Room Roadmap") {
                    ForEach(model.registry.roadmapProviders, id: \.descriptor.id) { provider in
                        sidebarRow(for: provider)
                    }
                }

                Section("App") {
                    navButton("Settings & Licenses", systemImage: "gearshape", tab: .settings)
                }
            }
            .navigationTitle("PrismPlay")
        } detail: {
            detailContent(for: model.selectedTab)
        }
    }

    private func navButton(_ title: String, systemImage: String, tab: AppNavigationTab) -> some View {
        Button {
            model.selectedTab = tab
        } label: {
            Label(title, systemImage: systemImage)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(.plain)
        .listRowBackground(model.selectedTab == tab ? Color.accentColor.opacity(0.18) : nil)
    }

    #if os(iOS)
    private var compactTabShell: some View {
        TabView(selection: $model.selectedTab) {
            NavigationStack {
                HomeHubView(model: model)
            }
            .tabItem {
                Label("Home", systemImage: "square.grid.2x2")
            }
            .tag(AppNavigationTab.home)

            NavigationStack {
                List {
                    Section("Ready Now") {
                        ForEach(model.registry.readyProviders, id: \.descriptor.id) { provider in
                            NavigationLink {
                                ProviderDetailView(model: model, providerID: provider.descriptor.id)
                            } label: {
                                providerRowLabel(provider)
                            }
                        }
                    }
                    Section("Clean-Room Roadmap") {
                        ForEach(model.registry.roadmapProviders, id: \.descriptor.id) { provider in
                            NavigationLink {
                                ProviderDetailView(model: model, providerID: provider.descriptor.id)
                            } label: {
                                providerRowLabel(provider)
                            }
                        }
                    }
                }
                .navigationTitle("Providers")
            }
            .tabItem {
                Label("Providers", systemImage: "cloud")
            }
            .tag(AppNavigationTab.provider(.geforceNow))

            NavigationStack {
                VideoLabView(model: model)
            }
            .tabItem {
                Label("Video Lab", systemImage: "sparkles.tv")
            }
            .tag(AppNavigationTab.videoLab)

            NavigationStack {
                SettingsView(model: model)
            }
            .tabItem {
                Label("Settings", systemImage: "gearshape")
            }
            .tag(AppNavigationTab.settings)
        }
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
        HStack {
            Label(provider.descriptor.displayName, systemImage: provider.descriptor.sfSymbolName)
            Spacer()
            if provider.authState.isSignedIn {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .font(.caption)
            } else if provider.descriptor.maturity == .roadmapStub {
                Text(provider.descriptor.roadmapMilestone ?? "Soon")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }
}
