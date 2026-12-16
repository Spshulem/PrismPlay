import PrismCore
import SwiftUI

public struct SettingsView: View {
    @Bindable var model: AppViewModel

    public init(model: AppViewModel) {
        self.model = model
    }

    public var body: some View {
        Form {
            Section("Connected Accounts & Hosts") {
                ForEach(model.registry.providers, id: \.descriptor.id) { provider in
                    ViewThatFits(in: .horizontal) {
                        HStack {
                            Label(provider.descriptor.displayName, systemImage: provider.descriptor.sfSymbolName)
                            Spacer()
                            accountRowStatus(provider)
                        }
                        VStack(alignment: .leading, spacing: 8) {
                            Label(provider.descriptor.displayName, systemImage: provider.descriptor.sfSymbolName)
                                .font(.subheadline.weight(.medium))
                            HStack {
                                accountRowStatus(provider)
                            }
                        }
                    }
                }
            }

            Section("App Store & Trademark Notice") {
                Text("PrismPlay is a free, independent, open-source cloud and remote game streaming client licensed under the MIT License. It is not affiliated with, endorsed by, or sponsored by NVIDIA, Microsoft, Sony, Amazon, or Boosteroid. Users authenticate exclusively with their own legitimate accounts.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Open Source Licenses (MIT / Apache-2.0 / BSD-3)") {
                ScrollView {
                    Text(loadNoticesText())
                        .font(.caption.monospaced())
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                }
                .frame(minHeight: 260)
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Settings & Licenses")
    }

    @ViewBuilder
    private func accountRowStatus(_ provider: any StreamingProvider) -> some View {
        let isWebPortalOnly = !provider.descriptor.supportsCatalog
            && ProviderWebPortalConfig.url(for: provider.descriptor.id) != nil
        let pairedHosts = (provider as? any HostManagementCapability)?.knownHosts.filter(\.isPaired) ?? []

        if isWebPortalOnly {
            PrismStatusBadge("Web Portal", systemImage: "globe", tint: .blue)
        } else if !pairedHosts.isEmpty && !provider.authState.isSignedIn {
            PrismStatusBadge("\(pairedHosts.count) Paired", systemImage: "checkmark.seal.fill", tint: .green)
        } else {
            PrismStatusBadge(
                provider.authState.statusLabel,
                systemImage: provider.authState.isSignedIn ? "checkmark.circle.fill" : "circle.dashed",
                tint: provider.authState.isSignedIn ? .green : .secondary
            )
        }
        if provider.authState.isSignedIn {
            Button("Sign Out", role: .destructive) {
                Task { await model.signOut(for: provider.descriptor.id) }
            }
            .prismSecondaryGlassButton()
        }
    }

    private func loadNoticesText() -> String {
        let notices = Bundle.main.url(forResource: "THIRD_PARTY_NOTICES", withExtension: "md")
            .flatMap { try? String(contentsOf: $0, encoding: .utf8) }
        let license = Bundle.main.url(forResource: "LICENSE", withExtension: nil)
            .flatMap { try? String(contentsOf: $0, encoding: .utf8) }
        return [license, notices].compactMap { $0 }.joined(separator: "\n\n---\n\n")
    }
}
