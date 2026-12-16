import PrismCore
import SwiftUI

@main
struct PrismPlayApp: App {
    @State private var model = AppViewModel()
    #if os(macOS) || os(visionOS)
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow
    #endif

    var body: some Scene {
        WindowGroup {
            MainShellView(model: model)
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
        default:
            break
        }
    }
    #endif
}
