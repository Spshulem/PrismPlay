#if os(tvOS)
import PrismCore
import PrismMedia
import SwiftUI

public struct TVMainShellView: View {
    @Bindable var model: AppViewModel

    public init(model: AppViewModel) {
        self.model = model
    }

    public var body: some View {
        TabView {
            NavigationStack {
                tvHomeView
                    .navigationDestination(for: ProviderID.self) { id in
                        ProviderDetailView(model: model, providerID: id)
                    }
            }
            .tabItem {
                Label("Home", systemImage: "house.fill")
            }

            NavigationStack {
                tvServicesView
                    .navigationDestination(for: ProviderID.self) { id in
                        ProviderDetailView(model: model, providerID: id)
                    }
            }
            .tabItem {
                Label("Services", systemImage: "gamecontroller.fill")
            }

            NavigationStack {
                VideoLabView(model: model)
            }
            .tabItem {
                Label("Video & Input", systemImage: "sparkles.tv")
            }

            NavigationStack {
                SettingsView(model: model)
            }
            .tabItem {
                Label("Settings", systemImage: "gearshape.fill")
            }
        }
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
        .sheet(isPresented: $model.isShowingTVPairingSheet) {
            TVPhonePairingSheet(model: model)
        }
        .sheet(item: $model.activeHostManagementProviderID) { providerID in
            if let hostProvider = model.registry.provider(for: providerID) as? any HostManagementCapability {
                HostPairingSheet(model: model, provider: hostProvider)
            }
        }
        .alert("Notice", isPresented: Binding(
            get: { model.lastErrorMessage != nil },
            set: { if !$0 { model.lastErrorMessage = nil } }
        )) {
            Button("OK", role: .cancel) { model.lastErrorMessage = nil }
        } message: {
            Text(model.lastErrorMessage ?? "")
        }
        .fullScreenCover(isPresented: Binding(
            get: { model.isPresentingStream },
            set: { presented in
                if !presented && model.isPresentingStream {
                    Task { await model.stopActiveStream() }
                }
            }
        )) {
            StreamSessionView(model: model)
        }
    }

    private var tvHomeView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 36) {
                HStack(spacing: 18) {
                    AppIconThumbnail(size: 72)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(AppBrandInfo.appName)
                            .font(.largeTitle.bold())
                        Text("4K · 120Hz · HDR10 Cloud & Console Streaming for Apple TV")
                            .font(.headline)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button {
                        model.isShowingTVPairingSheet = true
                    } label: {
                        Label("Pair with Phone", systemImage: "iphone.and.arrow.forward.inward")
                    }
                    .buttonStyle(.borderedProminent)
                }
                .focusSection()

                if !model.visibleRecentItems.isEmpty {
                    tvItemShelf(title: "Recently Played", items: model.visibleRecentItems, symbol: "clock.arrow.circlepath", tint: .cyan)
                }

                if !model.visibleFavoriteItems.isEmpty {
                    tvItemShelf(title: "Favorites", items: model.visibleFavoriteItems, symbol: "star.fill", tint: .yellow)
                }

                VStack(alignment: .leading, spacing: 18) {
                    Text("Streaming Services")
                        .font(.title2.bold())

                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 340), spacing: 28)], spacing: 28) {
                        ForEach(model.visibleProviders, id: \.descriptor.id) { provider in
                            NavigationLink(value: provider.descriptor.id) {
                                tvProviderCard(provider)
                            }
                            .buttonStyle(.card)
                        }
                    }
                }
            }
            .padding(48)
        }
    }

    private var tvServicesView: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 360), spacing: 28)], spacing: 28) {
                ForEach(model.registry.providers, id: \.descriptor.id) { provider in
                    NavigationLink(value: provider.descriptor.id) {
                        tvProviderCard(provider)
                    }
                    .buttonStyle(.card)
                }
            }
            .padding(48)
        }
        .navigationTitle("All Services")
    }

    private func tvItemShelf(title: String, items: [CatalogItem], symbol: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(title)
                .font(.title2.bold())
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 36) {
                    ForEach(items) { item in
                        Button {
                            Task { await model.startStream(providerID: item.providerID, item: item) }
                        } label: {
                            VStack(alignment: .leading, spacing: 10) {
                                HStack {
                                    Image(systemName: symbol)
                                        .foregroundStyle(tint)
                                    Spacer()
                                    Image(systemName: "play.circle.fill")
                                        .foregroundStyle(.tint)
                                }
                                .font(.title3)
                                Text(item.title)
                                    .font(.headline)
                                    .lineLimit(1)
                                Text(item.subtitle)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            .padding(20)
                            .frame(width: 310, alignment: .leading)
                        }
                        .buttonStyle(.card)
                    }
                }
                .padding(.vertical, 26)
                .padding(.horizontal, 14)
            }
            .focusSection()
        }
    }

    private func tvProviderCard(_ provider: any StreamingProvider) -> some View {
        let d = provider.descriptor
        let pairedCount = (provider as? any HostManagementCapability)?.knownHosts.filter(\.isPaired).count ?? 0
        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                ProviderBrandIcon(providerID: d.id, size: 52)
                Spacer()
                Text(d.shortTag)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            Text(d.displayName)
                .font(.title3.bold())
                .lineLimit(1)
            Text(d.subtitle)
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(2)
            HStack {
                Circle()
                    .fill((provider.authState.isSignedIn || pairedCount > 0) ? Color.green : Color.secondary.opacity(0.4))
                    .frame(width: 10, height: 10)
                Text(pairedCount > 0 && !provider.authState.isSignedIn ? "\(pairedCount) Paired" : provider.authState.statusLabel)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Text(d.maxResolutionLabel)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(22)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
#endif
