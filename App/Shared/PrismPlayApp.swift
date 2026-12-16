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
                #if os(macOS)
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
        .commands {
            CommandMenu("Stream") {
                Button(model.showTelemetryHUD ? "Hide Telemetry HUD" : "Show Telemetry HUD") {
                    model.showTelemetryHUD.toggle()
                }
                .keyboardShortcut("h", modifiers: [.command, .shift])

                Button(model.inputHub.isPointerLocked ? "Release Pointer Lock" : "Lock Pointer") {
                    model.inputHub.setPointerLocked(!model.inputHub.isPointerLocked)
                }
                .keyboardShortcut("l", modifiers: [.command, .shift])

                Divider()

                Button("Disconnect Stream") {
                    Task { await model.stopActiveStream() }
                }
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
                .onDisappear {
                    if model.isPresentingStream {
                        Task { await model.stopActiveStream() }
                    }
                }
        }
        .defaultSize(width: 1440, height: 810)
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
