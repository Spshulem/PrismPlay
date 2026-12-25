import PrismCore
import SwiftUI
#if !os(macOS)
import UIKit
#endif
#if !os(tvOS)
import WebKit
#endif

public enum ProviderWebPortalConfig {
    public static func url(for providerID: ProviderID) -> URL? {
        #if os(tvOS)
        return nil
        #else
        switch providerID {
        case .geforceNow:
            URL(string: "https://play.geforcenow.com/mall/")
        case .xboxCloud:
            URL(string: "https://www.xbox.com/play")
        case .boosteroid:
            URL(string: "https://cloud.boosteroid.com/application")
        case .amazonLuna:
            URL(string: "https://luna.amazon.com/")
        case .xboxRemote, .playStationRemote, .playStationCloud, .moonlight:
            nil
        }
        #endif
    }

    public static func supportsNativeLaunchInterception(_ providerID: ProviderID) -> Bool {
        providerID == .geforceNow
    }

    public static func domainKeywords(for providerID: ProviderID) -> [String] {
        switch providerID {
        case .geforceNow:
            ["nvidia", "geforcenow", "nvidiagrid"]
        case .xboxCloud:
            ["xbox", "microsoft", "live.com", "microsoftonline"]
        case .boosteroid:
            ["boosteroid"]
        case .amazonLuna:
            ["amazon", "luna.amazon"]
        case .xboxRemote, .playStationRemote, .playStationCloud, .moonlight:
            []
        }
    }

    /// Blocks navigation to external game storefronts, checkout flows, and subscription purchase pages
    /// inside the embedded streaming portal while keeping OAuth sign-in and streaming pages allowed.
    public static func isBlockedExternalPurchaseURL(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        let pathLower = url.path.lowercased()
        let allowedAuthKeywords = ["/oauth", "/authorize", "/signin", "/login", "/ap/signin", "/logout"]
        if allowedAuthKeywords.contains(where: { pathLower.contains($0) }) {
            return false
        }
        let allowedAuthHosts = [
            "login.nvidia.com",
            "accounts.google.com",
            "login.microsoftonline.com",
            "login.live.com",
            "account.live.com",
            "appleid.apple.com",
            "id.sonyentertainmentnetwork.com",
            "ca.account.sony.com",
        ]
        if allowedAuthHosts.contains(host) {
            return false
        }

        let blockedHosts = [
            "store.steampowered.com",
            "store.epicgames.com",
            "store.playstation.com",
            "checkout.shopify.com",
            "checkout.stripe.com",
            "buy.stripe.com",
            "paypal.com",
            "www.paypal.com",
            "store.ubi.com",
        ]
        if blockedHosts.contains(host) {
            return true
        }

        let blockedSegments: Set<String> = [
            "checkout",
            "billing",
            "subscribe",
            "subscription",
            "memberships",
            "membership",
            "pricing",
            "cart",
            "purchase",
            "buy",
            "upgrade",
            "payment",
            "plans",
        ]
        let segments = Set(url.pathComponents.map { $0.lowercased() })
        return !segments.isDisjoint(with: blockedSegments)
    }
}

#if os(tvOS)
public struct ProviderWebPortalView: View {
    public enum PortalCommand: Equatable {
        case reload
        case goBack
        case signOutAndReset
    }

    @Bindable var model: AppViewModel
    public let providerID: ProviderID
    public let portalURL: URL
    public let isFullScreen: Bool

    public init(
        model: AppViewModel,
        providerID: ProviderID,
        portalURL: URL,
        isFullScreen: Bool = false
    ) {
        self.model = model
        self.providerID = providerID
        self.portalURL = portalURL
        self.isFullScreen = isFullScreen
    }

    public var body: some View {
        ContentUnavailableView(
            "Web Portal Unavailable on Apple TV",
            systemImage: "tv",
            description: Text("Use Native Library with Code / QR Sign-In or Host Pairing on Apple TV.")
        )
    }
}
#else
public struct ProviderWebPortalView: View {
    @Bindable var model: AppViewModel
    public let providerID: ProviderID
    public let portalURL: URL
    public var isFullScreen: Bool = false

    @State private var isLoading = true
    @State private var canGoBack = false
    @State private var canGoForward = false
    @State private var currentTitle: String = ""
    @State private var commandNonce = 0
    @State private var pendingCommand: PortalCommand?
    @State private var interceptNativeLaunch = PortalWebViewPool.shared.interceptEnabled(for: .geforceNow)
    @State private var activePopupWebView: WKWebView?
    @State private var fullScreenControlsExpanded = false
    @State private var blockedPurchaseMessage: String?

    public enum PortalCommand: Equatable {
        case goBack
        case goForward
        case reload
        case home
        case clearSiteData
    }

    public init(
        model: AppViewModel,
        providerID: ProviderID,
        portalURL: URL,
        isFullScreen: Bool = false
    ) {
        self.model = model
        self.providerID = providerID
        self.portalURL = portalURL
        self.isFullScreen = isFullScreen
    }

    public var body: some View {
        ZStack(alignment: .topTrailing) {
            VStack(spacing: 0) {
                if !isFullScreen {
                    controlsBar
                    if isLoading {
                        ProgressView()
                            .progressViewStyle(.linear)
                    }
                }
                if let blockedPurchaseMessage {
                    HStack(spacing: 10) {
                        Image(systemName: "hand.raised.fill")
                            .foregroundStyle(.orange)
                        Text(blockedPurchaseMessage)
                            .font(.caption)
                            .foregroundStyle(.primary)
                        Spacer()
                        Button("Dismiss") {
                            self.blockedPurchaseMessage = nil
                        }
                        .font(.caption.weight(.semibold))
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(.thinMaterial)
                }
                PortalWebViewRepresentable(
                    url: portalURL,
                    providerID: providerID,
                    interceptNativeLaunch: interceptNativeLaunch && ProviderWebPortalConfig.supportsNativeLaunchInterception(providerID),
                    command: pendingCommand,
                    commandNonce: commandNonce,
                    onStateChange: { loading, back, forward, title in
                        isLoading = loading
                        canGoBack = back
                        canGoForward = forward
                        if !title.isEmpty { currentTitle = title }
                    },
                    onNativeLaunchIntercepted: { appId, title in
                        Task {
                            await model.launchFromWebPortal(providerID: providerID, appId: appId, title: title)
                        }
                    },
                    onAuthTokenCaptured: { jwt in
                        Task {
                            await model.adoptWebPortalToken(providerID: providerID, jwt: jwt)
                        }
                    },
                    onPopupChanged: { popup in
                        activePopupWebView = popup
                    },
                    onBlockedExternalPurchase: {
                        blockedPurchaseMessage = "PrismPlay is a streaming client only and does not process or link to external purchases or subscriptions."
                    }
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .ignoresSafeArea(.container, edges: isFullScreen ? .all : [])
            }

            if isFullScreen {
                fullScreenFloatingControls
                    .padding(.top, 10)
                    .padding(.trailing, 12)
            }
        }
        #if os(iOS)
        .statusBarHidden(isFullScreen)
        #endif
        .onAppear {
            interceptNativeLaunch = PortalWebViewPool.shared.interceptEnabled(for: providerID)
        }
        .onChange(of: interceptNativeLaunch) { _, newValue in
            PortalWebViewPool.shared.setInterceptEnabled(newValue, for: providerID)
        }
        .sheet(
            isPresented: Binding(
                get: { activePopupWebView != nil },
                set: { presented in
                    if !presented {
                        PortalWebViewPool.shared.closePopup(for: providerID)
                        activePopupWebView = nil
                    }
                }
            )
        ) {
            if let popup = activePopupWebView {
                NavigationStack {
                    PopupWebViewRepresentable(webView: popup)
                        .navigationTitle("Sign In")
                        #if os(iOS)
                        .navigationBarTitleDisplayMode(.inline)
                        #endif
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("Done") {
                                    PortalWebViewPool.shared.closePopup(for: providerID)
                                    activePopupWebView = nil
                                }
                            }
                        }
                }
                #if os(macOS)
                .frame(minWidth: 520, minHeight: 680)
                #endif
            }
        }
    }

    private var controlsBar: some View {
        HStack(spacing: 8) {
            Button {
                send(.goBack)
            } label: {
                Image(systemName: "chevron.backward")
            }
            .disabled(!canGoBack)
            .prismSecondaryGlassButton()

            Button {
                send(.goForward)
            } label: {
                Image(systemName: "chevron.forward")
            }
            .disabled(!canGoForward)
            .prismSecondaryGlassButton()

            Button {
                send(.reload)
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .prismSecondaryGlassButton()

            Button {
                send(.home)
            } label: {
                Image(systemName: "house")
            }
            .prismSecondaryGlassButton()

            Spacer()

            if let captured = model.lastInterceptedPortalItem, captured.providerID == providerID {
                Button {
                    model.toggleFavorite(captured)
                } label: {
                    Label(
                        model.isFavorite(captured) ? "Saved" : "Save",
                        systemImage: model.isFavorite(captured) ? "star.fill" : "star"
                    )
                    .font(.caption.weight(.medium))
                }
                .prismSecondaryGlassButton()
            }

            if ProviderWebPortalConfig.supportsNativeLaunchInterception(providerID) {
                Toggle(isOn: $interceptNativeLaunch) {
                    Label("5K HDR", systemImage: "bolt.fill")
                        .font(.caption.weight(.semibold))
                }
                #if os(iOS)
                .toggleStyle(.button)
                #endif
                .tint(.green)
                .help("When enabled, clicking Play inside the GeForce NOW portal launches PrismPlay's native Metal HDR stream.")
            }

            Button {
                model.fullScreenPortalProviderID = providerID
            } label: {
                Image(systemName: "arrow.up.left.and.arrow.down.right")
            }
            .prismSecondaryGlassButton()
            .help("Full Screen Web Portal")

            Menu {
                Button(role: .destructive) {
                    send(.clearSiteData)
                } label: {
                    Label("Clear Portal Sign-In & Cookies", systemImage: "trash")
                }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .prismSecondaryGlassButton()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .prismGlassCard(cornerRadius: 0)
    }

    private var fullScreenFloatingControls: some View {
        PrismGlassGroup(spacing: 8) {
            HStack(spacing: 8) {
                if fullScreenControlsExpanded {
                    if isLoading {
                        ProgressView()
                            .controlSize(.small)
                    }

                    Button {
                        send(.goBack)
                    } label: {
                        Image(systemName: "chevron.backward")
                    }
                    .disabled(!canGoBack)
                    .prismSecondaryGlassButton()

                    Button {
                        send(.reload)
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .prismSecondaryGlassButton()

                    Button {
                        send(.home)
                    } label: {
                        Image(systemName: "house")
                    }
                    .prismSecondaryGlassButton()

                    if ProviderWebPortalConfig.supportsNativeLaunchInterception(providerID) {
                        Toggle(isOn: $interceptNativeLaunch) {
                            Image(systemName: "bolt.fill")
                        }
                        #if os(iOS)
                        .toggleStyle(.button)
                        #endif
                        .tint(.green)
                        .help("Toggle Native Metal HDR Launch")
                    }

                    Menu {
                        Button(role: .destructive) {
                            send(.clearSiteData)
                        } label: {
                            Label("Clear Portal Sign-In & Cookies", systemImage: "trash")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .prismSecondaryGlassButton()
                }

                Button {
                    withAnimation(.snappy) {
                        fullScreenControlsExpanded.toggle()
                    }
                } label: {
                    Image(systemName: fullScreenControlsExpanded ? "chevron.right" : "slider.horizontal.3")
                }
                .prismSecondaryGlassButton()
                .help("Portal Controls")

                Button {
                    model.fullScreenPortalProviderID = nil
                } label: {
                    Image(systemName: "arrow.down.right.and.arrow.up.left")
                }
                .prismProminentGlassButton()
                .help("Exit Full Screen")
            }
            .padding(6)
            .prismGlassPill()
        }
    }

    private func send(_ cmd: PortalCommand) {
        pendingCommand = cmd
        commandNonce &+= 1
    }
}

@MainActor
private final class PortalWebViewPool {
    static let shared = PortalWebViewPool()

    final class Entry {
        let webView: WKWebView
        let coordinator: PortalWebCoordinator
        var interceptEnabled: Bool

        init(webView: WKWebView, coordinator: PortalWebCoordinator, interceptEnabled: Bool) {
            self.webView = webView
            self.coordinator = coordinator
            self.interceptEnabled = interceptEnabled
        }
    }

    private var entries: [ProviderID: Entry] = [:]
    private var interceptPreferences: [ProviderID: Bool] = [:]

    func interceptEnabled(for providerID: ProviderID) -> Bool {
        interceptPreferences[providerID] ?? true
    }

    func setInterceptEnabled(_ enabled: Bool, for providerID: ProviderID) {
        interceptPreferences[providerID] = enabled
        entries[providerID]?.interceptEnabled = enabled
    }

    func entry(
        for providerID: ProviderID,
        homeURL: URL,
        interceptNativeLaunch: Bool
    ) -> Entry {
        if let existing = entries[providerID] {
            return existing
        }
        let coordinator = PortalWebCoordinator(
            providerID: providerID,
            homeURL: homeURL,
            interceptNativeLaunch: interceptNativeLaunch
        )
        let webView = coordinator.makeWebView()
        webView.load(URLRequest(url: homeURL))
        let newEntry = Entry(webView: webView, coordinator: coordinator, interceptEnabled: interceptNativeLaunch)
        entries[providerID] = newEntry
        interceptPreferences[providerID] = interceptNativeLaunch
        return newEntry
    }

    func closePopup(for providerID: ProviderID) {
        entries[providerID]?.coordinator.closePopup()
    }
}

private final class WeakScriptMessageHandler: NSObject, WKScriptMessageHandler {
    weak var delegate: PortalWebCoordinator?

    init(delegate: PortalWebCoordinator) {
        self.delegate = delegate
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        delegate?.handleScriptMessage(message)
    }
}

#if os(macOS)
private struct PortalWebViewRepresentable: NSViewRepresentable {
    let url: URL
    let providerID: ProviderID
    let interceptNativeLaunch: Bool
    let command: ProviderWebPortalView.PortalCommand?
    let commandNonce: Int
    let onStateChange: @MainActor (Bool, Bool, Bool, String) -> Void
    let onNativeLaunchIntercepted: @MainActor (String, String) -> Void
    let onAuthTokenCaptured: @MainActor (String) -> Void
    let onPopupChanged: @MainActor (WKWebView?) -> Void
    let onBlockedExternalPurchase: @MainActor () -> Void

    func makeNSView(context: Context) -> NSView {
        let host = NSView(frame: .zero)
        attach(to: host)
        return host
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        attach(to: nsView)
    }

    private func attach(to host: NSView) {
        let entry = PortalWebViewPool.shared.entry(
            for: providerID,
            homeURL: url,
            interceptNativeLaunch: interceptNativeLaunch
        )
        entry.coordinator.updateCallbacks(
            onStateChange: onStateChange,
            onNativeLaunchIntercepted: onNativeLaunchIntercepted,
            onAuthTokenCaptured: onAuthTokenCaptured,
            onPopupChanged: onPopupChanged,
            onBlockedExternalPurchase: onBlockedExternalPurchase
        )
        attachPooledWebView(entry.webView, to: host)
        entry.coordinator.sync(
            webView: entry.webView,
            interceptNativeLaunch: interceptNativeLaunch,
            command: command,
            nonce: commandNonce
        )
    }
}

private struct PopupWebViewRepresentable: NSViewRepresentable {
    let webView: WKWebView

    func makeNSView(context: Context) -> NSView {
        let host = NSView(frame: .zero)
        attachPooledWebView(webView, to: host)
        return host
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        attachPooledWebView(webView, to: nsView)
    }
}

@MainActor
private func attachPooledWebView(_ webView: WKWebView, to host: NSView) {
    if webView.superview !== host {
        webView.removeFromSuperview()
        webView.translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(webView)
        NSLayoutConstraint.activate([
            webView.topAnchor.constraint(equalTo: host.topAnchor),
            webView.bottomAnchor.constraint(equalTo: host.bottomAnchor),
            webView.leadingAnchor.constraint(equalTo: host.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: host.trailingAnchor),
        ])
    }
}
#else
private struct PortalWebViewRepresentable: UIViewRepresentable {
    let url: URL
    let providerID: ProviderID
    let interceptNativeLaunch: Bool
    let command: ProviderWebPortalView.PortalCommand?
    let commandNonce: Int
    let onStateChange: @MainActor (Bool, Bool, Bool, String) -> Void
    let onNativeLaunchIntercepted: @MainActor (String, String) -> Void
    let onAuthTokenCaptured: @MainActor (String) -> Void
    let onPopupChanged: @MainActor (WKWebView?) -> Void
    let onBlockedExternalPurchase: @MainActor () -> Void

    func makeUIView(context: Context) -> UIView {
        let host = UIView(frame: .zero)
        host.clipsToBounds = true
        attach(to: host)
        return host
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        attach(to: uiView)
    }

    private func attach(to host: UIView) {
        let entry = PortalWebViewPool.shared.entry(
            for: providerID,
            homeURL: url,
            interceptNativeLaunch: interceptNativeLaunch
        )
        entry.coordinator.updateCallbacks(
            onStateChange: onStateChange,
            onNativeLaunchIntercepted: onNativeLaunchIntercepted,
            onAuthTokenCaptured: onAuthTokenCaptured,
            onPopupChanged: onPopupChanged,
            onBlockedExternalPurchase: onBlockedExternalPurchase
        )
        attachPooledWebView(entry.webView, to: host)
        entry.coordinator.sync(
            webView: entry.webView,
            interceptNativeLaunch: interceptNativeLaunch,
            command: command,
            nonce: commandNonce
        )
    }
}

private struct PopupWebViewRepresentable: UIViewRepresentable {
    let webView: WKWebView

    func makeUIView(context: Context) -> UIView {
        let host = UIView(frame: .zero)
        host.clipsToBounds = true
        attachPooledWebView(webView, to: host)
        return host
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        attachPooledWebView(webView, to: uiView)
    }
}

@MainActor
private func attachPooledWebView(_ webView: WKWebView, to host: UIView) {
    if webView.superview !== host {
        webView.removeFromSuperview()
        webView.translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(webView)
        NSLayoutConstraint.activate([
            webView.topAnchor.constraint(equalTo: host.topAnchor),
            webView.bottomAnchor.constraint(equalTo: host.bottomAnchor),
            webView.leadingAnchor.constraint(equalTo: host.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: host.trailingAnchor),
        ])
    }
}
#endif

@MainActor
private final class PortalWebCoordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
    private static let launchHandlerName = "prismNativeLaunch"
    private static let authHandlerName = "prismAuthToken"

    private let providerID: ProviderID
    private let homeURL: URL
    private var interceptEnabled: Bool
    private var lastCommandNonce = 0
    private weak var webView: WKWebView?
    private var activePopup: WKWebView?
    private var onStateChange: (@MainActor (Bool, Bool, Bool, String) -> Void)?
    private var onNativeLaunchIntercepted: (@MainActor (String, String) -> Void)?
    private var onAuthTokenCaptured: (@MainActor (String) -> Void)?
    private var onPopupChanged: (@MainActor (WKWebView?) -> Void)?
    private var onBlockedExternalPurchase: (@MainActor () -> Void)?

    init(
        providerID: ProviderID,
        homeURL: URL,
        interceptNativeLaunch: Bool
    ) {
        self.providerID = providerID
        self.homeURL = homeURL
        self.interceptEnabled = interceptNativeLaunch
    }

    func updateCallbacks(
        onStateChange: @escaping @MainActor (Bool, Bool, Bool, String) -> Void,
        onNativeLaunchIntercepted: @escaping @MainActor (String, String) -> Void,
        onAuthTokenCaptured: @escaping @MainActor (String) -> Void,
        onPopupChanged: @escaping @MainActor (WKWebView?) -> Void,
        onBlockedExternalPurchase: @escaping @MainActor () -> Void
    ) {
        self.onStateChange = onStateChange
        self.onNativeLaunchIntercepted = onNativeLaunchIntercepted
        self.onAuthTokenCaptured = onAuthTokenCaptured
        self.onPopupChanged = onPopupChanged
        self.onBlockedExternalPurchase = onBlockedExternalPurchase
    }

    func makeWebView() -> WKWebView {
        let contentController = WKUserContentController()
        let proxy = WeakScriptMessageHandler(delegate: self)
        contentController.add(proxy, name: Self.launchHandlerName)
        contentController.add(proxy, name: Self.authHandlerName)

        let script = WKUserScript(
            source: Self.bridgeScript(initialIntercept: interceptEnabled),
            injectionTime: .atDocumentStart,
            forMainFrameOnly: false
        )
        contentController.addUserScript(script)

        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        config.userContentController = contentController
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        #if !os(macOS)
        config.allowsInlineMediaPlayback = true
        #endif
        config.mediaTypesRequiringUserActionForPlayback = []
        config.preferences.javaScriptCanOpenWindowsAutomatically = true

        let wv = WKWebView(frame: .zero, configuration: config)
        wv.navigationDelegate = self
        wv.uiDelegate = self
        wv.allowsBackForwardNavigationGestures = true
        #if os(iOS)
        if UIDevice.current.userInterfaceIdiom == .pad {
            wv.customUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"
        } else {
            wv.customUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"
        }
        #endif
        self.webView = wv
        return wv
    }

    func sync(
        webView: WKWebView,
        interceptNativeLaunch: Bool,
        command: ProviderWebPortalView.PortalCommand?,
        nonce: Int
    ) {
        if self.interceptEnabled != interceptNativeLaunch {
            self.interceptEnabled = interceptNativeLaunch
            webView.evaluateJavaScript("window.__prismNativeIntercept = \(interceptNativeLaunch ? "true" : "false");")
        }
        onStateChange?(webView.isLoading, webView.canGoBack, webView.canGoForward, webView.title ?? "")

        guard nonce != lastCommandNonce, let command else { return }
        lastCommandNonce = nonce
        switch command {
        case .goBack:
            if webView.canGoBack { webView.goBack() }
        case .goForward:
            if webView.canGoForward { webView.goForward() }
        case .reload:
            webView.reload()
        case .home:
            webView.load(URLRequest(url: homeURL))
        case .clearSiteData:
            clearSiteData(on: webView)
        }
    }

    func closePopup() {
        activePopup?.stopLoading()
        activePopup = nil
    }

    private func clearSiteData(on webView: WKWebView) {
        let store = webView.configuration.websiteDataStore
        let keywords = ProviderWebPortalConfig.domainKeywords(for: providerID)
        let types: Set<String> = [
            WKWebsiteDataTypeCookies,
            WKWebsiteDataTypeLocalStorage,
            WKWebsiteDataTypeSessionStorage,
            WKWebsiteDataTypeIndexedDBDatabases,
            WKWebsiteDataTypeDiskCache,
            WKWebsiteDataTypeMemoryCache,
        ]
        store.fetchDataRecords(ofTypes: types) { [weak webView, homeURL] records in
            let matching = keywords.isEmpty ? records : records.filter { rec in
                let name = rec.displayName.lowercased()
                return keywords.contains { name.contains($0) }
            }
            store.removeData(ofTypes: types, for: matching) {
                Task { @MainActor in
                    webView?.load(URLRequest(url: homeURL))
                }
            }
        }
    }

    func handleScriptMessage(_ message: WKScriptMessage) {
        guard let body = message.body as? [String: Any] else { return }
        if message.name == Self.launchHandlerName,
           let appId = body["appId"] as? String,
           !appId.isEmpty
        {
            let title = (body["title"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "Cloud Game (\(appId))"
            onNativeLaunchIntercepted?(appId, title)
            return
        }
        if message.name == Self.authHandlerName,
           let jwt = body["jwt"] as? String,
           !jwt.isEmpty
        {
            onAuthTokenCaptured?(jwt)
        }
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
    ) {
        if let url = navigationAction.request.url,
           ProviderWebPortalConfig.isBlockedExternalPurchaseURL(url)
        {
            onBlockedExternalPurchase?()
            decisionHandler(.cancel)
            return
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        guard webView === self.webView else { return }
        onStateChange?(true, webView.canGoBack, webView.canGoForward, webView.title ?? "")
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard webView === self.webView else { return }
        onStateChange?(false, webView.canGoBack, webView.canGoForward, webView.title ?? "")
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        guard webView === self.webView else { return }
        onStateChange?(false, webView.canGoBack, webView.canGoForward, webView.title ?? "")
    }

    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        // Return a real child WKWebView initialized with WebKit's passed configuration so
        // window.opener OAuth callbacks and cookie/credential persistence complete normally.
        let popup = WKWebView(frame: .zero, configuration: configuration)
        popup.navigationDelegate = self
        popup.uiDelegate = self
        #if os(iOS)
        popup.customUserAgent = self.webView?.customUserAgent
        #endif
        activePopup = popup
        onPopupChanged?(popup)
        return popup
    }

    func webViewDidClose(_ webView: WKWebView) {
        if webView === activePopup {
            activePopup = nil
            onPopupChanged?(nil)
        }
    }

    private static func bridgeScript(initialIntercept: Bool) -> String {
        """
        (function() {
          window.__prismNativeIntercept = \(initialIntercept ? "true" : "false");
          try {
            Object.defineProperty(window.navigator, 'standalone', {
              get: function() { return true; },
              configurable: true
            });
          } catch (e) {}
          try {
            if (window.Navigator && window.Navigator.prototype) {
              Object.defineProperty(window.Navigator.prototype, 'standalone', {
                get: function() { return true; },
                configurable: true
              });
            }
          } catch (e) {}

          function fallbackTitle() {
            var raw = (document.title || '').trim();
            if (!raw) return '';
            return raw.replace(/\\s*[|\\-]\\s*GeForce NOW.*$/i, '').trim();
          }

          function extractSessionInfo(bodyText) {
            if (!bodyText || typeof bodyText !== 'string') return null;
            try {
              var json = JSON.parse(bodyText);
              var data = json && (json.sessionRequestData || json);
              if (data && data.appId != null) {
                var title = data.internalTitle ? String(data.internalTitle).trim() : '';
                if (!title) { title = fallbackTitle(); }
                return { appId: String(data.appId), title: title };
              }
            } catch (e) {}
            return null;
          }

          function notifyNative(info) {
            if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.prismNativeLaunch) {
              window.webkit.messageHandlers.prismNativeLaunch.postMessage(info);
              return true;
            }
            return false;
          }

          function captureAuthHeaderValue(val) {
            if (!val || typeof val !== 'string') return;
            var trimmed = val.trim();
            if (trimmed.length < 24) return;
            if (/^GFNJWT\\s+/i.test(trimmed)) {
              var jwt = trimmed.replace(/^GFNJWT\\s+/i, '').trim();
              if (jwt && jwt !== window.__prismLastGfnJwt) {
                window.__prismLastGfnJwt = jwt;
                if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.prismAuthToken) {
                  window.webkit.messageHandlers.prismAuthToken.postMessage({ jwt: jwt });
                }
              }
            }
          }

          function inspectHeaders(headers) {
            if (!headers) return;
            try {
              if (typeof Headers !== 'undefined' && headers instanceof Headers) {
                var hVal = headers.get('Authorization') || headers.get('authorization');
                if (hVal) captureAuthHeaderValue(hVal);
                return;
              }
              if (Array.isArray(headers)) {
                for (var i = 0; i < headers.length; i++) {
                  var pair = headers[i];
                  if (pair && pair.length >= 2 && String(pair[0]).toLowerCase() === 'authorization') {
                    captureAuthHeaderValue(String(pair[1]));
                  }
                }
                return;
              }
              if (typeof headers === 'object') {
                var keys = Object.keys(headers);
                for (var j = 0; j < keys.length; j++) {
                  if (keys[j].toLowerCase() === 'authorization') {
                    captureAuthHeaderValue(String(headers[keys[j]]));
                  }
                }
              }
            } catch (e) {}
          }

          var origFetch = window.fetch;
          if (origFetch) {
            window.fetch = function(input, init) {
              try {
                if (input && typeof input === 'object' && input.headers) {
                  inspectHeaders(input.headers);
                }
                if (init && init.headers) {
                  inspectHeaders(init.headers);
                }
                var urlStr = (typeof input === 'string') ? input : (input && input.url ? input.url : '');
                var method = ((init && init.method) || (input && input.method) || 'GET').toUpperCase();
                if (window.__prismNativeIntercept && method === 'POST' && urlStr.indexOf('/v2/session') !== -1) {
                  var bodyText = (init && typeof init.body === 'string') ? init.body : null;
                  var info = extractSessionInfo(bodyText);
                  if (info && notifyNative(info)) {
                    return Promise.reject(new DOMException('Handed off to PrismPlay native 5K HDR renderer', 'AbortError'));
                  }
                }
              } catch (e) {}
              return origFetch.apply(this, arguments);
            };
          }

          var origOpen = XMLHttpRequest.prototype.open;
          var origSetHeader = XMLHttpRequest.prototype.setRequestHeader;
          var origSend = XMLHttpRequest.prototype.send;
          XMLHttpRequest.prototype.open = function(method, url) {
            this.__prismMethod = (method || 'GET').toUpperCase();
            this.__prismURL = url ? String(url) : '';
            return origOpen.apply(this, arguments);
          };
          XMLHttpRequest.prototype.setRequestHeader = function(name, value) {
            try {
              if (name && String(name).toLowerCase() === 'authorization') {
                captureAuthHeaderValue(String(value));
              }
            } catch (e) {}
            return origSetHeader.apply(this, arguments);
          };
          XMLHttpRequest.prototype.send = function(body) {
            try {
              if (window.__prismNativeIntercept && this.__prismMethod === 'POST' && this.__prismURL && this.__prismURL.indexOf('/v2/session') !== -1) {
                var info = extractSessionInfo(typeof body === 'string' ? body : null);
                if (info && notifyNative(info)) {
                  this.abort();
                  return;
                }
              }
            } catch (e) {}
            return origSend.apply(this, arguments);
          };
        })();
        """
    }
}
#endif
