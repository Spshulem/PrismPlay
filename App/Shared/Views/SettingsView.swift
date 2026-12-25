import PrismCore
import StoreKit
import SwiftUI
#if os(macOS)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif

public struct SettingsView: View {
    @Bindable var model: AppViewModel
    @Environment(\.purchase) private var purchase
    @State private var syncBundleText = ""
    @State private var syncStatusMessage: String?

    public init(model: AppViewModel) {
        self.model = model
    }

    public var body: some View {
        Form {
            aboutSection
            tipJarSection
            setupAndServicesSection
            connectedAccountsSection
            crossDeviceSyncSection
            disclaimersSection
            licensesSection
        }
        #if !os(tvOS)
        .formStyle(.grouped)
        #endif
        .navigationTitle("Settings & About")
        .task {
            if !model.tipJar.hasLoadedProducts {
                await model.tipJar.loadProducts()
            }
        }
    }

    // MARK: - About

    private var aboutSection: some View {
        Section("About") {
            HStack(alignment: .center, spacing: 14) {
                AppIconThumbnail(size: 58)

                VStack(alignment: .leading, spacing: 4) {
                    Text(AppBrandInfo.appName)
                        .font(.headline)

                    Text(AppBrandInfo.developerName)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)

                    HStack(spacing: 8) {
                        Text(AppBrandInfo.versionDisplay)
                            .font(.caption)
                            .foregroundStyle(.secondary)

                        PrismStatusBadge(
                            AppBrandInfo.licenseSummary,
                            systemImage: "checkmark.seal.fill",
                            tint: .blue
                        )
                    }
                }
            }
            .padding(.vertical, 4)

            Text("\(AppBrandInfo.appName) is a free, open-source cloud and remote game streaming client built for iPhone, iPad, Mac, and Apple Vision Pro—with zero subscriptions, zero ads, and zero telemetry.")
                .font(.callout)
                .foregroundStyle(.secondary)

            Button {
                model.presentFeedbackSheet()
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "bubble.left.and.text.bubble.right")
                        .font(.body.weight(.medium))
                        .foregroundStyle(.tint)
                        .frame(width: 24)

                    VStack(alignment: .leading, spacing: 2) {
                        Text("Send Feedback")
                            .foregroundStyle(.primary)
                        Text("Report bugs or suggest features to Context Limit")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }

                    Spacer()

                    Image(systemName: "paperplane")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }
            #if !os(tvOS)
            .buttonStyle(.plain)
            #endif

            #if !os(tvOS)
            externalLinkRow(
                title: "Rate \(AppBrandInfo.appName) on the App Store",
                subtitle: "Leave a review to help others find the app",
                systemImage: "star.bubble",
                destination: AppBrandInfo.appStoreWriteReviewURL
            )
            #endif

            externalLinkRow(
                title: "Source Code on GitHub",
                subtitle: AppBrandInfo.repositoryDisplayPath,
                systemImage: "chevron.left.forwardslash.chevron.right",
                destination: AppBrandInfo.repositoryURL
            )

            externalLinkRow(
                title: "Public GitHub Issues",
                subtitle: "Open or track issues on GitHub",
                systemImage: "exclamationmark.bubble",
                destination: AppBrandInfo.issuesURL
            )

            externalLinkRow(
                title: "Privacy Policy",
                subtitle: "Local-only credentials, zero tracking",
                systemImage: "hand.raised",
                destination: AppBrandInfo.privacyPolicyURL
            )
        }
    }

    @ViewBuilder
    private func externalLinkRow(
        title: String,
        subtitle: String,
        systemImage: String,
        destination: URL
    ) -> some View {
        #if os(tvOS)
        VStack(alignment: .leading, spacing: 2) {
            Label(title, systemImage: systemImage)
            Text(destination.absoluteString)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        #else
        Link(destination: destination) {
            HStack(spacing: 12) {
                Image(systemName: systemImage)
                    .font(.body.weight(.medium))
                    .foregroundStyle(.tint)
                    .frame(width: 24)

                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .foregroundStyle(.primary)
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer()

                Image(systemName: "arrow.up.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
        }
        #endif
    }

    // MARK: - Tip Jar (StoreKit 2)

    private var tipJarSection: some View {
        Section {
            Text("Every feature in \(AppBrandInfo.appName) is 100% free and open source forever. If the app has been helpful and you want to support ongoing development, you can leave an optional tip.")
                .font(.callout)
                .foregroundStyle(.secondary)

            if model.tipJar.thankYouMessage != nil || model.tipJar.tipsGivenCount > 0 {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "heart.circle.fill")
                        .font(.title3)
                        .foregroundStyle(.pink)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(model.tipJar.thankYouMessage ?? "Thank you for supporting independent open-source development!")
                            .font(.subheadline.weight(.medium))
                        if model.tipJar.tipsGivenCount > 1 {
                            Text("Tips sent on this device: \(model.tipJar.tipsGivenCount)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(.vertical, 2)
            }

            if let statusMessage = model.tipJar.statusMessage {
                Text(statusMessage)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if let errorMessage = model.tipJar.errorMessage {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(errorMessage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Dismiss") {
                        model.tipJar.errorMessage = nil
                    }
                    .font(.caption.weight(.medium))
                }
            }

            if model.tipJar.isLoading && !model.tipJar.hasLoadedProducts {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("Loading Tip Jar…")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            } else {
                ForEach(AppBrandInfo.tipTiers) { tier in
                    tipTierRow(tier)
                }

                if !model.tipJar.hasLoadedProducts {
                    HStack {
                        Text("Tip Jar activates automatically on TestFlight and App Store builds.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button {
                            Task { await model.tipJar.loadProducts() }
                        } label: {
                            Label("Reload", systemImage: "arrow.clockwise")
                                .font(.caption.weight(.medium))
                        }
                        .prismSecondaryGlassButton()
                    }
                }
            }
        } header: {
            Text("Tip the Developer")
        } footer: {
            Text("Tips are completely voluntary, processed securely through Apple In-App Purchase, and never unlock or gate any features.")
        }
    }

    @ViewBuilder
    private func tipTierRow(_ tier: TipTier) -> some View {
        let product = model.tipJar.product(for: tier)
        let isPurchasingThis = model.tipJar.purchasingProductID == tier.id
        let isAnyPurchasing = model.tipJar.purchasingProductID != nil
        let accent = color(for: tier.accent)

        HStack(spacing: 12) {
            Image(systemName: tier.sfSymbol)
                .font(.title3)
                .foregroundStyle(accent)
                .frame(width: 30)

            VStack(alignment: .leading, spacing: 2) {
                Text(product?.displayName ?? tier.title)
                    .font(.subheadline.weight(.semibold))
                Text(product?.description ?? tier.subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            if let product {
                if isPurchasingThis {
                    ProgressView()
                        .padding(.horizontal, 12)
                } else if tier.isFeatured {
                    Button(product.displayPrice) {
                        Task {
                            await model.tipJar.purchase(product) {
                                try await purchase(product)
                            }
                        }
                    }
                    .prismProminentGlassButton()
                    .disabled(isAnyPurchasing)
                } else {
                    Button(product.displayPrice) {
                        Task {
                            await model.tipJar.purchase(product) {
                                try await purchase(product)
                            }
                        }
                    }
                    .prismSecondaryGlassButton()
                    .disabled(isAnyPurchasing)
                }
            } else {
                PrismStatusBadge(tier.fallbackPriceLabel, tint: .secondary)
            }
        }
        .padding(.vertical, 2)
    }

    private func color(for accent: TipTier.Accent) -> Color {
        switch accent {
        case .warmAmber:
            .orange
        case .rose:
            .pink
        case .indigo:
            .indigo
        }
    }

    // MARK: - Services & Onboarding

    private var setupAndServicesSection: some View {
        Section("Services & Setup") {
            Button {
                model.presentOnboarding(startingAt: .services)
            } label: {
                HStack {
                    Label("Choose Active Services", systemImage: "slider.horizontal.3")
                    Spacer()
                    PrismStatusBadge(
                        "\(model.visibleProviders.count) of \(model.registry.providers.count)",
                        tint: .accentColor
                    )
                }
            }

            Button {
                model.presentOnboarding(startingAt: .welcome)
            } label: {
                Label("Show Welcome & Setup Guide", systemImage: "hand.wave")
            }

            #if os(tvOS)
            Button {
                model.isShowingTVPairingSheet = true
            } label: {
                Label("Pair with iPhone / Mac (QR Code)", systemImage: "iphone.and.arrow.forward.inward")
            }
            #else
            Button {
                model.isShowingPhoneToTVSheet = true
            } label: {
                Label("Send Accounts to Apple TV", systemImage: "appletv.fill")
            }
            #endif
        }
    }

    // MARK: - Connected Accounts & Hosts

    private var connectedAccountsSection: some View {
        Section("Connected Accounts & Hosts") {
            ForEach(model.registry.providers, id: \.descriptor.id) { provider in
                ViewThatFits(in: .horizontal) {
                    HStack {
                        HStack(spacing: 10) {
                            ProviderBrandIcon(providerID: provider.descriptor.id, size: 22)
                            Text(provider.descriptor.displayName)
                        }
                        Spacer()
                        accountRowStatus(provider)
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 10) {
                            ProviderBrandIcon(providerID: provider.descriptor.id, size: 22)
                            Text(provider.descriptor.displayName)
                        }
                        .font(.subheadline.weight(.medium))
                        HStack {
                            accountRowStatus(provider)
                        }
                    }
                }
            }
        }
    }

    // MARK: - Cross-Device Sync

    private var crossDeviceSyncSection: some View {
        Section("Cross-Device Sync (Linux / Windows / Android / Apple)") {
            Text("Export or import Favorites, Hosts, Stream Settings, and Per-Game Profiles across your non-Apple and Apple devices.")
                .font(.caption)
                .foregroundStyle(.secondary)

            HStack(spacing: 12) {
                Button {
                    let json = model.exportSyncBundleJSON()
                    syncBundleText = json
                    #if os(macOS)
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(json, forType: .string)
                    #elseif canImport(UIKit) && !os(tvOS)
                    UIPasteboard.general.string = json
                    #endif
                    syncStatusMessage = "Exported sync bundle JSON and copied to clipboard."
                } label: {
                    Label("Export Sync JSON", systemImage: "square.and.arrow.up")
                }

                #if !os(tvOS)
                Button {
                    switch model.importSyncBundleJSON(syncBundleText) {
                    case let .success(added):
                        syncStatusMessage = "Imported bundle (\(added) new favorites merged)."
                    case let .failure(error):
                        syncStatusMessage = "Import failed: \(error.localizedDescription)"
                    }
                } label: {
                    Label("Import Sync JSON", systemImage: "square.and.arrow.down")
                }
                .disabled(syncBundleText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                #endif
            }

            #if !os(tvOS)
            TextEditor(text: $syncBundleText)
                .font(.caption.monospaced())
                .frame(minHeight: 84, maxHeight: 140)
            #endif

            if let msg = syncStatusMessage {
                Text(msg)
                    .font(.caption)
                    .foregroundStyle(.tint)
            }
        }
    }

    // MARK: - Disclaimers & Privacy

    private var disclaimersSection: some View {
        Section("Disclaimers & Privacy") {
            disclaimerRow(
                title: "Independent & Unaffiliated",
                bodyText: "\(AppBrandInfo.appName) is an independent open-source client. It is not affiliated with, endorsed by, or sponsored by NVIDIA, Microsoft, Sony Interactive Entertainment, Amazon, or Boosteroid. All product names, trademarks, and service marks belong to their respective owners."
            )

            disclaimerRow(
                title: "Bring Your Own Accounts & Consoles",
                bodyText: "You sign in directly with your own legitimate streaming subscriptions or pair with consoles and PCs you own. \(AppBrandInfo.appName) does not host, bundle, resell, or redistribute any games or streams."
            )

            disclaimerRow(
                title: "On-Device Privacy",
                bodyText: "Credentials and pairing keys are stored locally in Apple Keychain on your device and are sent only to the services you connect to. There are no automatic telemetry collectors, third-party analytics SDKs, or background tracking—and optional feedback is transmitted only when you explicitly submit the Send Feedback form."
            )

            disclaimerRow(
                title: "Open-Source Clean-Room Code",
                bodyText: "Licensed under permissive MIT / Apache-2.0 / BSD-3 terms with full third-party attribution."
            )
        }
    }

    private func disclaimerRow(title: String, bodyText: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.subheadline.weight(.medium))
            Text(bodyText)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }

    // MARK: - Licenses

    private var licensesSection: some View {
        Section("Legal & Licenses") {
            NavigationLink {
                OpenSourceLicensesView(noticesText: loadNoticesText())
            } label: {
                Label("Open-Source Licenses & Notices", systemImage: "doc.text")
            }
        }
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
        let combined = [license, notices].compactMap { $0 }.joined(separator: "\n\n---\n\n")
        return combined.isEmpty ? "MIT License — see \(AppBrandInfo.repositoryDisplayPath)." : combined
    }
}

struct AppIconThumbnail: View {
    let size: CGFloat

    var body: some View {
        Group {
            if let image = loadBundleIconImage() {
                image
                    .resizable()
                    .scaledToFill()
            } else {
                ZStack {
                    LinearGradient(
                        colors: [.blue, .indigo, .cyan],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    Image(systemName: "cube.transparent.fill")
                        .font(.system(size: size * 0.48, weight: .semibold))
                        .foregroundStyle(.white)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.22, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: size * 0.22, style: .continuous)
                .strokeBorder(.white.opacity(0.18), lineWidth: 0.75)
        }
    }

    private func loadBundleIconImage() -> Image? {
        #if os(macOS)
        if let nsImage = NSApplication.shared.applicationIconImage {
            return Image(nsImage: nsImage)
        }
        return nil
        #elseif canImport(UIKit)
        if let iconsDict = Bundle.main.infoDictionary?["CFBundleIcons"] as? [String: Any],
           let primary = iconsDict["CFBundlePrimaryIcon"] as? [String: Any],
           let files = primary["CFBundleIconFiles"] as? [String],
           let name = files.last,
           let uiImage = UIImage(named: name)
        {
            return Image(uiImage: uiImage)
        }
        if let uiImage = UIImage(named: "AppIcon") {
            return Image(uiImage: uiImage)
        }
        return nil
        #else
        return nil
        #endif
    }
}

private struct OpenSourceLicensesView: View {
    let noticesText: String

    var body: some View {
        ScrollView {
            Text(noticesText)
                .font(.caption.monospaced())
                .frame(maxWidth: .infinity, alignment: .leading)
                #if !os(tvOS)
                .textSelection(.enabled)
                #endif
                .padding()
        }
        .navigationTitle("Open-Source Licenses")
    }
}
