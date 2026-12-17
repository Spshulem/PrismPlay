import Darwin
import Foundation
@preconcurrency import Network
import Observation
import PrismCore
import ProviderGFN
import ProviderMoonlight
import ProviderPlayStation
import ProviderXbox

public nonisolated struct TVCompanionTransferPayload: Codable, Sendable {
    public var senderName: String?
    public var gfnTokens: GFNSessionTokens?
    public var xboxAccount: XboxStoredAccount?
    public var psnSnapshot: PlayStationRemoteProvider.CompanionSnapshot?
    public var moonlightHosts: [ManualHostEntry]?
    public var favorites: [CatalogItem]?
    public var enabledProviderIDs: [String]?
    public var qualityConfig: StreamQualityConfig?
    public var psnRedirectURL: String?
    public var psnClientDUID: String?
    public var gfnPortalJWT: String?

    public init(
        senderName: String? = nil,
        gfnTokens: GFNSessionTokens? = nil,
        xboxAccount: XboxStoredAccount? = nil,
        psnSnapshot: PlayStationRemoteProvider.CompanionSnapshot? = nil,
        moonlightHosts: [ManualHostEntry]? = nil,
        favorites: [CatalogItem]? = nil,
        enabledProviderIDs: [String]? = nil,
        qualityConfig: StreamQualityConfig? = nil,
        psnRedirectURL: String? = nil,
        psnClientDUID: String? = nil,
        gfnPortalJWT: String? = nil
    ) {
        self.senderName = senderName
        self.gfnTokens = gfnTokens
        self.xboxAccount = xboxAccount
        self.psnSnapshot = psnSnapshot
        self.moonlightHosts = moonlightHosts
        self.favorites = favorites
        self.enabledProviderIDs = enabledProviderIDs
        self.qualityConfig = qualityConfig
        self.psnRedirectURL = psnRedirectURL
        self.psnClientDUID = psnClientDUID
        self.gfnPortalJWT = gfnPortalJWT
    }
}

public nonisolated struct TVPairingTarget: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let host: String
    public let port: Int
    public let pin: String?
    public let endpoint: NWEndpoint?

    public init(
        id: String? = nil,
        name: String,
        host: String,
        port: Int,
        pin: String? = nil,
        endpoint: NWEndpoint? = nil
    ) {
        self.id = id ?? "\(host):\(port):\(name)"
        self.name = name
        self.host = host
        self.port = port
        self.pin = pin
        self.endpoint = endpoint
    }

    public static func == (lhs: TVPairingTarget, rhs: TVPairingTarget) -> Bool {
        lhs.id == rhs.id && lhs.host == rhs.host && lhs.port == rhs.port && lhs.pin == rhs.pin
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(id)
        hasher.combine(host)
        hasher.combine(port)
        hasher.combine(pin)
    }

    public static func parseDeepLink(_ url: URL) -> TVPairingTarget? {
        guard url.scheme?.lowercased() == "prismplay",
              url.host?.lowercased() == "tv-pair",
              let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
        else { return nil }
        let query = Dictionary(
            comps.queryItems?.compactMap { item in
                item.value.map { (item.name.lowercased(), $0) }
            } ?? [],
            uniquingKeysWith: { _, latest in latest }
        )
        guard let host = query["host"], !host.isEmpty,
              let portStr = query["port"], let port = Int(portStr), port > 0
        else { return nil }
        let pin = query["pin"]
        let name = query["name"]?.isEmpty == false ? query["name"]! : "Apple TV (\(host))"
        return TVPairingTarget(
            id: "deeplink:\(host):\(port)",
            name: name,
            host: host,
            port: port,
            pin: pin
        )
    }
}

@MainActor
@Observable
public final class TVCompanionPairingServer {
    public static let bonjourServiceType = "_prismplay-pair._tcp"

    public private(set) var pin: String = ""
    public private(set) var port: UInt16 = 0
    public private(set) var hostAddress: String?
    public private(set) var statusMessage: String = "Preparing local pairing server…"
    public private(set) var didCompleteTransfer = false
    public private(set) var lastSummary: String?

    private var listener: NWListener?
    private let queue = DispatchQueue(label: "org.prismplay.tvpairing.server")
    private var receiveHandler: (@MainActor @Sendable (TVCompanionTransferPayload) async throws -> String)?

    public init() {}

    public var pairingURL: URL? {
        guard let hostAddress, port > 0, !pin.isEmpty else { return nil }
        var comps = URLComponents()
        comps.scheme = "http"
        comps.host = hostAddress
        comps.port = Int(port)
        comps.path = "/pair"
        comps.queryItems = [URLQueryItem(name: "pin", value: pin)]
        return comps.url
    }

    public var deepLinkURL: URL? {
        guard let hostAddress, port > 0, !pin.isEmpty else { return nil }
        var comps = URLComponents()
        comps.scheme = "prismplay"
        comps.host = "tv-pair"
        comps.queryItems = [
            URLQueryItem(name: "host", value: hostAddress),
            URLQueryItem(name: "port", value: "\(port)"),
            URLQueryItem(name: "pin", value: pin),
        ]
        return comps.url
    }

    public func start(
        onReceivePayload: @escaping @MainActor @Sendable (TVCompanionTransferPayload) async throws -> String
    ) {
        stop()
        didCompleteTransfer = false
        lastSummary = nil
        receiveHandler = onReceivePayload

        let randomPin = String(format: "%06d", Int.random(in: 100_000 ... 999_999))
        pin = randomPin
        hostAddress = Self.resolveLocalIPv4Address()
        statusMessage = hostAddress != nil
            ? "Scan QR code with your iPhone or open PrismPlay on iPhone/Mac."
            : "Connect Apple TV to Wi-Fi or Ethernet to start pairing."

        do {
            let params = NWParameters.tcp
            params.includePeerToPeer = true
            let nwListener = try NWListener(using: params)
            let tvName = Self.resolvedDeviceName()
            nwListener.service = NWListener.Service(name: tvName, type: Self.bonjourServiceType)

            nwListener.stateUpdateHandler = { [weak self, randomPin] state in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    switch state {
                    case .ready:
                        if let boundPort = self.listener?.port?.rawValue {
                            self.port = boundPort
                        }
                        if self.hostAddress == nil {
                            self.hostAddress = Self.resolveLocalIPv4Address()
                        }
                        self.statusMessage = "Waiting for iPhone or Mac · PIN \(randomPin)"
                    case let .failed(error):
                        self.statusMessage = "Pairing server error: \(error.localizedDescription)"
                    default:
                        break
                    }
                }
            }

            let pairingQueue = self.queue
            let serverRef: @Sendable () -> TVCompanionPairingServer? = { [weak self] in self }
            nwListener.newConnectionHandler = { [serverRef, randomPin, pairingQueue] connection in
                guard serverRef() != nil else {
                    connection.cancel()
                    return
                }
                connection.start(queue: pairingQueue)
                Self.readHTTPRequest(connection: connection, buffer: Data()) { method, path, headers, body in
                    Task { @MainActor in
                        guard let server = serverRef() else {
                            connection.cancel()
                            return
                        }
                        await server.handleHTTPRequest(
                            connection: connection,
                            method: method,
                            path: path,
                            headers: headers,
                            body: body,
                            expectedPin: randomPin,
                            host: server.hostAddress ?? "127.0.0.1",
                            port: server.port
                        )
                    }
                }
            }

            self.listener = nwListener
            nwListener.start(queue: queue)
        } catch {
            statusMessage = "Unable to start pairing server: \(error.localizedDescription)"
        }
    }

    public func stop() {
        listener?.cancel()
        listener = nil
        receiveHandler = nil
    }

    private func handleHTTPRequest(
        connection: NWConnection,
        method: String,
        path: String,
        headers: [String: String],
        body: Data,
        expectedPin: String,
        host: String,
        port: UInt16
    ) async {
        let upperMethod = method.uppercased()
        if upperMethod == "GET" && (path.hasPrefix("/pair") || path == "/") {
            let html = Self.makeCompanionWebHTML(host: host, port: port, pin: expectedPin)
            Self.sendHTTPResponse(
                connection: connection,
                statusLine: "200 OK",
                contentType: "text/html; charset=utf-8",
                body: Data(html.utf8)
            )
            return
        }

        if upperMethod == "POST" && path.hasPrefix("/transfer") {
            let providedPin = headers["x-prism-pin"] ?? Self.queryParam("pin", from: path)
            guard providedPin == expectedPin else {
                Self.sendHTTPResponse(
                    connection: connection,
                    statusLine: "401 Unauthorized",
                    contentType: "application/json",
                    body: Data(#"{"ok":false,"error":"Invalid pairing PIN."}"#.utf8)
                )
                return
            }

            do {
                let payload = try JSONDecoder().decode(TVCompanionTransferPayload.self, from: body)
                guard let handler = receiveHandler else {
                    Self.sendHTTPResponse(
                        connection: connection,
                        statusLine: "503 Service Unavailable",
                        contentType: "application/json",
                        body: Data(#"{"ok":false,"error":"Pairing session closed."}"#.utf8)
                    )
                    return
                }
                let summary = try await handler(payload)
                lastSummary = summary
                didCompleteTransfer = true
                statusMessage = summary

                let respObj = ["ok": true, "summary": summary] as [String: Any]
                let respData = (try? JSONSerialization.data(withJSONObject: respObj)) ?? Data(#"{"ok":true}"#.utf8)
                Self.sendHTTPResponse(
                    connection: connection,
                    statusLine: "200 OK",
                    contentType: "application/json",
                    body: respData
                )
            } catch {
                let errObj = ["ok": false, "error": error.localizedDescription] as [String: Any]
                let errData = (try? JSONSerialization.data(withJSONObject: errObj)) ?? Data(#"{"ok":false}"#.utf8)
                Self.sendHTTPResponse(
                    connection: connection,
                    statusLine: "400 Bad Request",
                    contentType: "application/json",
                    body: errData
                )
            }
            return
        }

        Self.sendHTTPResponse(
            connection: connection,
            statusLine: "404 Not Found",
            contentType: "application/json",
            body: Data(#"{"ok":false,"error":"Not found"}"#.utf8)
        )
    }

    private nonisolated static func readHTTPRequest(
        connection: NWConnection,
        buffer: Data,
        completion: @escaping @Sendable (String, String, [String: String], Data) -> Void
    ) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { chunk, _, isComplete, error in
            var nextBuf = buffer
            if let chunk {
                nextBuf.append(chunk)
            }
            if let sep = nextBuf.range(of: Data("\r\n\r\n".utf8)) {
                let headerData = nextBuf[..<sep.lowerBound]
                let bodySoFar = nextBuf[sep.upperBound...]
                let headerText = String(data: headerData, encoding: .utf8) ?? ""
                let lines = headerText.components(separatedBy: "\r\n")
                let requestLine = lines.first ?? "GET / HTTP/1.1"
                let parts = requestLine.split(separator: " ")
                let method = parts.first.map(String.init) ?? "GET"
                let path = parts.dropFirst().first.map(String.init) ?? "/"

                var headers: [String: String] = [:]
                for line in lines.dropFirst() {
                    if let idx = line.firstIndex(of: ":") {
                        let k = line[..<idx].trimmingCharacters(in: .whitespaces).lowercased()
                        let v = line[line.index(after: idx)...].trimmingCharacters(in: .whitespaces)
                        headers[k] = v
                    }
                }
                let contentLength = Int(headers["content-length"] ?? "0") ?? 0
                if bodySoFar.count >= contentLength || isComplete || error != nil {
                    let body = Data(bodySoFar.prefix(max(0, contentLength)))
                    completion(method, path, headers, body)
                    return
                }
            } else if isComplete || error != nil || nextBuf.count > 2_097_152 {
                completion("GET", "/", [:], Data())
                return
            }
            readHTTPRequest(connection: connection, buffer: nextBuf, completion: completion)
        }
    }

    private nonisolated static func sendHTTPResponse(
        connection: NWConnection,
        statusLine: String,
        contentType: String,
        body: Data
    ) {
        let header = "HTTP/1.1 \(statusLine)\r\nContent-Type: \(contentType)\r\nContent-Length: \(body.count)\r\nConnection: close\r\nCache-Control: no-store\r\n\r\n"
        var payload = Data(header.utf8)
        payload.append(body)
        connection.send(content: payload, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    private nonisolated static func queryParam(_ name: String, from path: String) -> String? {
        guard let comps = URLComponents(string: "http://localhost\(path)") else { return nil }
        return comps.queryItems?.first(where: { $0.name.lowercased() == name.lowercased() })?.value
    }

    private static func resolvedDeviceName() -> String {
        let host = ProcessInfo.processInfo.hostName.split(separator: ".").first.map(String.init) ?? "Apple TV"
        return host.isEmpty ? "PrismPlay Apple TV" : "PrismPlay (\(host))"
    }

    public nonisolated static func resolveLocalIPv4Address() -> String? {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let firstAddr = ifaddr else { return nil }
        defer { freeifaddrs(ifaddr) }

        var preferred: String?
        var fallback: String?

        for ptr in sequence(first: firstAddr, next: { $0.pointee.ifa_next }) {
            let interface = ptr.pointee
            let flags = Int32(interface.ifa_flags)
            guard (flags & IFF_UP) == IFF_UP,
                  (flags & IFF_LOOPBACK) == 0,
                  let addr = interface.ifa_addr,
                  addr.pointee.sa_family == UInt8(AF_INET)
            else { continue }

            var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let result = getnameinfo(
                addr,
                socklen_t(addr.pointee.sa_len),
                &hostname,
                socklen_t(hostname.count),
                nil,
                0,
                NI_NUMERICHOST
            )
            guard result == 0 else { continue }
            let ip = String(cString: hostname)
            guard !ip.hasPrefix("169.254.") else { continue }
            let name = String(cString: interface.ifa_name)
            if name == "en0" || name == "en1" {
                preferred = ip
                break
            } else if fallback == nil {
                fallback = ip
            }
        }
        return preferred ?? fallback
    }

    private static func htmlEscape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    private static func makeCompanionWebHTML(host: String, port: UInt16, pin: String) -> String {
        let clientDUID = PSNAuthAndDiscoveryClient.getOrCreateClientDUID()
        let psnAuthURL = PSNAuthAndDiscoveryClient.buildAuthorizeURL(clientDUID: clientDUID)?.absoluteString ?? "https://auth.api.sonyentertainmentnetwork.com/"
        let deepLink = "prismplay://tv-pair?host=\(host)&port=\(port)&pin=\(pin)"
        return """
        <!doctype html>
        <html lang="en">
        <head>
        <meta charset="utf-8" />
        <meta name="viewport" content="width=device-width, initial-scale=1" />
        <title>PrismPlay Apple TV Pairing</title>
        <style>
          body { font-family: -apple-system, BlinkMacSystemFont, sans-serif; background: #0b1220; color: #f1f5f9; margin: 0; padding: 20px; }
          .wrap { max-width: 520px; margin: 0 auto; display: flex; flex-direction: column; gap: 16px; }
          .card { background: #141e33; border: 1px solid rgba(255,255,255,0.12); border-radius: 16px; padding: 18px; }
          h1 { margin: 0 0 6px; font-size: 22px; }
          h2 { margin: 0 0 8px; font-size: 16px; }
          p { margin: 0 0 12px; color: #94a3b8; font-size: 14px; line-height: 1.45; }
          .btn { display: block; text-align: center; text-decoration: none; font-weight: 600; font-size: 15px; border: 0; border-radius: 12px; padding: 13px 16px; cursor: pointer; width: 100%; box-sizing: border-box; }
          .primary { background: #3b82f6; color: #fff; }
          .secondary { background: #1e293b; color: #e2e8f0; border: 1px solid rgba(255,255,255,0.16); }
          input, textarea { width: 100%; box-sizing: border-box; background: #0b1220; color: #f8fafc; border: 1px solid rgba(255,255,255,0.2); border-radius: 10px; padding: 10px 12px; font-size: 13px; margin-bottom: 10px; }
          .pin { font-family: ui-monospace, monospace; font-size: 22px; letter-spacing: 4px; color: #38bdf8; }
          #status { font-size: 14px; color: #34d399; min-height: 20px; }
        </style>
        </head>
        <body>
        <div class="wrap">
          <div class="card">
            <h1>Pair with Apple TV</h1>
            <p>Pairing PIN: <span class="pin">\(htmlEscape(pin))</span></p>
            <p>If PrismPlay is installed on this iPhone or Mac, tap below to send your signed-in accounts, consoles, and favorites directly over Wi-Fi:</p>
            <a class="btn primary" href="\(htmlEscape(deepLink))">Open PrismPlay &amp; Send Accounts</a>
          </div>
          <div class="card">
            <h2>Or Send PlayStation Login from Safari</h2>
            <p>1. Tap Sign In to Sony PSN. 2. After login stops at a blank redirect page, copy the full address bar URL and paste it below:</p>
            <a class="btn secondary" target="_blank" rel="noopener" href="\(htmlEscape(psnAuthURL))" style="margin-bottom:10px;">1. Sign In to Sony PSN</a>
            <textarea id="psnUrl" rows="2" placeholder="Paste https://remoteplay.dl.playstation.net/remoteplay/redirect?code=..."></textarea>
            <button class="btn primary" onclick="sendPSN()">2. Send PlayStation Login to TV</button>
          </div>
          <div id="status"></div>
        </div>
        <script>
        async function sendPSN() {
          const url = document.getElementById('psnUrl').value.trim();
          const st = document.getElementById('status');
          if (!url) { st.textContent = 'Paste the PlayStation redirect URL first.'; return; }
          st.textContent = 'Sending to Apple TV...';
          try {
            const res = await fetch('/transfer', {
              method: 'POST',
              headers: { 'Content-Type': 'application/json', 'X-Prism-Pin': '\(htmlEscape(pin))' },
              body: JSON.stringify({ senderName: 'Safari Companion', psnRedirectURL: url, psnClientDUID: '\(htmlEscape(clientDUID))' })
            });
            const data = await res.json();
            st.textContent = data.ok ? ('Done: ' + (data.summary || 'Synced to Apple TV!')) : ('Error: ' + (data.error || 'Failed'));
          } catch (e) {
            st.textContent = 'Failed: ' + e;
          }
        }
        </script>
        </body>
        </html>
        """
    }
}

@MainActor
@Observable
public final class TVCompanionDiscoveryBrowser {
    public private(set) var discoveredTVs: [TVPairingTarget] = []
    public private(set) var isScanning = false

    private var browser: NWBrowser?
    private let queue = DispatchQueue(label: "org.prismplay.tvpairing.browser")

    public init() {}

    public func startScanning() {
        stopScanning()
        isScanning = true
        discoveredTVs = []

        let params = NWParameters.tcp
        params.includePeerToPeer = true
        let nwBrowser = NWBrowser(
            for: .bonjour(type: TVCompanionPairingServer.bonjourServiceType, domain: "local."),
            using: params
        )
        nwBrowser.browseResultsChangedHandler = { [weak self] results, _ in
            var targets: [TVPairingTarget] = []
            for result in results {
                if case let .service(name, type, domain, _) = result.endpoint {
                    targets.append(
                        TVPairingTarget(
                            id: "\(name).\(type).\(domain)",
                            name: name,
                            host: "",
                            port: 0,
                            pin: nil,
                            endpoint: result.endpoint
                        )
                    )
                }
            }
            Task { @MainActor [weak self] in
                self?.discoveredTVs = targets
            }
        }
        self.browser = nwBrowser
        nwBrowser.start(queue: queue)
    }

    public func stopScanning() {
        browser?.cancel()
        browser = nil
        isScanning = false
    }

    public func sendPayload(
        _ payload: TVCompanionTransferPayload,
        host: String,
        port: Int,
        pin: String,
        endpoint: NWEndpoint? = nil
    ) async throws -> String {
        let trimmedPin = pin.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmedPin.count == 6 else {
            throw ProviderError.sessionFailed("Enter the 6-digit pairing PIN shown on Apple TV.")
        }
        let body = try JSONEncoder().encode(payload)

        if let endpoint, host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return try await sendViaEndpoint(endpoint, body: body, pin: trimmedPin)
        }

        let trimmedHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedHost.isEmpty, port > 0,
              let url = URL(string: "http://\(trimmedHost):\(port)/transfer")
        else {
            throw ProviderError.networkError("Enter a valid Apple TV IP address and port.")
        }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 15
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(trimmedPin, forHTTPHeaderField: "X-Prism-Pin")
        req.httpBody = body

        let (data, resp) = try await URLSession.shared.data(for: req)
        return try Self.parseTransferResponse(data: data, statusCode: (resp as? HTTPURLResponse)?.statusCode ?? 0)
    }

    private func sendViaEndpoint(_ endpoint: NWEndpoint, body: Data, pin: String) async throws -> String {
        let header = "POST /transfer HTTP/1.1\r\nHost: apple-tv.local\r\nContent-Type: application/json\r\nContent-Length: \(body.count)\r\nX-Prism-Pin: \(pin)\r\nConnection: close\r\n\r\n"
        let reqData: Data = {
            var data = Data(header.utf8)
            data.append(body)
            return data
        }()

        let conn = NWConnection(to: endpoint, using: .tcp)
        let q = self.queue
        return try await withCheckedThrowingContinuation { continuation in
            conn.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    conn.send(content: reqData, completion: .contentProcessed { sendErr in
                        if let sendErr {
                            conn.cancel()
                            continuation.resume(throwing: sendErr)
                            return
                        }
                        Self.readAll(connection: conn, acc: Data()) { result in
                            conn.cancel()
                            switch result {
                            case let .success(raw):
                                do {
                                    let summary = try Self.parseRawHTTPResponse(raw)
                                    continuation.resume(returning: summary)
                                } catch {
                                    continuation.resume(throwing: error)
                                }
                            case let .failure(err):
                                continuation.resume(throwing: err)
                            }
                        }
                    })
                case let .failed(err):
                    conn.cancel()
                    continuation.resume(throwing: err)
                default:
                    break
                }
            }
            conn.start(queue: q)
        }
    }

    private nonisolated static func readAll(
        connection: NWConnection,
        acc: Data,
        completion: @escaping @Sendable (Result<Data, Error>) -> Void
    ) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { chunk, _, isComplete, error in
            var next = acc
            if let chunk { next.append(chunk) }
            if isComplete {
                completion(.success(next))
            } else if let error {
                if !next.isEmpty { completion(.success(next)) }
                else { completion(.failure(error)) }
            } else {
                readAll(connection: connection, acc: next, completion: completion)
            }
        }
    }

    private nonisolated static func parseRawHTTPResponse(_ raw: Data) throws -> String {
        guard let sep = raw.range(of: Data("\r\n\r\n".utf8)) else {
            throw ProviderError.networkError("Invalid response from Apple TV.")
        }
        let headerStr = String(data: raw[..<sep.lowerBound], encoding: .utf8) ?? ""
        let statusCode = headerStr.split(separator: " ").dropFirst().first.flatMap { Int($0) } ?? 0
        let body = Data(raw[sep.upperBound...])
        return try parseTransferResponse(data: body, statusCode: statusCode)
    }

    private nonisolated static func parseTransferResponse(data: Data, statusCode: Int) throws -> String {
        struct Resp: Decodable { let ok: Bool?; let summary: String?; let error: String? }
        let decoded = try? JSONDecoder().decode(Resp.self, from: data)
        guard (200 ..< 300).contains(statusCode), decoded?.ok == true else {
            throw ProviderError.sessionFailed(decoded?.error ?? "Apple TV rejected transfer (HTTP \(statusCode)).")
        }
        return decoded?.summary ?? "Synced accounts to Apple TV."
    }
}
