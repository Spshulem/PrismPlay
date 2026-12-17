import PrismCore
import SwiftUI
#if DEBUG && os(macOS)
import AppKit
#endif

@main
struct PrismPlayApp: App {
    @State private var model = AppViewModel()
    #if os(macOS) || os(visionOS)
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow
    #endif

    var body: some Scene {
        WindowGroup {
            Group {
                #if os(tvOS)
                TVMainShellView(model: model)
                #else
                MainShellView(model: model)
                #endif
            }
            .task {
                    await model.bootstrap()
                    #if DEBUG
                    applyQALaunchArgumentsIfPresent()
                    #endif
                }
                .onOpenURL { url in
                    model.handleIncomingURL(url)
                }
                #if os(macOS)
                .frame(minWidth: 920, minHeight: 620)
                .onChange(of: model.isPresentingStream) { _, presenting in
                    if presenting {
                        openWindow(id: "stream")
                    } else {
                        dismissWindow(id: "stream")
                    }
                }
                #elseif os(visionOS)
                .onChange(of: model.isPresentingStream) { _, presenting in
                    if presenting {
                        openWindow(id: "vision-stream")
                    } else {
                        dismissWindow(id: "vision-stream")
                    }
                }
                #endif
        }
        #if os(macOS)
        .defaultSize(width: 1240, height: 800)
        .windowToolbarStyle(.unified)
        .commands {
            CommandMenu("Navigate") {
                Button("Home Hub") {
                    model.selectedTab = .home
                }
                .keyboardShortcut("1", modifiers: .command)

                Button("5K / HDR Video Lab") {
                    model.selectedTab = .videoLab
                }
                .keyboardShortcut("2", modifiers: .command)

                Divider()

                ForEach(Array(model.visibleProviders.prefix(7).enumerated()), id: \.element.descriptor.id) { index, provider in
                    Button(provider.descriptor.displayName) {
                        model.selectedTab = .provider(provider.descriptor.id)
                    }
                    .keyboardShortcut(KeyEquivalent(Character("\(index + 3)")), modifiers: .command)
                }

                Divider()

                Button("Refresh Active Catalog") {
                    if case let .provider(providerID) = model.selectedTab {
                        Task { await model.refreshCatalog(for: providerID) }
                    }
                }
                .keyboardShortcut("r", modifiers: .command)
                .disabled({
                    if case .provider = model.selectedTab { return false }
                    return true
                }())

                Button("Customize Services…") {
                    model.presentOnboarding(startingAt: .services)
                }
                .keyboardShortcut("s", modifiers: [.command, .shift])
            }

            CommandMenu("Stream") {
                Button(model.showTelemetryHUD ? "Hide Telemetry HUD" : "Show Telemetry HUD") {
                    model.showTelemetryHUD.toggle()
                }
                .keyboardShortcut("h", modifiers: [.command, .shift])

                Button(model.inputHub.isPointerLocked ? "Release Pointer Lock" : "Lock Pointer") {
                    model.inputHub.setPointerLocked(!model.inputHub.isPointerLocked)
                }
                .keyboardShortcut("l", modifiers: [.command, .shift])

                Button(model.activeEffectiveQuality.enableMicrophone ? "Mute Microphone" : "Enable Microphone") {
                    model.toggleStreamMicrophone()
                }
                .keyboardShortcut("m", modifiers: [.command, .shift])
                .disabled(!model.isPresentingStream)

                Button("Cycle Screen Scaling") {
                    model.cycleActiveScalingMode()
                }
                .keyboardShortcut("s", modifiers: [.command, .option])
                .disabled(!model.isPresentingStream)

                Divider()

                Button("Send Esc Key") {
                    model.inputHub.injectQuickKey(hidUsageCode: 41)
                }
                .disabled(!model.isPresentingStream)

                Button("Send Alt+Tab") {
                    model.inputHub.injectQuickKey(hidUsageCode: 43, alt: true)
                }
                .disabled(!model.isPresentingStream)

                Button("Send Guide / PS Button") {
                    model.inputHub.pulseButton(.guide)
                }
                .disabled(!model.isPresentingStream)

                Divider()

                Button("Disconnect Stream") {
                    Task { await model.stopActiveStream() }
                }
                .keyboardShortcut("d", modifiers: [.command, .shift])
                .disabled(!model.isPresentingStream)
            }

            CommandGroup(after: .help) {
                Button("Send Feedback…") {
                    model.presentFeedbackSheet()
                }
            }
        }
        #endif

        #if os(macOS)
        WindowGroup("Stream Session", id: "stream") {
            StreamSessionView(model: model)
                .frame(minWidth: 960, minHeight: 540)
                .navigationTitle(model.activeStreamItem?.title ?? "Stream Session")
                .onDisappear {
                    if model.isPresentingStream {
                        Task { await model.stopActiveStream() }
                    }
                }
        }
        .defaultSize(width: 1440, height: 810)

        Settings {
            MacSettingsView(model: model)
        }

        MenuBarExtra("PrismPlay", systemImage: "gamecontroller.fill") {
            MacMenuBarExtraView(model: model)
        }
        .menuBarExtraStyle(.menu)
        #elseif os(visionOS)
        WindowGroup("Cinema Stream", id: "vision-stream") {
            StreamSessionView(model: model)
                .onAppear {
                    VisionSpatialWindowController.applyWindowPreset(model.activeEffectiveQuality.visionSpatial.windowPreset)
                }
                .onDisappear {
                    if model.isPresentingStream {
                        Task { await model.stopActiveStream() }
                    }
                }
        }
        .windowStyle(.plain)
        .defaultSize(width: 1440, height: 810)
        #endif
    }

    #if DEBUG
    @MainActor
    private func applyQALaunchArgumentsIfPresent() {
        let args = ProcessInfo.processInfo.arguments
        guard let idx = args.firstIndex(of: "-qa-screen"), idx + 1 < args.count else { return }
        switch args[idx + 1].lowercased() {
        case "home":
            model.selectedTab = .home
        case "provider":
            model.selectedTab = .provider(.geforceNow)
        case "videolab":
            model.selectedTab = .videoLab
        case "settings":
            model.selectedTab = .settings
        case "selftest":
            model.startSelfTest()
        case "gamepad":
            model.startSelfTest()
            model.showVirtualGamepad = true
        case "onboarding":
            model.presentOnboarding(startingAt: .welcome)
        case "onboarding-services":
            model.presentOnboarding(startingAt: .services)
        case "onboarding-ready":
            model.presentOnboarding(startingAt: .ready)
        case "feedback":
            model.presentFeedbackSheet()
        default:
            break
        }
        #if os(macOS)
        if let capIdx = args.firstIndex(of: "-qa-capture"), capIdx + 1 < args.count {
            let outputPath = args[capIdx + 1]
            Task { @MainActor in
                NSApp.setActivationPolicy(.regular)
                NSApp.appearance = NSAppearance(named: .darkAqua)
                NSApp.activate(ignoringOtherApps: true)
                try? await Task.sleep(for: .milliseconds(1600))
                let window = NSApp.windows.reversed().first { win in
                    win.frame.width > 200 && win.frame.height > 200
                }
                window?.appearance = NSAppearance(named: .darkAqua)
                window?.makeKeyAndOrderFront(nil)
                let targetWindow = window?.attachedSheet ?? window
                targetWindow?.appearance = NSAppearance(named: .darkAqua)
                if let win = targetWindow,
                   let view = win.contentView
                {
                    if window?.attachedSheet == nil {
                        win.setContentSize(NSSize(width: 1280, height: 800))
                        try? await Task.sleep(for: .milliseconds(450))
                    }
                    view.layoutSubtreeIfNeeded()
                    let bounds = view.bounds
                    if let rep = view.bitmapImageRepForCachingDisplay(in: bounds) {
                        view.cacheDisplay(in: bounds, to: rep)
                        if let png = rep.representation(using: .png, properties: [:]) {
                            try? png.write(to: URL(fileURLWithPath: outputPath))
                        }
                    }
                }
                exit(0)
            }
        }
        #endif
    }
    #endif
}
