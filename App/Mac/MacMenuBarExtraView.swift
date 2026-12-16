#if os(macOS)
import AppKit
import PrismCore
import SwiftUI

public struct MacMenuBarExtraView: View {
    @Bindable var model: AppViewModel

    public init(model: AppViewModel) {
        self.model = model
    }

    private var quickLaunchItems: [CatalogItem] {
        var seen = Set<String>()
        var combined: [CatalogItem] = []
        for item in model.visibleFavoriteItems + model.visibleRecentItems {
            let key = "\(item.providerID.rawValue):\(item.id)"
            if seen.insert(key).inserted {
                combined.append(item)
            }
            if combined.count >= 5 { break }
        }
        return combined
    }

    public var body: some View {
        if model.isPresentingStream {
            Text("Streaming: \(model.activeStreamItem?.title ?? "Active Session")")
                .font(.headline)

            Button(model.showTelemetryHUD ? "Hide Telemetry HUD" : "Show Telemetry HUD") {
                model.showTelemetryHUD.toggle()
            }
            Button(model.inputHub.isPointerLocked ? "Release Pointer Lock" : "Lock Pointer") {
                model.inputHub.setPointerLocked(!model.inputHub.isPointerLocked)
            }
            Button("Disconnect Stream") {
                Task { await model.stopActiveStream() }
            }
            Divider()
        }

        let controllers = model.inputHub.connectedControllerNames
        Text(controllers.isEmpty ? "No Controller Connected" : "Controller: \(controllers.joined(separator: ", "))")

        if !quickLaunchItems.isEmpty {
            Divider()
            Text("Quick Launch")
            ForEach(quickLaunchItems) { item in
                Button(item.title) {
                    NSApp.activate(ignoringOtherApps: true)
                    Task { await model.startStream(providerID: item.providerID, item: item) }
                }
            }
        }

        Divider()

        Button("Open PrismPlay") {
            bringMainWindowToFront()
        }

        Button("5K / HDR Video Lab") {
            model.selectedTab = .videoLab
            bringMainWindowToFront()
        }

        Button("Send Feedback…") {
            model.presentFeedbackSheet()
            bringMainWindowToFront()
        }

        Divider()

        Button("Quit PrismPlay") {
            NSApp.terminate(nil)
        }
        .keyboardShortcut("q", modifiers: .command)
    }

    private func bringMainWindowToFront() {
        NSApp.activate(ignoringOtherApps: true)
        if let mainWindow = NSApp.windows.first(where: { $0.canBecomeMain }) {
            mainWindow.makeKeyAndOrderFront(nil)
        }
    }
}
#endif
