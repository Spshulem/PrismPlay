import PrismCore
import SwiftUI

public struct ProviderDetailView: View {
    @Bindable var model: AppViewModel
    public let providerID: ProviderID

    public init(model: AppViewModel, providerID: ProviderID) {
        self.model = model
        self.providerID = providerID
    }

    public var body: some View {
        if let provider = model.registry.provider(for: providerID) {
            content(provider)
                .navigationTitle(provider.descriptor.displayName)
                .task(id: providerID) {
                    if provider.authState.isSignedIn, (model.catalogsByProvider[providerID] ?? []).isEmpty {
                        await model.refreshCatalog(for: providerID)
                    }
                }
        } else {
            ContentUnavailableView("Provider Unavailable", systemImage: "exclamationmark.triangle")
        }
    }

    @ViewBuilder
    private func content(_ provider: any StreamingProvider) -> some View {
        let d = provider.descriptor
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                headerCard(provider)

                if d.maturity == .roadmapStub {
                    roadmapCard(provider)
                } else if !provider.authState.isSignedIn {
                    signedOutPrompt(provider)
                } else {
                    catalogSection(provider)
                }
            }
            .padding()
        }
    }

    private func headerCard(_ provider: any StreamingProvider) -> some View {
        let d = provider.descriptor
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 14) {
                Image(systemName: d.sfSymbolName)
                    .font(.largeTitle)
                    .foregroundStyle(Color(hex: d.accentHex))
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
                    .buttonStyle(.bordered)
                }
            }

            HStack(spacing: 10) {
                Text(provider.authState.statusLabel)
                    .font(.caption)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(.quaternary, in: Capsule())
                Text(d.maxResolutionLabel)
                    .font(.caption)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(.quaternary, in: Capsule())
                Spacer()
                if d.maturity == .ready, !provider.authState.isSignedIn {
                    if d.supportsWebOAuth {
                        Button("Web Sign-In") {
                            Task { await model.signInWeb(for: providerID) }
                        }
                        .buttonStyle(.bordered)
                    }
                    if d.supportsDeviceCodeAuth {
                        Button("Code / QR Sign-In") {
                            Task { await model.startDeviceCodeSignIn(for: providerID) }
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
            }

            Text(d.disclaimer)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(16)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
    }

    private func roadmapCard(_ provider: any StreamingProvider) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("\(provider.descriptor.roadmapMilestone ?? "Upcoming") — Clean-Room MIT/Apache Blueprint", systemImage: "hammer.circle")
                .font(.headline)
            Text("This provider module is cleanly isolated under PrismCore's StreamingProvider protocol and reserved for a 100% clean-room MIT/Apache-2.0 implementation so PrismPlay remains App Store license-compliant (zero GPL/AGPL code).")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Button("Test Shared 5K/120Hz HDR Metal Pipeline Now") {
                model.startSelfTest()
            }
            .buttonStyle(.borderedProminent)
        }
        .padding(16)
        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 16))
    }

    private func signedOutPrompt(_ provider: any StreamingProvider) -> some View {
        ContentUnavailableView {
            Label("Sign In Required", systemImage: "person.crop.circle.badge.questionmark")
        } description: {
            Text("Sign in with your own \(provider.descriptor.displayName) account to load your playable library or consoles.")
        } actions: {
            if provider.descriptor.supportsDeviceCodeAuth {
                Button("Sign In with Code / QR") {
                    Task { await model.startDeviceCodeSignIn(for: providerID) }
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 240)
    }

    @ViewBuilder
    private func catalogSection(_ provider: any StreamingProvider) -> some View {
        let items = model.catalogsByProvider[providerID] ?? []
        let isLoading = model.loadingProviders.contains(providerID)

        VStack(alignment: .leading, spacing: 12) {
            HStack {
                TextField(
                    provider.descriptor.supportsConsoleTargets ? "Filter consoles…" : "Search catalog…",
                    text: Binding(
                        get: { model.searchQueries[providerID] ?? "" },
                        set: { model.searchQueries[providerID] = $0 }
                    )
                )
                .textFieldStyle(.roundedBorder)
                .onSubmit {
                    Task { await model.refreshCatalog(for: providerID) }
                }

                Button {
                    Task { await model.refreshCatalog(for: providerID) }
                } label: {
                    if isLoading {
                        ProgressView().controlSize(.small)
                    } else {
                        Label("Refresh", systemImage: "arrow.clockwise")
                    }
                }
                .buttonStyle(.bordered)
            }

            if items.isEmpty && !isLoading {
                ContentUnavailableView(
                    provider.descriptor.supportsConsoleTargets ? "No Consoles Found" : "No Titles Loaded",
                    systemImage: "tray",
                    description: Text("Tap Refresh to load available targets from your account.")
                )
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 14)], spacing: 14) {
                    ForEach(items) { item in
                        catalogCard(item)
                    }
                }
            }
        }
    }

    private func catalogCard(_ item: CatalogItem) -> some View {
        VStack(alignment: .leading, spacing: 10) {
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
                .clipShape(RoundedRectangle(cornerRadius: 10))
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
            .buttonStyle(.borderedProminent)
        }
        .padding(12)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
    }
}
