import PrismCore
import SwiftUI
import WebKit

public enum ProviderWebPortalConfig {
    public static func url(for providerID: ProviderID) -> URL? {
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
    }

    public static func supportsNativeLaunchInterception(_ providerID: ProviderID) -> Bool {
        providerID == .geforceNow
    }
}

public struct ProviderWebPortalView: View {
    @Bindable var model: AppViewModel
    public let providerID: ProviderID
    public let portalURL: URL

    @State private var interceptNativeLaunch = true
    @State private var isLoading = true
    @State private var canGoBack = false
    @State private var canGoForward = false
    @State private var currentTitle: String = ""
    @State private var commandNonce = 0
    @State private var pendingCommand: PortalCommand?

    public enum PortalCommand: Equatable {
        case goBack
        case goForward
        case reload
        case home
    }

    public init(model: AppViewModel, providerID: ProviderID, portalURL: URL) {
        self.model = model
        self.providerID = providerID
        self.portalURL = portalURL
    }

    public var body: some View {
        VStack(spacing: 0) {
            controlsBar
            if isLoading {
                ProgressView()
                    .progressViewStyle(.linear)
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
                }
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var controlsBar: some View {
        HStack(spacing: 10) {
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
                        model.isFavorite(captured) ? "Saved" : "Save Game",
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
                .help("When enabled, clicking Play inside the GeForce NOW portal launches PrismPlay's native 5K/120Hz/10-bit HDR Metal stream.")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .prismGlassCard(cornerRadius: 0)
    }

    private func send(_ cmd: PortalCommand) {
        pendingCommand = cmd
        commandNonce &+= 1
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

    func makeCoordinator() -> PortalWebCoordinator {
        PortalWebCoordinator(
            homeURL: url,
            interceptNativeLaunch: interceptNativeLaunch,
            onStateChange: onStateChange,
            onNativeLaunchIntercepted: onNativeLaunchIntercepted
        )
    }

    func makeNSView(context: Context) -> WKWebView {
        let webView = context.coordinator.makeWebView()
        webView.load(URLRequest(url: url))
        return webView
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {
        context.coordinator.sync(webView: nsView, interceptNativeLaunch: interceptNativeLaunch, command: command, nonce: commandNonce)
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

    func makeCoordinator() -> PortalWebCoordinator {
        PortalWebCoordinator(
            homeURL: url,
            interceptNativeLaunch: interceptNativeLaunch,
            onStateChange: onStateChange,
            onNativeLaunchIntercepted: onNativeLaunchIntercepted
        )
    }

    func makeUIView(context: Context) -> WKWebView {
        let webView = context.coordinator.makeWebView()
        webView.load(URLRequest(url: url))
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {
        context.coordinator.sync(webView: uiView, interceptNativeLaunch: interceptNativeLaunch, command: command, nonce: commandNonce)
    }
}
#endif

@MainActor
private final class PortalWebCoordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
    private static let handlerName = "prismNativeLaunch"

    private let homeURL: URL
    private var interceptEnabled: Bool
    private var lastCommandNonce = 0
    private weak var webView: WKWebView?
    private let onStateChange: @MainActor (Bool, Bool, Bool, String) -> Void
    private let onNativeLaunchIntercepted: @MainActor (String, String) -> Void

    init(
        homeURL: URL,
        interceptNativeLaunch: Bool,
        onStateChange: @escaping @MainActor (Bool, Bool, Bool, String) -> Void,
        onNativeLaunchIntercepted: @escaping @MainActor (String, String) -> Void
    ) {
        self.homeURL = homeURL
        self.interceptEnabled = interceptNativeLaunch
        self.onStateChange = onStateChange
        self.onNativeLaunchIntercepted = onNativeLaunchIntercepted
    }

    func makeWebView() -> WKWebView {
        let contentController = WKUserContentController()
        let proxy = WeakScriptMessageHandler(delegate: self)
        contentController.add(proxy, name: Self.handlerName)

        let script = WKUserScript(
            source: Self.bridgeScript(initialIntercept: interceptEnabled),
            injectionTime: .atDocumentStart,
            forMainFrameOnly: false
        )
        contentController.addUserScript(script)

        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        config.userContentController = contentController
        #if !os(macOS)
        config.allowsInlineMediaPlayback = true
        #endif
        config.mediaTypesRequiringUserActionForPlayback = []
        config.preferences.javaScriptCanOpenWindowsAutomatically = true

        let wv = WKWebView(frame: .zero, configuration: config)
        wv.navigationDelegate = self
        wv.uiDelegate = self
        #if os(iOS)
        wv.customUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"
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
        }
    }

    func handleScriptMessage(_ message: WKScriptMessage) {
        guard message.name == Self.handlerName,
              let body = message.body as? [String: Any],
              let appId = body["appId"] as? String,
              !appId.isEmpty
        else { return }
        let title = (body["title"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "Cloud Game (\(appId))"
        onNativeLaunchIntercepted(appId, title)
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        onStateChange(true, webView.canGoBack, webView.canGoForward, webView.title ?? "")
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        onStateChange(false, webView.canGoBack, webView.canGoForward, webView.title ?? "")
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        onStateChange(false, webView.canGoBack, webView.canGoForward, webView.title ?? "")
    }

    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        if navigationAction.request.url != nil {
            webView.load(navigationAction.request)
        }
        return nil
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

          var origFetch = window.fetch;
          if (origFetch) {
            window.fetch = function(input, init) {
              try {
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
          var origSend = XMLHttpRequest.prototype.send;
          XMLHttpRequest.prototype.open = function(method, url) {
            this.__prismMethod = (method || 'GET').toUpperCase();
            this.__prismURL = url ? String(url) : '';
            return origOpen.apply(this, arguments);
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
