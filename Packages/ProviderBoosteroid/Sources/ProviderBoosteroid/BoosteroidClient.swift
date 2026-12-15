import Foundation
import PrismCore

public struct BoosteroidSessionTokens: Codable, Sendable, Equatable {
    public let accessToken: String
    public let refreshToken: String?
    public let userID: String
    public let accountName: String
    public let subscriptionTier: String?
    public let expiresAt: Date

    public var isExpired: Bool {
        Date() >= expiresAt.addingTimeInterval(-60)
    }
}

public struct BoosteroidGateway: Identifiable, Codable, Sendable, Equatable {
    public let id: Int
    public let name: String
    public let host: String
    public let latencyMs: Int?

    public init(id: Int, name: String, host: String, latencyMs: Int? = nil) {
        self.id = id
        self.name = name
        self.host = host
        self.latencyMs = latencyMs
    }
}

public struct BoosteroidSessionDetails: Codable, Sendable, Equatable {
    public let sessionId: String
    public let gatewayHost: String
    public let query: String
    public let callToken: String?

    public init(sessionId: String, gatewayHost: String, query: String, callToken: String? = nil) {
        self.sessionId = sessionId
        self.gatewayHost = gatewayHost
        self.query = query
        self.callToken = callToken
    }
}

/// Clean Apache-2.0 Swift implementation of Boosteroid AndroidTV/Web QR sync, catalog, and session control.
public actor BoosteroidClient {
    public static let baseURL = URL(string: "https://cloud.boosteroid.com")!
    public static let androidTVUserAgent = "BoosteroidAndroidTVClient tv.1.2.9; Android 14; PrismPlay"
    public static let androidTVClientID = 6
    private static let keychainKey = "provider.boosteroid.tokens"

    private let urlSession: URLSession
    private let keychain: KeychainStore

    public init(
        urlSession: URLSession = .shared,
        keychain: KeychainStore = KeychainStore()
    ) {
        self.urlSession = urlSession
        self.keychain = keychain
    }

    public static func defaultHeaders(accessToken: String? = nil) -> [String: String] {
        var headers: [String: String] = [
            "User-Agent": androidTVUserAgent,
            "Device-Name": "PrismPlayDevice PrismPlay 14",
            "Device-Uniq-Id": "",
            "Accept": "application/json",
            "Content-Type": "application/json",
            "Cookie": "boosteroid_entrypoint_source=1;boosteroid_entrypoint_page=1",
            "Nonce": "0",
        ]
        if let accessToken, !accessToken.isEmpty {
            headers["Authorization"] = "Bearer \(accessToken)"
        }
        return headers
    }

    public static func buildQRValidationURL(authCode: String) -> URL {
        var comps = URLComponents(url: baseURL.appending(path: "/api/v1/auth/login/qr-code/validate"), resolvingAgainstBaseURL: false)!
        comps.queryItems = [URLQueryItem(name: "auth-code", value: authCode)]
        return comps.url ?? baseURL
    }

    public static func qrSyncPayload(authCode: String) -> [String: Any] {
        [
            "auth-code": authCode,
            "clientId": androidTVClientID,
        ]
    }

    public func loadSavedTokens() -> BoosteroidSessionTokens? {
        try? keychain.loadCodable(BoosteroidSessionTokens.self, account: Self.keychainKey)
    }

    public func saveTokens(_ tokens: BoosteroidSessionTokens) throws {
        try keychain.saveCodable(tokens, account: Self.keychainKey)
    }

    public func clearTokens() {
        try? keychain.delete(account: Self.keychainKey)
    }

    /// Generates a client-side lowercase UUID `auth-code` (per `OpenStroid` `qrLogin.ts`)
    /// so the user can approve it on `validationURL` while the client polls `/api/v1/auth/login/qr-code/sync`.
    public func syncQRCodeLogin() async throws -> DeviceCodePromptInfo {
        let authCode = UUID().uuidString.lowercased()
        let validationURL = Self.buildQRValidationURL(authCode: authCode)
        return DeviceCodePromptInfo(
            id: authCode,
            providerID: .boosteroid,
            userCode: authCode.prefix(8).uppercased() + "…",
            verificationURL: validationURL,
            verificationURLComplete: validationURL,
            expiresAt: Date().addingTimeInterval(300),
            detailText: "Scan the QR code or open the link below to approve this device in your Boosteroid account."
        )
    }

    public func pollQRCodeLogin(prompt: DeviceCodePromptInfo) async throws -> BoosteroidSessionTokens {
        let deadline = prompt.expiresAt
        let pollBody = Self.qrSyncPayload(authCode: prompt.id)
        while Date() < deadline {
            try Task.checkCancellation()
            let req = makeRequest(path: "/api/v1/auth/login/qr-code/sync", method: "POST", body: pollBody)
            if let (data, response) = try? await urlSession.data(for: req),
               let http = response as? HTTPURLResponse,
               (200 ..< 300).contains(http.statusCode),
               let parsed = Self.parseTokens(from: data)
            {
                return parsed
            }
            try await Task.sleep(for: .seconds(3.0))
        }
        throw ProviderError.sessionFailed("Boosteroid QR login expired before approval.")
    }

    public static func parseTokens(from data: Data) -> BoosteroidSessionTokens? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let container = (root["data"] as? [String: Any]) ?? root
        guard let access = (container["access_token"] as? String)
            ?? (container["accessToken"] as? String)
            ?? (container["token"] as? String),
            !access.isEmpty
        else { return nil }

        let refresh = (container["refresh_token"] as? String) ?? (container["refreshToken"] as? String)
        let user = (container["user"] as? [String: Any]) ?? (container["user_data"] as? [String: Any])
        let jwtClaims = decodeJWTClaims(access)
        let userID = (user?["id"] as? CustomStringConvertible)?.description
            ?? (jwtClaims?["sub"] as? CustomStringConvertible)?.description
            ?? (container["userId"] as? String)
            ?? "boosteroid-user"
        let accountName = (user?["email"] as? String)
            ?? (user?["username"] as? String)
            ?? (jwtClaims?["email"] as? String)
            ?? (jwtClaims?["name"] as? String)
            ?? "Boosteroid Member"
        let tier = (user?["tariff"] as? String) ?? (container["subscription"] as? String) ?? "Ultra 4K"
        let ttl = (container["expires_in"] as? TimeInterval) ?? (container["expiresIn"] as? TimeInterval) ?? 86_400
        return BoosteroidSessionTokens(
            accessToken: access,
            refreshToken: refresh,
            userID: userID,
            accountName: accountName,
            subscriptionTier: tier,
            expiresAt: Date().addingTimeInterval(ttl)
        )
    }

    private static func decodeJWTClaims(_ token: String) -> [String: Any]? {
        let parts = token.split(separator: ".")
        guard parts.count >= 2 else { return nil }
        var b64 = parts[1].replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while b64.count % 4 != 0 { b64 += "=" }
        guard let data = Data(base64Encoded: b64) else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    public func fetchGateways(accessToken: String) async throws -> [BoosteroidGateway] {
        let req = makeRequest(path: "/api/v1/streaming/gateways", method: "GET", accessToken: accessToken)
        let (data, response) = try await urlSession.data(for: req)
        try validateHTTP(response, data: data)
        return Self.parseGateways(from: data)
    }

    public static func parseGateways(from data: Data) -> [BoosteroidGateway] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
        let items = (root["data"] as? [[String: Any]]) ?? (root["gateways"] as? [[String: Any]]) ?? []
        return items.compactMap { entry in
            guard let id = entry["id"] as? Int,
                  let host = (entry["host"] as? String) ?? (entry["ip"] as? String)
            else { return nil }
            let name = (entry["name"] as? String) ?? (entry["location"] as? String) ?? host
            let ping = entry["latency"] as? Int
            return BoosteroidGateway(id: id, name: name, host: host, latencyMs: ping)
        }
    }

    public func fetchCatalog(query: String?, accessToken: String) async throws -> [CatalogItem] {
        let path: String
        if let q = query?.trimmingCharacters(in: .whitespacesAndNewlines), !q.isEmpty,
           let encoded = q.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed)
        {
            path = "/api/v1/boostore/applications/search?q=\(encoded)"
        } else {
            path = "/api/v1/boostore/applications/installed"
        }
        let req = makeRequest(path: path, method: "GET", accessToken: accessToken)
        let (data, response) = try await urlSession.data(for: req)
        try validateHTTP(response, data: data)
        return Self.parseCatalog(from: data)
    }

    public static func parseCatalog(from data: Data) -> [CatalogItem] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
        let rows = (root["data"] as? [[String: Any]]) ?? (root["applications"] as? [[String: Any]]) ?? []
        return rows.compactMap { row in
            guard let rawId = (row["id"] as? CustomStringConvertible)?.description,
                  let title = row["title"] as? String ?? row["name"] as? String
            else { return nil }
            let store = (row["store"] as? String) ?? (row["platform"] as? String) ?? "PC Library"
            let poster = (row["posterUrl"] as? String) ?? (row["image"] as? String)
            return CatalogItem(
                id: "boosteroid:\(rawId)",
                providerID: .boosteroid,
                title: title,
                subtitle: store,
                artworkURL: poster.flatMap(URL.init(string:)),
                storefront: store,
                supportsHDR: true,
                supports120Hz: true,
                metadata: ["launchId": rawId]
            )
        }
    }

    public func startStreamingSession(
        appId: String,
        quality: StreamQualityConfig,
        accessToken: String
    ) async throws -> BoosteroidSessionDetails {
        let gateways = (try? await fetchGateways(accessToken: accessToken)) ?? []
        let bestGateway = gateways.sorted { ($0.latencyMs ?? 999) < ($1.latencyMs ?? 999) }.first

        var enqueueBody: [String: Any] = [
            "applicationId": Int(appId) ?? appId,
            "resolution": quality.resolution.wireResolutionString,
            "fps": quality.frameRate.rawValue,
            "bitrate": quality.maxBitrateKbps,
            "hdr": quality.colorMode.prefersHDR,
        ]
        if let gw = bestGateway {
            enqueueBody["gatewayId"] = gw.id
        }

        let enqueueReq = makeRequest(path: "/api/v2/streaming/session/enqueue", method: "POST", accessToken: accessToken, body: enqueueBody)
        let (enqData, enqResp) = try await urlSession.data(for: enqueueReq)
        try validateHTTP(enqResp, data: enqData)
        let enqJSON = try decodeFlexibleJSON(enqData)
        let sessionId = (enqJSON["sessionId"] as? String)
            ?? ((enqJSON["data"] as? [String: Any])?["sessionId"] as? String)
            ?? ""
        guard !sessionId.isEmpty else {
            throw ProviderError.sessionFailed("Boosteroid enqueue did not return a sessionId.")
        }

        let startReq = makeRequest(
            path: "/api/v2/streaming/session/start",
            method: "POST",
            accessToken: accessToken,
            body: ["sessionId": sessionId]
        )
        let (startData, startResp) = try await urlSession.data(for: startReq)
        try validateHTTP(startResp, data: startData)

        let detailsReq = makeRequest(
            path: "/api/v1/streaming/session/details?sessionId=\(sessionId)",
            method: "GET",
            accessToken: accessToken
        )
        let (detData, detResp) = try await urlSession.data(for: detailsReq)
        try validateHTTP(detResp, data: detData)
        let detJSON = try decodeFlexibleJSON(detData)
        let container = (detJSON["data"] as? [String: Any]) ?? detJSON
        let gatewayHost = (container["gatewayHost"] as? String)
            ?? bestGateway?.host
            ?? "gw.boosteroid.com"
        let query = (container["query"] as? String) ?? "sessionId=\(sessionId)"
        let callToken = container["token"] as? String
        return BoosteroidSessionDetails(sessionId: sessionId, gatewayHost: gatewayHost, query: query, callToken: callToken)
    }

    public func dequeueSession(sessionId: String, accessToken: String) async {
        let req = makeRequest(
            path: "/api/v2/streaming/session/dequeue",
            method: "POST",
            accessToken: accessToken,
            body: ["sessionId": sessionId]
        )
        _ = try? await urlSession.data(for: req)
    }

    private func makeRequest(
        path: String,
        method: String,
        accessToken: String? = nil,
        body: [String: Any]? = nil
    ) -> URLRequest {
        let url = URL(string: Self.baseURL.absoluteString + path) ?? Self.baseURL
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 20
        for (k, v) in Self.defaultHeaders(accessToken: accessToken) {
            request.setValue(v, forHTTPHeaderField: k)
        }
        if let body {
            request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        }
        return request
    }

    private func validateHTTP(_ response: URLResponse, data: Data) throws {
        guard let http = response as? HTTPURLResponse else {
            throw ProviderError.networkError("Invalid response from Boosteroid.")
        }
        guard (200 ..< 300).contains(http.statusCode) else {
            let msg = String(data: data, encoding: .utf8) ?? "HTTP \(http.statusCode)"
            throw ProviderError.networkError("Boosteroid HTTP \(http.statusCode): \(msg)")
        }
    }

    private func decodeFlexibleJSON(_ data: Data) throws -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
    }
}
