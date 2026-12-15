import Foundation
import PrismCore

public actor XboxGSSVClient {
    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    public func fetchConsoles(context: XboxStreamingSessionContext) async throws -> [CatalogItem] {
        var req = URLRequest(url: context.baseURL.appending(path: "v6/servers/home"))
        req.setValue("Bearer \(context.token)", forHTTPHeaderField: "Authorization")
        req.setValue("XboxComBrowser", forHTTPHeaderField: "X-Gssv-Client")
        req.setValue(deviceInfoHeader(), forHTTPHeaderField: "X-MS-Device-Info")
        let (data, resp) = try await session.data(for: req)
        guard (resp as? HTTPURLResponse)?.statusCode == 200 else {
            throw ProviderError.networkError("Failed to discover Xbox consoles.")
        }
        struct Resp: Decodable {
            struct Server: Decodable {
                let serverId: String
                let deviceName: String
                let consoleType: String?
                let powerState: String?
            }
            let results: [Server]
        }
        let decoded = try JSONDecoder().decode(Resp.self, from: data)
        return decoded.results.map { server in
            CatalogItem(
                id: server.serverId,
                providerID: .xboxRemote,
                title: server.deviceName,
                subtitle: "\(server.consoleType ?? "Console") · \(server.powerState ?? "Online")",
                isConsoleTarget: true,
                supportsHDR: false,
                supports120Hz: false
            )
        }
    }

    public func fetchCloudCatalog(context: XboxStreamingSessionContext, query: String?) async throws -> [CatalogItem] {
        var req = URLRequest(url: context.baseURL.appending(path: "v2/titles"))
        req.setValue("Bearer \(context.token)", forHTTPHeaderField: "Authorization")
        req.setValue("XboxComBrowser", forHTTPHeaderField: "X-Gssv-Client")
        let (data, resp) = try await session.data(for: req)
        guard (resp as? HTTPURLResponse)?.statusCode == 200 else {
            throw ProviderError.networkError("Failed to fetch Xbox Cloud titles.")
        }
        struct TitlesResp: Decodable {
            struct Entry: Decodable {
                struct Details: Decodable { let productId: String? }
                let titleId: String
                let details: Details?
            }
            let results: [Entry]
        }
        let titles = try JSONDecoder().decode(TitlesResp.self, from: data).results
        let productIDs = Array(Set(titles.compactMap { $0.details?.productId?.uppercased() })).prefix(100)
        let productNames = (try? await fetchProductMetadata(productIDs: Array(productIDs))) ?? [:]

        let mapped: [CatalogItem] = titles.prefix(100).map { entry in
            let pid = entry.details?.productId?.uppercased() ?? ""
            let meta = productNames[pid]
            return CatalogItem(
                id: entry.titleId,
                providerID: .xboxCloud,
                title: meta?.title ?? entry.titleId,
                subtitle: "Console Cloud Streaming",
                artworkURL: meta?.artworkURL,
                supportsHDR: false,
                supports120Hz: false,
                metadata: ["productId": pid]
            )
        }
        if let q = query?.trimmingCharacters(in: .whitespacesAndNewlines), !q.isEmpty {
            return mapped.filter { $0.title.localizedCaseInsensitiveContains(q) }
        }
        return mapped
    }

    public func startSession(
        context: XboxStreamingSessionContext,
        kind: String,
        titleId: String?,
        consoleId: String?
    ) async throws -> URL {
        let body: [String: Any] = [
            "clientSessionId": "",
            "titleId": titleId ?? "",
            "systemUpdateGroup": "",
            "settings": [
                "nanoVersion": "V3;WebrtcTransport.dll",
                "enableTextToSpeech": false,
                "highContrast": 0,
                "locale": "en-US",
                "useIceConnection": false,
                "timezoneOffsetMinutes": TimeZone.current.secondsFromGMT() / 60,
                "sdkType": "web",
                "osName": "windows",
                "enableOptionalDataCollection": false,
            ],
            "serverId": consoleId ?? "",
            "fallbackRegionNames": [] as [String],
        ]
        var req = URLRequest(url: context.baseURL.appending(path: "v5/sessions/\(kind)/play"))
        req.httpMethod = "POST"
        req.setValue("Bearer \(context.token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("XboxComBrowser", forHTTPHeaderField: "X-Gssv-Client")
        req.setValue(deviceInfoHeader(), forHTTPHeaderField: "X-MS-Device-Info")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, resp) = try await session.data(for: req)
        guard (200 ..< 300).contains((resp as? HTTPURLResponse)?.statusCode ?? -1) else {
            let msg = String(data: data, encoding: .utf8) ?? ""
            throw ProviderError.sessionFailed("Xbox session start failed: \(msg)")
        }
        struct SessionResp: Decodable { let sessionPath: String }
        let path = try JSONDecoder().decode(SessionResp.self, from: data).sessionPath
        if path.hasPrefix("http"), let abs = URL(string: path) {
            return abs
        }
        return context.baseURL.appending(path: path)
    }

    public func waitUntilProvisioned(
        sessionURL: URL,
        context: XboxStreamingSessionContext,
        transferToken: @escaping @Sendable () async throws -> String
    ) async throws {
        var sentTransfer = false
        for _ in 0 ..< 180 {
            try Task.checkCancellation()
            var req = URLRequest(url: sessionURL.appending(path: "state"))
            req.setValue("Bearer \(context.token)", forHTTPHeaderField: "Authorization")
            req.setValue("XboxComBrowser", forHTTPHeaderField: "X-Gssv-Client")
            let (data, _) = try await session.data(for: req)
            let json = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
            let state = json["state"] as? String ?? ""
            if state == "Provisioned" {
                return
            }
            if state == "ReadyToConnect", !sentTransfer {
                sentTransfer = true
                let tok = try await transferToken()
                var connReq = URLRequest(url: sessionURL.appending(path: "connect"))
                connReq.httpMethod = "POST"
                connReq.setValue("Bearer \(context.token)", forHTTPHeaderField: "Authorization")
                connReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
                connReq.setValue("XboxComBrowser", forHTTPHeaderField: "X-Gssv-Client")
                connReq.httpBody = try JSONSerialization.data(withJSONObject: ["userToken": tok])
                _ = try await session.data(for: connReq)
            } else if state == "Failed" {
                let details = json["errorDetails"] as? [String: Any]
                throw ProviderError.sessionFailed(details?["message"] as? String ?? "Xbox session provisioning failed.")
            }
            try await Task.sleep(for: .seconds(1))
        }
        throw ProviderError.sessionFailed("Timed out waiting for Xbox session provisioning.")
    }

    public func exchangeSDP(sessionURL: URL, offerSDP: String, context: XboxStreamingSessionContext) async throws -> String {
        let offerBody: [String: Any] = [
            "messageType": "offer",
            "sdp": offerSDP,
            "configuration": [
                "chatConfiguration": [
                    "bytesPerSample": 2,
                    "expectedClipDurationMs": 20,
                    "format": ["codec": "opus", "container": "webm"],
                    "numChannels": 1,
                    "sampleFrequencyHz": 24000,
                ],
                "chat": ["minVersion": 1, "maxVersion": 1],
                "control": ["minVersion": 1, "maxVersion": 3],
                "input": ["minVersion": 1, "maxVersion": 8],
                "message": ["minVersion": 1, "maxVersion": 1],
            ],
        ]
        var postReq = URLRequest(url: sessionURL.appending(path: "sdp"))
        postReq.httpMethod = "POST"
        postReq.setValue("Bearer \(context.token)", forHTTPHeaderField: "Authorization")
        postReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
        postReq.setValue("XboxComBrowser", forHTTPHeaderField: "X-Gssv-Client")
        postReq.httpBody = try JSONSerialization.data(withJSONObject: offerBody)
        _ = try await session.data(for: postReq)

        for _ in 0 ..< 30 {
            try Task.checkCancellation()
            var getReq = URLRequest(url: sessionURL.appending(path: "sdp"))
            getReq.setValue("Bearer \(context.token)", forHTTPHeaderField: "Authorization")
            getReq.setValue("XboxComBrowser", forHTTPHeaderField: "X-Gssv-Client")
            let (data, resp) = try await session.data(for: getReq)
            if (resp as? HTTPURLResponse)?.statusCode != 204, !data.isEmpty,
               let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let exchangeRaw = root["exchangeResponse"] as? String,
               let inner = try? JSONSerialization.jsonObject(with: Data(exchangeRaw.utf8)) as? [String: Any],
               let sdp = inner["sdp"] as? String
            {
                return sdp
            }
            try await Task.sleep(for: .milliseconds(500))
        }
        throw ProviderError.sessionFailed("Timed out waiting for Xbox SDP answer.")
    }

    public func exchangeICE(
        sessionURL: URL,
        localCandidates: [(candidate: String, sdpMid: String, sdpMLineIndex: Int32)],
        context: XboxStreamingSessionContext
    ) async throws -> [(candidate: String, sdpMid: String, sdpMLineIndex: Int32)] {
        let entries: [[String: Any]] = localCandidates.map {
            ["candidate": $0.candidate, "sdpMid": $0.sdpMid, "sdpMLineIndex": Int($0.sdpMLineIndex)]
        }
        var postReq = URLRequest(url: sessionURL.appending(path: "ice"))
        postReq.httpMethod = "POST"
        postReq.setValue("Bearer \(context.token)", forHTTPHeaderField: "Authorization")
        postReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
        postReq.setValue("XboxComBrowser", forHTTPHeaderField: "X-Gssv-Client")
        postReq.httpBody = try JSONSerialization.data(withJSONObject: ["messageType": "iceCandidate", "candidate": entries])
        _ = try await session.data(for: postReq)

        for _ in 0 ..< 25 {
            try Task.checkCancellation()
            var getReq = URLRequest(url: sessionURL.appending(path: "ice"))
            getReq.setValue("Bearer \(context.token)", forHTTPHeaderField: "Authorization")
            getReq.setValue("XboxComBrowser", forHTTPHeaderField: "X-Gssv-Client")
            let (data, resp) = try await session.data(for: getReq)
            if (resp as? HTTPURLResponse)?.statusCode != 204, !data.isEmpty,
               let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let exchangeRaw = root["exchangeResponse"] as? String,
               let list = try? JSONSerialization.jsonObject(with: Data(exchangeRaw.utf8)) as? [[String: Any]]
            {
                return list.compactMap { entry in
                    guard let line = entry["candidate"] as? String, !line.contains("end-of-candidates") else { return nil }
                    let cleaned = line.hasPrefix("a=") ? String(line.dropFirst(2)) : line
                    let mid = entry["sdpMid"] as? String ?? "0"
                    let idx = Int32((entry["sdpMLineIndex"] as? NSNumber)?.intValue ?? 0)
                    return (cleaned, mid, idx)
                }
            }
            try await Task.sleep(for: .milliseconds(500))
        }
        return []
    }

    public func sendKeepAlive(sessionURL: URL, context: XboxStreamingSessionContext) async {
        var req = URLRequest(url: sessionURL.appending(path: "keepalive"))
        req.httpMethod = "POST"
        req.setValue("Bearer \(context.token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("XboxComBrowser", forHTTPHeaderField: "X-Gssv-Client")
        req.httpBody = Data("{}".utf8)
        _ = try? await session.data(for: req)
    }

    public func stopSession(sessionURL: URL, context: XboxStreamingSessionContext) async {
        var req = URLRequest(url: sessionURL)
        req.httpMethod = "DELETE"
        req.setValue("Bearer \(context.token)", forHTTPHeaderField: "Authorization")
        req.setValue("XboxComBrowser", forHTTPHeaderField: "X-Gssv-Client")
        _ = try? await session.data(for: req)
    }

    private func fetchProductMetadata(productIDs: [String]) async throws -> [String: (title: String, artworkURL: URL?)] {
        guard !productIDs.isEmpty else { return [:] }
        var comps = URLComponents(string: "https://catalog.gamepass.com/v3/products")!
        comps.queryItems = [
            URLQueryItem(name: "market", value: "US"),
            URLQueryItem(name: "language", value: "en-US"),
            URLQueryItem(name: "hydration", value: "RemoteHighSapphire0"),
        ]
        var req = URLRequest(url: comps.url!)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Xbox Cloud Gaming Web", forHTTPHeaderField: "calling-app-name")
        req.httpBody = try JSONSerialization.data(withJSONObject: ["Products": productIDs])
        let (data, _) = try await session.data(for: req)
        let root = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        let products = root["Products"] as? [String: [String: Any]] ?? [:]
        var out: [String: (String, URL?)] = [:]
        for (key, val) in products {
            let title = val["ProductTitle"] as? String ?? key
            let imgPath = (val["ImagePoster"] as? [String: Any])?["URL"] as? String
                ?? (val["ImageTile"] as? [String: Any])?["URL"] as? String
            let url = imgPath.flatMap { raw -> URL? in
                let fixed = raw.hasPrefix("//") ? "https:\(raw)" : raw
                return URL(string: fixed)
            }
            out[key.uppercased()] = (title, url)
        }
        return out
    }

    private func deviceInfoHeader() -> String {
        let obj: [String: Any] = [
            "appInfo": [
                "env": [
                    "clientAppId": "www.xbox.com",
                    "clientAppType": "browser",
                    "clientAppVersion": "29.9.35",
                    "clientSdkVersion": "10.6.8",
                    "httpEnvironment": "prod",
                    "sdkInstallId": "",
                ]
            ],
            "dev": [
                "hw": ["make": "Microsoft", "model": "unknown", "platformType": "desktop", "sdktype": "web"],
                "os": ["name": "windows", "ver": "22631.2715", "platform": "desktop"],
                "displayInfo": ["dimensions": ["widthInPixels": 4096, "heightInPixels": 2160], "pixelDensity": ["dpiX": 1, "dpiY": 1]],
                "browser": ["browserName": "edge", "browserVersion": "140.0.3485.66"],
            ],
        ]
        let data = (try? JSONSerialization.data(withJSONObject: obj)) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }
}
