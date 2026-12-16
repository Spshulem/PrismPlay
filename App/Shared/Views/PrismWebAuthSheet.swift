import PrismCore
import SwiftUI
#if !os(tvOS)
import WebKit
#endif

public struct PrismWebAuthRequest: Identifiable {
    public let id = UUID()
    public let title: String
    public let url: URL
    public let callbackScheme: String
    public let onComplete: @MainActor (Result<URL, Error>) -> Void

    public init(
        title: String,
        url: URL,
        callbackScheme: String,
        onComplete: @escaping @MainActor (Result<URL, Error>) -> Void
    ) {
        self.title = title
        self.url = url
        self.callbackScheme = callbackScheme
        self.onComplete = onComplete
    }
}

#if os(tvOS)
public struct PrismWebAuthSheet: View {
    public let request: PrismWebAuthRequest

    public init(request: PrismWebAuthRequest) {
        self.request = request
    }

    public var body: some View {
        ContentUnavailableView(
            "Web Sign-In Unavailable on Apple TV",
            systemImage: "qrcode",
            description: Text("Use Code / QR sign-in on Apple TV.")
        )
    }
}
#else
public struct PrismWebAuthSheet: View {
    public let request: PrismWebAuthRequest
    @State private var isLoading = true

    public init(request: PrismWebAuthRequest) {
        self.request = request
    }

    public var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if isLoading {
                    ProgressView()
                        .progressViewStyle(.linear)
                }

                PrismWebAuthWebView(
                    url: request.url,
                    callbackScheme: request.callbackScheme,
                    onLoadingChanged: { loading in
                        isLoading = loading
                    },
                    onComplete: request.onComplete
                )

                Text("In-app sign-in intercepts OAuth redirects automatically. Need passkeys or external Safari? Use Code / QR Sign-In.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
            }
            .navigationTitle(request.title)
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", role: .cancel) {
                        request.onComplete(.failure(CancellationError()))
                    }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 520, minHeight: 680)
        #endif
    }
}

#if os(macOS)
private struct PrismWebAuthWebView: NSViewRepresentable {
    let url: URL
    let callbackScheme: String
    let onLoadingChanged: @MainActor (Bool) -> Void
    let onComplete: @MainActor (Result<URL, Error>) -> Void

    func makeCoordinator() -> PrismWebAuthCoordinator {
        PrismWebAuthCoordinator(
            callbackScheme: callbackScheme,
            onLoadingChanged: onLoadingChanged,
            onComplete: onComplete
        )
    }

    func makeNSView(context: Context) -> WKWebView {
        let webView = context.coordinator.makeConfiguredWebView()
        webView.load(URLRequest(url: url))
        return webView
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {}
}
#else
private struct PrismWebAuthWebView: UIViewRepresentable {
    let url: URL
    let callbackScheme: String
    let onLoadingChanged: @MainActor (Bool) -> Void
    let onComplete: @MainActor (Result<URL, Error>) -> Void

    func makeCoordinator() -> PrismWebAuthCoordinator {
        PrismWebAuthCoordinator(
            callbackScheme: callbackScheme,
            onLoadingChanged: onLoadingChanged,
            onComplete: onComplete
        )
    }

    func makeUIView(context: Context) -> WKWebView {
        let webView = context.coordinator.makeConfiguredWebView()
        webView.load(URLRequest(url: url))
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}
}
#endif

@MainActor
private final class PrismWebAuthCoordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
    private let callbackScheme: String
    private let onLoadingChanged: @MainActor (Bool) -> Void
    private let onComplete: @MainActor (Result<URL, Error>) -> Void
    private var hasCompleted = false

    init(
        callbackScheme: String,
        onLoadingChanged: @escaping @MainActor (Bool) -> Void,
        onComplete: @escaping @MainActor (Result<URL, Error>) -> Void
    ) {
        self.callbackScheme = callbackScheme.lowercased()
        self.onLoadingChanged = onLoadingChanged
        self.onComplete = onComplete
    }

    func makeConfiguredWebView() -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        config.preferences.javaScriptCanOpenWindowsAutomatically = true
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = self
        webView.uiDelegate = self
        return webView
    }

    private func isCallbackURL(_ url: URL) -> Bool {
        let target = callbackScheme.lowercased()
        if target.hasPrefix("https://") || target.hasPrefix("http://") {
            return url.absoluteString.lowercased().hasPrefix(target)
        }
        if target == "http" || target == "localhost" {
            let host = url.host?.lowercased() ?? ""
            return host == "localhost" || host == "127.0.0.1" || host == "::1"
        }
        return url.scheme?.lowercased() == target
    }

    private func finish(_ result: Result<URL, Error>) {
        guard !hasCompleted else { return }
        hasCompleted = true
        onLoadingChanged(false)
        onComplete(result)
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
    ) {
        if let targetURL = navigationAction.request.url, isCallbackURL(targetURL) {
            decisionHandler(.cancel)
            finish(.success(targetURL))
            return
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        if !hasCompleted {
            onLoadingChanged(true)
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        onLoadingChanged(false)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        let nsError = error as NSError
        if let failingURL = nsError.userInfo[NSURLErrorFailingURLErrorKey] as? URL, isCallbackURL(failingURL) {
            finish(.success(failingURL))
            return
        }
        onLoadingChanged(false)
    }

    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        if let url = navigationAction.request.url {
            if isCallbackURL(url) {
                finish(.success(url))
            } else {
                webView.load(navigationAction.request)
            }
        }
        return nil
    }
}
#endif
