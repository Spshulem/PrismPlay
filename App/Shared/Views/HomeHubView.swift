import PrismCore
import PrismMedia
import SwiftUI

public struct HomeHubView: View {
    @Bindable var model: AppViewModel

    public init(model: AppViewModel) {
        self.model = model
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                heroBanner
                capabilitiesStrip
                providerGridSection(title: "Active Streaming Engines", providers: model.registry.readyProviders)
                providerGridSection(title: "Clean-Room Roadmap (MIT / Apache-2.0)", providers: model.registry.roadmapProviders)
            }
            .padding()
        }
        .navigationTitle("PrismPlay Hub")
    }

    private var heroBanner: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Native 5K · 120Hz · 10-bit HDR")
                        .font(.title2.bold())
                    Text("100% MIT/Apache-2.0 unified streaming client with VideoToolbox Main10/AV1, Metal EDR, MetalFX, and GameController haptics.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    model.startSelfTest()
                } label: {
                    Label("Run 5K/120Hz HDR Test", systemImage: "play.display")
                }
                .buttonStyle(.borderedProminent)
            }

            HStack(spacing: 12) {
                pill("Display: \(model.hardwareCapabilities.maxDisplayRefreshRate) Hz", systemImage: "gauge.with.dots.needle.67percent")
                pill(model.hardwareCapabilities.supportsHDRDisplay ? "EDR HDR Ready" : "SDR Display", systemImage: "sun.max.fill")
                pill(model.hardwareCapabilities.supportsMetalFX ? "MetalFX Ready" : "Direct Metal", systemImage: "wand.and.stars")
                pill("Controllers: \(model.inputHub.connectedControllers.count)", systemImage: "gamecontroller")
            }
            .font(.caption)
        }
        .padding(18)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
    }

    private var capabilitiesStrip: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Target Pipeline")
                .font(.headline)
            HStack(spacing: 12) {
                metricBox("Resolution", value: model.qualityConfig.resolution.displayName)
                metricBox("Frame Rate", value: model.qualityConfig.frameRate.displayName)
                metricBox("Color", value: model.qualityConfig.colorMode.displayName)
                metricBox("Bitrate Cap", value: "\(model.qualityConfig.maxBitrateMbps) Mbps")
            }
        }
    }

    private func providerGridSection(title: String, providers: [any StreamingProvider]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .font(.headline)

            LazyVGrid(columns: [GridItem(.adaptive(minimum: 250), spacing: 14)], spacing: 14) {
                ForEach(providers, id: \.descriptor.id) { provider in
                    Button {
                        model.selectedTab = .provider(provider.descriptor.id)
                    } label: {
                        providerCard(provider)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func providerCard(_ provider: any StreamingProvider) -> some View {
        let d = provider.descriptor
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(systemName: d.sfSymbolName)
                    .font(.title2)
                    .foregroundStyle(Color(hex: d.accentHex))
                Spacer()
                Text(d.shortTag)
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(.quaternary, in: Capsule())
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
                Text(d.maturity == .ready ? provider.authState.statusLabel : (d.roadmapMilestone ?? "Roadmap"))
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
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
    }

    private func metricBox(_ title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 12))
    }

    private func pill(_ label: String, systemImage: String) -> some View {
        Label(label, systemImage: systemImage)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(.quaternary, in: Capsule())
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
