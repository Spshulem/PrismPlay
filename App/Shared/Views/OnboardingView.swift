import PrismCore
import PrismMedia
import SwiftUI

public struct OnboardingView: View {
    @Bindable var model: AppViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var currentStep: OnboardingStartStep
    @State private var selectedProviders: Set<ProviderID> = []
    @State private var didInitializeSelection = false

    public init(model: AppViewModel) {
        self.model = model
        self._currentStep = State(initialValue: model.onboardingStartStep)
    }

    public var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                stepIndicatorBar
                    .padding(.horizontal, 20)
                    .padding(.top, 12)
                    .padding(.bottom, 8)

                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        switch currentStep {
                        case .welcome:
                            welcomeStep
                        case .services:
                            servicesStep
                        case .ready:
                            readyStep
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 12)
                }

                bottomActionBar
                    .padding(.horizontal, 20)
                    .padding(.vertical, 14)
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if currentStep == .welcome {
                        Button("Skip") {
                            model.skipOnboarding()
                            dismiss()
                        }
                    } else if model.hasCompletedOnboarding {
                        Button("Cancel") {
                            model.isShowingOnboarding = false
                            dismiss()
                        }
                    }
                }
            }
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
        }
        #if os(macOS) || os(visionOS)
        .frame(minWidth: 560, minHeight: 620)
        #endif
        .onAppear {
            currentStep = model.onboardingStartStep
            if !didInitializeSelection {
                didInitializeSelection = true
                if model.hasCompletedOnboarding || model.onboardingStartStep == .services {
                    selectedProviders = model.enabledProviderIDs
                } else {
                    selectedProviders = []
                }
            }
        }
    }

    // MARK: - Step Indicator

    private var stepIndicatorBar: some View {
        HStack(spacing: 8) {
            stepPill(.welcome, label: "1. Overview")
            stepPill(.services, label: "2. Services")
            stepPill(.ready, label: "3. Setup")
        }
    }

    private func stepPill(_ step: OnboardingStartStep, label: String) -> some View {
        let isActive = currentStep == step
        let isComplete = step.rawValue < currentStep.rawValue
        return Button {
            withAnimation(.snappy) {
                currentStep = step
            }
        } label: {
            Text(label)
                .font(.caption.weight(isActive ? .semibold : .medium))
                .foregroundStyle(isActive ? Color.accentColor : (isComplete ? Color.primary : Color.secondary))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 7)
                .background(
                    isActive
                        ? Color.accentColor.opacity(0.16)
                        : Color.secondary.opacity(0.08),
                    in: Capsule()
                )
        }
        .buttonStyle(.plain)
    }

    // MARK: - Step 1: Welcome

    private var welcomeStep: some View {
        VStack(alignment: .leading, spacing: 20) {
            VStack(spacing: 12) {
                AppIconThumbnail(size: 76)

                Text("Welcome to \(AppBrandInfo.appName)")
                    .font(.title.bold())
                    .multilineTextAlignment(.center)

                Text("One native Apple app to stream your cloud PC libraries and local consoles—free, open source, and built for maximum picture quality.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 8)

            VStack(alignment: .leading, spacing: 14) {
                featureRow(
                    systemImage: "sparkles.tv",
                    tint: .blue,
                    title: "Up to 5K, 120Hz & 10-bit HDR10",
                    detail: "Hardware Metal & VideoToolbox decoding automatically matches your active screen's resolution and refresh rate."
                )

                Divider()

                featureRow(
                    systemImage: "gamecontroller.fill",
                    tint: .purple,
                    title: "Controllers, Haptics & Web Portals",
                    detail: "Play with DualSense, Xbox, MFi gamepads, keyboard & mouse, or an on-screen touch controller—in native catalogs or fullscreen Web Portals."
                )

                Divider()

                featureRow(
                    systemImage: "lock.shield.fill",
                    tint: .green,
                    title: "Your Accounts. Zero Tracking.",
                    detail: "Sign in directly to your own subscriptions or pair consoles on your Wi-Fi. All tokens stay in Apple Keychain on your device."
                )
            }
            .padding(16)
            .prismGlassCard(cornerRadius: 18)
        }
    }

    private func featureRow(systemImage: String, tint: Color, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: systemImage)
                .font(.title2)
                .foregroundStyle(tint)
                .frame(width: 34, height: 34)
                .background(tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - Step 2: Services Selection

    private var servicesStep: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                Text("What Do You Play On?")
                    .font(.title2.bold())

                Text("Pick the cloud services and consoles you want on your Home Hub. Leaving everything unchecked shows all supported options, and you can change this anytime.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 10) {
                Button("Select All") {
                    selectedProviders = Set(model.registry.providers.map(\.descriptor.id))
                }
                .prismSecondaryGlassButton()
                .controlSize(.small)

                if !selectedProviders.isEmpty {
                    Button("Clear") {
                        selectedProviders.removeAll()
                    }
                    .prismSecondaryGlassButton()
                    .controlSize(.small)
                }

                Spacer()

                PrismStatusBadge(
                    selectedProviders.isEmpty
                        ? "All \(model.registry.providers.count) shown"
                        : "\(selectedProviders.count) selected",
                    tint: selectedProviders.isEmpty ? .secondary : .accentColor
                )
            }

            VStack(spacing: 10) {
                ForEach(model.registry.providers, id: \.descriptor.id) { provider in
                    serviceSelectionRow(provider)
                }
            }
        }
    }

    private func serviceSelectionRow(_ provider: any StreamingProvider) -> some View {
        let d = provider.descriptor
        let isSelected = selectedProviders.contains(d.id)
        let accent = Color(hex: d.accentHex)
        let kindLabel = d.supportsConsoleTargets ? "Local Console / PC" : "Cloud Service"
        let isWebPortalOnly = !d.supportsCatalog && ProviderWebPortalConfig.url(for: d.id) != nil

        return Button {
            if isSelected {
                selectedProviders.remove(d.id)
            } else {
                selectedProviders.insert(d.id)
            }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: d.sfSymbolName)
                    .font(.title3)
                    .foregroundStyle(accent)
                    .frame(width: 36, height: 36)
                    .background(accent.opacity(0.14), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(d.displayName)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                        Text(isWebPortalOnly ? "Web Portal" : d.maxResolutionLabel)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.secondary.opacity(0.12), in: Capsule())
                    }

                    Text(d.subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)

                    Text(kindLabel)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }

                Spacer(minLength: 8)

                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary.opacity(0.5))
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .prismGlassCard(cornerRadius: 14, tint: isSelected ? accent : nil, interactive: true)
            .overlay {
                if isSelected {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(accent.opacity(0.65), lineWidth: 1.5)
                }
            }
        }
        .buttonStyle(.plain)
    }

    // MARK: - Step 3: Ready / Next Steps

    private var effectiveProviderIDs: Set<ProviderID> {
        selectedProviders.isEmpty
            ? Set(model.registry.providers.map(\.descriptor.id))
            : selectedProviders
    }

    private var hasSelectedCloudProvider: Bool {
        model.registry.providers.contains {
            effectiveProviderIDs.contains($0.descriptor.id) && !$0.descriptor.supportsConsoleTargets
        }
    }

    private var hasSelectedConsoleProvider: Bool {
        model.registry.providers.contains {
            effectiveProviderIDs.contains($0.descriptor.id) && $0.descriptor.supportsConsoleTargets
        }
    }

    private var readyStep: some View {
        let caps = model.hardwareCapabilities
        let controllerCount = model.inputHub.connectedControllers.count
        let hzLabel = "\(caps.maxDisplayRefreshRate)Hz"
        let colorLabel = caps.supportsHDRDisplay ? "HDR10 Ready" : "SDR"

        return VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Everything Is Configured")
                    .font(.title2.bold())
                Text("Here is what to do next based on your \(effectiveProviderIDs.count) active service\(effectiveProviderIDs.count == 1 ? "" : "s").")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 10) {
                Label("Display & Controls Ready", systemImage: "display")
                    .font(.subheadline.weight(.semibold))

                HStack(spacing: 8) {
                    PrismStatusBadge("Auto Display Match", systemImage: "checkmark.circle.fill", tint: .green)
                    PrismStatusBadge("\(hzLabel) · \(colorLabel)", tint: .blue)
                }

                Text(
                    controllerCount > 0
                        ? "\(controllerCount) game controller\(controllerCount == 1 ? "" : "s") connected and ready for rumble & trigger haptics."
                        : "No Bluetooth controller connected right now—pair one in Bluetooth Settings anytime, or enable the touch gamepad below."
                )
                .font(.caption)
                .foregroundStyle(.secondary)

                Toggle("Enable On-Screen Touch Gamepad", isOn: $model.qualityConfig.enableVirtualGamepad)
                    .font(.subheadline)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .prismGlassCard(cornerRadius: 16)

            if hasSelectedCloudProvider {
                VStack(alignment: .leading, spacing: 6) {
                    Label("For Cloud Streaming Services", systemImage: "cloud.fill")
                        .font(.subheadline.weight(.semibold))
                    Text("Tap any service card on Home Hub to sign into your own account for the native catalog, or switch to the Web Portal tab inside the service for fullscreen browser play with saved login sessions.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .prismGlassCard(cornerRadius: 16)
            }

            if hasSelectedConsoleProvider {
                VStack(alignment: .leading, spacing: 6) {
                    Label("For Home Consoles & Local PCs", systemImage: "wifi")
                        .font(.subheadline.weight(.semibold))
                    Text("Make sure Remote Play is enabled on your console or host on the same Wi-Fi network, then tap Discover and Pair using your console's PIN or account link.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .prismGlassCard(cornerRadius: 16)
            }

            VStack(alignment: .leading, spacing: 10) {
                Label("Want to Test Without Signing In?", systemImage: "waveform.path.ecg")
                    .font(.subheadline.weight(.semibold))
                Text("Run the built-in Metal 120Hz HDR & Controller Self-Test to verify video smoothness, frame telemetry, and haptics immediately.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button {
                    model.completeOnboarding(selectedProviders: selectedProviders, launchSelfTest: true)
                    dismiss()
                } label: {
                    Label("Launch 120Hz HDR & Haptics Self-Test", systemImage: "play.circle")
                        .frame(maxWidth: .infinity)
                }
                .prismSecondaryGlassButton()
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .prismGlassCard(cornerRadius: 16)
        }
    }

    // MARK: - Bottom Bar

    private var bottomActionBar: some View {
        HStack(spacing: 12) {
            if currentStep != .welcome {
                Button {
                    withAnimation(.snappy) {
                        currentStep = OnboardingStartStep(rawValue: currentStep.rawValue - 1) ?? .welcome
                    }
                } label: {
                    Label("Back", systemImage: "chevron.left")
                }
                .prismSecondaryGlassButton()
            }

            Button {
                switch currentStep {
                case .welcome:
                    withAnimation(.snappy) { currentStep = .services }
                case .services:
                    withAnimation(.snappy) { currentStep = .ready }
                case .ready:
                    model.completeOnboarding(selectedProviders: selectedProviders)
                    dismiss()
                }
            } label: {
                Text(primaryButtonTitle)
                    .fontWeight(.semibold)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
            }
            .prismProminentGlassButton()
        }
    }

    private var primaryButtonTitle: String {
        switch currentStep {
        case .welcome:
            "Get Started"
        case .services:
            selectedProviders.isEmpty
                ? "Continue with All Services"
                : "Continue (\(selectedProviders.count) Selected)"
        case .ready:
            "Start Using \(AppBrandInfo.appName)"
        }
    }
}
