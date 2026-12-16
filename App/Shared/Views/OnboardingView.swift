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

                Text("Play your cloud games and home consoles in one fast, free Apple app.")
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
                    title: "Crisp, Smooth Picture",
                    detail: "Automatically matches your screen—up to 5K, 120Hz, and HDR."
                )

                Divider()

                featureRow(
                    systemImage: "gamecontroller.fill",
                    tint: .purple,
                    title: "Play Your Way",
                    detail: "Use PlayStation, Xbox, or MFi controllers, keyboard & mouse, or on-screen touch controls."
                )

                Divider()

                featureRow(
                    systemImage: "lock.shield.fill",
                    tint: .green,
                    title: "Your Accounts Stay Private",
                    detail: "Sign in with your own subscriptions or link your consoles. Zero tracking, zero extra fees."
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

                Text("Pick the services and consoles you use. You can change this anytime.")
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

            Text("Sign in with your own accounts. \(AppBrandInfo.appName) is an independent open-source app.")
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .padding(.top, 2)
        }
    }

    private func serviceSelectionRow(_ provider: any StreamingProvider) -> some View {
        let d = provider.descriptor
        let isSelected = selectedProviders.contains(d.id)
        let accent = Color(hex: d.accentHex)

        return Button {
            if isSelected {
                selectedProviders.remove(d.id)
            } else {
                selectedProviders.insert(d.id)
            }
        } label: {
            HStack(spacing: 12) {
                ProviderBrandIcon(providerID: d.id, size: 44)

                VStack(alignment: .leading, spacing: 3) {
                    Text(d.displayName)
                        .font(.headline)
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)

                    Text(d.subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 8)

                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary.opacity(0.45))
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .prismGlassCard(cornerRadius: 16, tint: isSelected ? accent : nil, interactive: true)
            .overlay {
                if isSelected {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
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
                Text("You're All Set")
                    .font(.title2.bold())
                Text("Quick tips for your \(effectiveProviderIDs.count) active service\(effectiveProviderIDs.count == 1 ? "" : "s").")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 10) {
                Label("Screen & Controls", systemImage: "display")
                    .font(.subheadline.weight(.semibold))

                HStack(spacing: 8) {
                    PrismStatusBadge("Auto Display Match", systemImage: "checkmark.circle.fill", tint: .green)
                    PrismStatusBadge("\(hzLabel) · \(colorLabel)", tint: .blue)
                }

                Text(
                    controllerCount > 0
                        ? "\(controllerCount) controller\(controllerCount == 1 ? "" : "s") connected and ready to play."
                        : "Pair a PlayStation, Xbox, or MFi controller in Bluetooth Settings anytime, or toggle on-screen touch controls below."
                )
                .font(.caption)
                .foregroundStyle(.secondary)

                Toggle("On-Screen Touch Controller", isOn: $model.qualityConfig.enableVirtualGamepad)
                    .font(.subheadline)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .prismGlassCard(cornerRadius: 16)

            if hasSelectedCloudProvider {
                VStack(alignment: .leading, spacing: 6) {
                    Label("Cloud Services", systemImage: "cloud.fill")
                        .font(.subheadline.weight(.semibold))
                    Text("Tap any service on your Home Hub to sign in and browse your games, or open it fullscreen inside the built-in browser.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .prismGlassCard(cornerRadius: 16)
            }

            if hasSelectedConsoleProvider {
                VStack(alignment: .leading, spacing: 6) {
                    Label("PlayStation, Xbox & Home PC", systemImage: "wifi")
                        .font(.subheadline.weight(.semibold))
                    Text("Turn on Remote Play on your console or PC. Sign into your PlayStation Network account to find linked PS5s automatically—even away from home—or scan your Wi-Fi to pair.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .prismGlassCard(cornerRadius: 16)
            }

            VStack(alignment: .leading, spacing: 10) {
                Label("Try a Quick Demo", systemImage: "play.circle")
                    .font(.subheadline.weight(.semibold))
                Text("Preview smooth 120Hz video and controller vibration right away without signing in.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button {
                    model.completeOnboarding(selectedProviders: selectedProviders, launchSelfTest: true)
                    dismiss()
                } label: {
                    Label("Run Display & Controller Test", systemImage: "play.circle")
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
