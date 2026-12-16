#if os(iOS)
import Observation
import PrismMedia
import SwiftUI
import UIKit

@MainActor
@Observable
public final class ExternalDisplayCoordinator {
    public private(set) var hasExternalDisplay = false
    public private(set) var externalScreenSummary: String?
    public private(set) var isOutputtingExternally = false

    private var externalWindow: UIWindow?
    private weak var attachedRenderer: PrismMetalRenderer?
    private var targetFPS: Int = 60
    @ObservationIgnored nonisolated(unsafe) private var observers: [NSObjectProtocol] = []

    public init() {
        startObservingScreens()
        refreshScreenStatus()
    }

    deinit {
        for token in observers {
            NotificationCenter.default.removeObserver(token)
        }
    }

    public func attach(renderer: PrismMetalRenderer?, targetFPS: Int) {
        attachedRenderer = renderer
        self.targetFPS = targetFPS
        refreshScreenStatus()

        guard let renderer, let externalScene = findExternalWindowScene() else {
            detach()
            return
        }

        let bounds = externalScene.screen.bounds
        let window = UIWindow(windowScene: externalScene)
        window.frame = bounds
        let rootView = ExternalStreamDisplayView(renderer: renderer, targetFPS: targetFPS)
        let host = UIHostingController(rootView: rootView)
        host.view.backgroundColor = .black
        window.rootViewController = host
        window.isHidden = false
        externalWindow = window
        isOutputtingExternally = true
    }

    public func updateTargetFPS(_ fps: Int) {
        targetFPS = fps
        guard isOutputtingExternally, let attachedRenderer else { return }
        if let host = externalWindow?.rootViewController as? UIHostingController<ExternalStreamDisplayView> {
            host.rootView = ExternalStreamDisplayView(renderer: attachedRenderer, targetFPS: fps)
        }
    }

    public func detach() {
        externalWindow?.isHidden = true
        externalWindow?.rootViewController = nil
        externalWindow = nil
        isOutputtingExternally = false
    }

    public func refreshScreenStatus() {
        if let scene = findExternalWindowScene() {
            let screen = scene.screen
            let pxW = Int(screen.nativeBounds.width.rounded())
            let pxH = Int(screen.nativeBounds.height.rounded())
            let fps = max(60, screen.maximumFramesPerSecond)
            hasExternalDisplay = true
            externalScreenSummary = "\(max(pxW, pxH))×\(min(pxW, pxH)) · \(fps) Hz"
        } else {
            hasExternalDisplay = false
            externalScreenSummary = nil
            if isOutputtingExternally {
                detach()
            }
        }
    }

    private func findExternalWindowScene() -> UIWindowScene? {
        for scene in UIApplication.shared.connectedScenes {
            guard let windowScene = scene as? UIWindowScene else { continue }
            if windowScene.session.role == .windowExternalDisplayNonInteractive {
                return windowScene
            }
            if windowScene.screen != UIScreen.main {
                return windowScene
            }
        }
        return nil
    }

    private func startObservingScreens() {
        let center = NotificationCenter.default
        let names: [NSNotification.Name] = [
            UIScreen.didConnectNotification,
            UIScreen.didDisconnectNotification,
            UIScene.didActivateNotification,
            UIScene.didDisconnectNotification,
        ]
        for name in names {
            let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.refreshScreenStatus()
                }
            }
            observers.append(token)
        }
    }
}

private struct ExternalStreamDisplayView: View {
    let renderer: PrismMetalRenderer
    let targetFPS: Int

    var body: some View {
        PrismVideoSurface(renderer: renderer, targetFPS: targetFPS)
            .ignoresSafeArea()
            .background(Color.black)
    }
}
#endif
