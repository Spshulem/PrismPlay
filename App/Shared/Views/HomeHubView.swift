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
                heroBanner
                capabilitiesStrip
                if !model.favoriteItems.isEmpty {
                    favoritesSection
                }
                providerGridSection(title: "Streaming Engines", providers: model.registry.providers)
            }
            .padding()
        }
        .navigationTitle("PrismPlay Hub")
    }

    private var heroBanner: some View {
        VStack(alignment: .leading, spacing: 14) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 16) {
                    heroHeading
                    Spacer(minLength: 12)
                    heroCTA
                }
                VStack(alignment: .leading, spacing: 12) {
                    heroHeading
                    heroCTA
                }
            }

            PrismGlassGroup(spacing: 8) {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: 8)], alignment: .leading, spacing: 8) {
                    PrismStatusBadge(
                        "Display: \(model.hardwareCapabilities.maxDisplayRefreshRate) Hz",
                        systemImage: "gauge.with.dots.needle.67percent"
                    )
                    PrismStatusBadge(
                        model.hardwareCapabilities.supportsHDRDisplay ? "EDR HDR Ready" : "SDR Display",
                        systemImage: "sun.max.fill",
                        tint: model.hardwareCapabilities.supportsHDRDisplay ? .orange : .secondary
                    )
                    PrismStatusBadge(
                        model.hardwareCapabilities.supportsMetalFX ? "MetalFX Ready" : "Direct Metal",
                        systemImage: "wand.and.stars",
                        tint: .purple
                    )
                    PrismStatusBadge(
                        model.inputHub.connectedControllerNames.first ?? "Controllers: \(model.inputHub.connectedControllers.count)",
                        systemImage: "gamecontroller",
                        tint: model.inputHub.connectedControllers.isEmpty ? .secondary : .green
                    )
                }
            }
        }
        .padding(18)
        .prismGlassCard(cornerRadius: 20)
    }

    private var heroHeading: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Display-Matched · Up to 5K 120Hz")
                .font(.title2.bold())
            Text("100% MIT/Apache-2.0 unified streaming client with VideoToolbox Main10/AV1, Metal EDR, MetalFX, and GameController haptics.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }

    private var heroCTA: some View {
        Button {
            model.startSelfTest()
        } label: {
            Label("Run Display HDR Test", systemImage: "play.display")
        }
        .prismProminentGlassButton()
    }

    private var capabilitiesStrip: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Target Pipeline")
                .font(.headline)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 12)], spacing: 12) {
                metricBox("Resolution", value: model.qualityConfig.effectiveResolutionSummary)
                metricBox("Frame Rate", value: model.qualityConfig.frameRate.displayName)
                metricBox("Color", value: model.qualityConfig.effectiveColorSummary)
                metricBox("Bitrate Cap", value: "\(model.qualityConfig.maxBitrateMbps) Mbps")
            }
        }
    }

    private var favoritesSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Pinned Favorites")
                .font(.headline)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(model.favoriteItems) { item in
                        Button {
                            Task { await model.startStream(providerID: item.providerID, item: item) }
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: "star.fill")
                                    .foregroundStyle(.yellow)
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
                            .prismGlassCard(cornerRadius: 14, interactive: true)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private func providerGridSection(title: String, providers: [any StreamingProvider]) -> some View {
        #if os(iOS)
        let minCardWidth: CGFloat = sizeClass == .compact ? 280 : 250
        #else
        let minCardWidth: CGFloat = 250
        #endif
        return VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .font(.headline)

            LazyVGrid(columns: [GridItem(.adaptive(minimum: minCardWidth), spacing: 14)], spacing: 14) {
                ForEach(providers, id: \.descriptor.id) { provider in
                    providerNavigationTarget(for: provider)
                }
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
        #endif
    }

    private func providerCard(_ provider: any StreamingProvider) -> some View {
        let d = provider.descriptor
        let accent = Color(hex: d.accentHex)
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(systemName: d.sfSymbolName)
                    .font(.title2)
                    .foregroundStyle(accent)
                Spacer()
                Text(d.shortTag)
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .prismGlassPill()
            }
            Text(d.displayName)
                .font(.headline)
            Text(d.subtitle)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
            HStack {
                Circle()
                    .fill(provider.authState.isSignedIn ? .green : .secondary.opacity(0.4))
                    .frame(width: 8, height: 8)
                Text(provider.authState.statusLabel)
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
        .prismGlassCard(cornerRadius: 16, tint: accent, interactive: true)
    }

    private func metricBox(_ title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .prismGlassCard(cornerRadius: 12)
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
