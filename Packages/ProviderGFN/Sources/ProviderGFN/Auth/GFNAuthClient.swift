import CryptoKit
import Foundation
import PrismCore
import Security

public nonisolated enum GFNEndpoints {
    public static let authEndpoint = "https://login.nvidia.com/authorize"
    public static let tokenEndpoint = "https://login.nvidia.com/token"
    public static let deviceAuthorizeEndpoint = "https://login.nvidia.com/device/authorize"
    public static let clientTokenEndpoint = "https://login.nvidia.com/client_token"
    public static let userinfoEndpoint = "https://login.nvidia.com/userinfo"
    public static let serviceUrlsEndpoint = "https://pcs.geforcenow.com/v1/serviceUrls"
    public static let graphqlEndpoint = "https://games.geforce.com/graphql"
    public static let publicCatalogEndpoint = "https://static.nvidiagrid.net/supported-public-game-list/locales/gfnpc-en-US.json"
    public static let mesSubscriptionsEndpoint = "https://mes.geforcenow.com/v4/subscriptions"
    public static let defaultStreamingURL = "https://prod.cloudmatchbeta.nvidiagrid.net/"

    public static let clientID = "ZU7sPN-miLujMD95LfOQ453IB0AtjM8sMyvgJ9wCXEQ"
    public static let deviceFlowClientID = "zp4TWyCwtbLiUfcG0_ecveyZEK1OlNiee-8qthakGn8"
    public static let steamDeckClientID = "q61ddeJrVt7O90Nl-P-N7I36yctih4Ml6FyXLrb6j-U"
    public static let scopes = "openid consent email tk_client age"
    public static let defaultIdpID = "PDiAhv2kJTFeQ7WOPqiQ2tRZ7lGhR2X11dXvM4TZSxg"
    public static let gfnClientID = "ec7e38d4-03af-4b58-b131-cfb0495903ab"
    public static let gfnClientVersion = "2.0.87.131"
    public static let webOrigin = "https://play.geforcenow.com"
    public static let webReferer = "https://play.geforcenow.com/"
    public static let nvFileOrigin = "https://nvfile"
    public static let nvFileReferer = "https://nvfile/"
    public static let loopbackPorts: [Int] = [2259, 6460, 7119, 8870, 9096]
    public static let userAgent = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/128.0.0.0 Safari/537.36 NVIDIACEFClient/HEAD/debb5919f6 GFN-PC/\(gfnClientVersion)"
    public static let steamDeckUserAgent = "Mozilla/5.0 (X11; Linux x86_64; Steam Deck) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/128.0.0.0 Safari/537.36"
}

public nonisolated struct GFNLoginProvider: Identifiable, Hashable, Codable, Equatable, Sendable {
    public let idpId: String
    public let code: String
    public let displayName: String
    public let streamingServiceUrl: String
    public let priority: Int

    public var id: String { idpId }

    public init(
        idpId: String,
        code: String,
        displayName: String,
        streamingServiceUrl: String,
        priority: Int = 0
    ) {
        self.idpId = idpId
        self.code = code
        self.displayName = displayName
        self.streamingServiceUrl = streamingServiceUrl.hasSuffix("/") ? streamingServiceUrl : "\(streamingServiceUrl)/"
        self.priority = priority
    }

    public static let nvidiaDirect = GFNLoginProvider(
        idpId: GFNEndpoints.defaultIdpID,
        code: "NVIDIA",
        displayName: "NVIDIA",
        streamingServiceUrl: GFNEndpoints.defaultStreamingURL,
        priority: 1
    )
}

public nonisolated struct GFNSessionTokens: Codable, Sendable {
    public var accessToken: String
    public var refreshToken: String?
    public var idToken: String?
    public var expiresAt: Date
    public var idTokenExpiresAt: Date?
    public var clientToken: String?
    public var streamingBaseURL: String
    public var displayName: String
    public var membershipTier: String
    public var userId: String
    public var authClientID: String?
    public var idpID: String?

    public init(
        accessToken: String,
        refreshToken: String?,
        idToken: String?,
        expiresAt: Date,
        idTokenExpiresAt: Date? = nil,
        clientToken: String?,
        streamingBaseURL: String,
        displayName: String,
        membershipTier: String,
        userId: String,
        authClientID: String? = nil,
        idpID: String? = nil
    ) {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.idToken = idToken
        self.expiresAt = expiresAt
        self.idTokenExpiresAt = idTokenExpiresAt ?? idToken.flatMap(Self.parseJWTExpiry)
        self.clientToken = clientToken
        self.streamingBaseURL = streamingBaseURL
        self.displayName = displayName
        self.membershipTier = membershipTier
        self.userId = userId
        self.authClientID = authClientID
        self.idpID = idpID
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        accessToken = try c.decode(String.self, forKey: .accessToken)
        refreshToken = try c.decodeIfPresent(String.self, forKey: .refreshToken)
        idToken = try c.decodeIfPresent(String.self, forKey: .idToken)
        expiresAt = try c.decode(Date.self, forKey: .expiresAt)
        idTokenExpiresAt = try c.decodeIfPresent(Date.self, forKey: .idTokenExpiresAt)
        clientToken = try c.decodeIfPresent(String.self, forKey: .clientToken)
        streamingBaseURL = try c.decode(String.self, forKey: .streamingBaseURL)
        displayName = try c.decode(String.self, forKey: .displayName)
        membershipTier = try c.decode(String.self, forKey: .membershipTier)
        userId = try c.decode(String.self, forKey: .userId)
        authClientID = try c.decodeIfPresent(String.self, forKey: .authClientID)
        idpID = try c.decodeIfPresent(String.self, forKey: .idpID)
    }

    /// GFN GraphQL, CloudMatch, and MES APIs authenticate with `GFNJWT <id_token>`.
    public var serviceToken: String {
        if let idToken, !idToken.isEmpty {
            return idToken
        }
        return accessToken
    }

    public var isNearExpiry: Bool {
        isServiceTokenNearExpiry
    }

    public var isServiceTokenNearExpiry: Bool {
        if expiresAt.timeIntervalSinceNow < 600 {
            return true
        }
        if let idToken, !idToken.isEmpty,
           let idExpiry = idTokenExpiresAt ?? Self.parseJWTExpiry(idToken),
           idExpiry.timeIntervalSinceNow < 300
        {
            return true
        }
        return false
    }

    public static func parseJWTClaims(_ jwt: String) -> [String: Any]? {
        let parts = jwt.split(separator: ".")
        guard parts.count >= 2 else { return nil }
        var b64 = parts[1].replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while b64.count % 4 != 0 { b64 += "=" }
        guard let data = Data(base64Encoded: b64) else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    public static func parseJWTExpiry(_ jwt: String) -> Date? {
        guard let json = parseJWTClaims(jwt) else { return nil }
        if let exp = json["exp"] as? TimeInterval {
            return Date(timeIntervalSince1970: exp)
        }
        if let expNum = json["exp"] as? NSNumber {
            return Date(timeIntervalSince1970: expNum.doubleValue)
        }
        return nil
    }
}

public nonisolated struct GFNPKCEChallenge: Sendable {
    public let verifier: String
    public let challenge: String
    public let state: String
    public let nonce: String

    public static func generate() -> GFNPKCEChallenge {
        var bytes = [UInt8](repeating: 0, count: 64)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        let verifier = String(
            Data(bytes).base64EncodedString()
                .replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_")
                .replacingOccurrences(of: "=", with: "")
                .prefix(86)
        )
        let hash = SHA256.hash(data: Data(verifier.utf8))
        let challenge = Data(hash).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        return GFNPKCEChallenge(
            verifier: verifier,
            challenge: challenge,
            state: UUID().uuidString,
            nonce: UUID().uuidString
        )
    }
}

public actor GFNAuthClient {
    private let session: URLSession
    private let keychain: KeychainStore
    private let keychainAccount = "gfn.session.v1"
    private var pendingDeviceCodes: [String: (deviceCode: String, clientID: String, idpID: String, interval: Int, expiresAt: Date)] = [:]

    public init(session: URLSession = .shared, keychain: KeychainStore = KeychainStore()) {
        self.session = session
        self.keychain = keychain
    }

    public static func stableDeviceId() -> String {
        let key = "prismplay.gfn.deviceId"
        if let existing = UserDefaults.standard.string(forKey: key), !existing.isEmpty {
            return existing
        }
        let created = UUID().uuidString
        UserDefaults.standard.set(created, forKey: key)
        return created
    }

    public func loadSavedSession() -> GFNSessionTokens? {
        try? keychain.loadCodable(GFNSessionTokens.self, account: keychainAccount)
    }

    public func saveSession(_ tokens: GFNSessionTokens) throws {
        try keychain.saveCodable(tokens, account: keychainAccount)
    }

    public func clearSession() {
        try? keychain.delete(account: keychainAccount)
    }

    /// Adopts a valid `GFNJWT` bearer captured from the signed-in GeForce NOW web portal so users
    /// don't have to sign in separately for native 120Hz/HDR streaming. Never downgrades an active
    /// refreshable native OAuth session unless the portal token is newer or native is absent/expiring.
    public func adoptPortalToken(_ rawToken: String) async throws -> GFNSessionTokens {
        var jwt = rawToken.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["GFNJWT ", "Bearer "] {
            if jwt.lowercased().hasPrefix(prefix.lowercased()) {
                jwt = String(jwt.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        let claims = parseJWTClaims(jwt)
        guard jwt.split(separator: ".").count >= 2,
              GFNSessionTokens.parseJWTClaims(jwt) != nil
        else {
            throw ProviderError.sessionFailed("Invalid GeForce NOW portal token.")
        }

        let tokenExpiry = GFNSessionTokens.parseJWTExpiry(jwt) ?? Date().addingTimeInterval(3600)
        guard tokenExpiry > Date().addingTimeInterval(30) else {
            throw ProviderError.sessionFailed("GeForce NOW portal token is already expired.")
        }

        let existing = loadSavedSession()
        if let existing,
           let refresh = existing.refreshToken,
           !refresh.isEmpty,
           !existing.isServiceTokenNearExpiry,
           (existing.idTokenExpiresAt ?? existing.expiresAt) >= tokenExpiry
        {
            return existing
        }

        let sameAccount = (existing != nil) && (
            claims.sub == nil ||
            existing?.userId.isEmpty != false ||
            existing?.userId == claims.sub
        )
        let resolvedUserId = claims.sub ?? (sameAccount ? existing?.userId : nil) ?? ""
        let resolvedName = claims.name ?? (sameAccount ? existing?.displayName : nil) ?? "NVIDIA Player"
        let resolvedBase = (sameAccount ? existing?.streamingBaseURL : nil) ?? GFNEndpoints.defaultStreamingURL
        var resolvedTier = claims.tier ?? (sameAccount ? existing?.membershipTier : nil) ?? ""
        if resolvedTier.isEmpty || resolvedTier == "GeForce NOW", !resolvedUserId.isEmpty {
            resolvedTier = await fetchMESTier(serviceToken: jwt, userId: resolvedUserId) ?? (resolvedTier.isEmpty ? "GeForce NOW" : resolvedTier)
        }
        if resolvedTier.isEmpty { resolvedTier = "GeForce NOW" }

        let updated = GFNSessionTokens(
            accessToken: (sameAccount ? existing?.accessToken : nil) ?? jwt,
            refreshToken: sameAccount ? existing?.refreshToken : nil,
            idToken: jwt,
            expiresAt: tokenExpiry,
            idTokenExpiresAt: tokenExpiry,
            clientToken: sameAccount ? existing?.clientToken : nil,
            streamingBaseURL: resolvedBase,
            displayName: resolvedName,
            membershipTier: resolvedTier,
            userId: resolvedUserId,
            authClientID: sameAccount ? existing?.authClientID : nil,
            idpID: claims.idpId ?? (sameAccount ? existing?.idpID : nil)
        )
        try saveSession(updated)
        return updated
    }

    public func fetchLoginProviders() async throws -> [GFNLoginProvider] {
        var req = URLRequest(url: URL(string: GFNEndpoints.serviceUrlsEndpoint)!)
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue(GFNEndpoints.userAgent, forHTTPHeaderField: "User-Agent")
        let (data, resp) = try await session.data(for: req)
        guard (resp as? HTTPURLResponse)?.statusCode == 200 else {
            return [.nvidiaDirect]
        }
        let parsed = Self.parseLoginProviders(from: data)
        return parsed.isEmpty ? [.nvidiaDirect] : parsed
    }

    public static func parseLoginProviders(from data: Data) -> [GFNLoginProvider] {
        struct ServiceResp: Decodable {
            struct Info: Decodable {
                struct Endpoint: Decodable {
                    let idpId: String
                    let loginProviderCode: String?
                    let loginProviderDisplayName: String?
                    let streamingServiceUrl: String
                    let loginProviderPriority: Int?
                }
                let defaultProvider: String?
                let loginPreferredProviders: [String]?
                let gfnServiceEndpoints: [Endpoint]?
            }
            let gfnServiceInfo: Info?
            let defaultProvider: String?
            let loginPreferredProviders: [String]?
        }
        guard let decoded = try? JSONDecoder().decode(ServiceResp.self, from: data),
              let endpoints = decoded.gfnServiceInfo?.gfnServiceEndpoints
        else { return [] }

        let rawDefault = decoded.gfnServiceInfo?.defaultProvider ?? decoded.defaultProvider ?? ""
        let defaultCode = rawDefault.isEmpty ? "NVIDIA" : rawDefault
        let preferred = Set(decoded.gfnServiceInfo?.loginPreferredProviders ?? decoded.loginPreferredProviders ?? [])

        return endpoints.map { entry in
            let code = entry.loginProviderCode ?? "NVIDIA"
            let rawName = entry.loginProviderDisplayName ?? code
            let display = (code == "BPC") ? "bro.game" : rawName
            return GFNLoginProvider(
                idpId: entry.idpId,
                code: code,
                displayName: display,
                streamingServiceUrl: entry.streamingServiceUrl,
                priority: entry.loginProviderPriority ?? 0
            )
        }.sorted { lhs, rhs in
            let lRank = (lhs.code == defaultCode) ? 0 : (preferred.contains(lhs.code) ? 1 : 2)
            let rRank = (rhs.code == defaultCode) ? 0 : (preferred.contains(rhs.code) ? 1 : 2)
            return lRank == rRank ? lhs.priority < rhs.priority : lRank < rRank
        }
    }

    public func buildAuthorizeURL(
        redirectURI: String,
        pkce: GFNPKCEChallenge,
        idpID: String = GFNEndpoints.defaultIdpID,
        locale: String = "en_US"
    ) -> URL? {
        var comps = URLComponents(string: GFNEndpoints.authEndpoint)
        comps?.queryItems = [
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "device_id", value: Self.stableDeviceId()),
            URLQueryItem(name: "scope", value: GFNEndpoints.scopes),
            URLQueryItem(name: "client_id", value: GFNEndpoints.clientID),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "ui_locales", value: locale),
            URLQueryItem(name: "nonce", value: pkce.nonce),
            URLQueryItem(name: "prompt", value: "select_account"),
            URLQueryItem(name: "code_challenge", value: pkce.challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "idp_id", value: idpID.isEmpty ? GFNEndpoints.defaultIdpID : idpID),
            URLQueryItem(name: "state", value: pkce.state),
        ]
        return comps?.url
    }

    public func exchangeCode(
        _ code: String,
        verifier: String,
        redirectURI: String,
        idpID: String = GFNEndpoints.defaultIdpID
    ) async throws -> GFNSessionTokens {
        var req = URLRequest(url: URL(string: GFNEndpoints.tokenEndpoint)!)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")
        req.setValue(GFNEndpoints.nvFileOrigin, forHTTPHeaderField: "Origin")
        req.setValue(GFNEndpoints.nvFileReferer, forHTTPHeaderField: "Referer")
        req.setValue(GFNEndpoints.userAgent, forHTTPHeaderField: "User-Agent")
        req.httpBody = formBody([
            ("grant_type", "authorization_code"),
            ("code", code),
            ("redirect_uri", redirectURI),
            ("code_verifier", verifier),
        ])
        let (data, resp) = try await session.data(for: req)
        guard (resp as? HTTPURLResponse)?.statusCode == 200 else {
            let bodyMsg = String(data: data, encoding: .utf8) ?? ""
            throw ProviderError.sessionFailed("Token exchange HTTP \((resp as? HTTPURLResponse)?.statusCode ?? -1): \(bodyMsg)")
        }
        return try await buildSessionTokens(
            fromTokenData: data,
            authClientID: GFNEndpoints.clientID,
            idpID: idpID
        )
    }

    public func startDeviceAuthorization(idpID: String = GFNEndpoints.defaultIdpID) async throws -> DeviceCodePromptInfo {
        let deviceId = Self.stableDeviceId()
        let effectiveIdp = idpID.isEmpty ? GFNEndpoints.defaultIdpID : idpID
        let candidates: [(clientID: String, steamDeckHeaders: Bool)] = [
            (GFNEndpoints.steamDeckClientID, true),
            (GFNEndpoints.deviceFlowClientID, false),
        ]

        var lastError: Error = ProviderError.networkError("Device code request failed.")
        for candidate in candidates {
            var req = URLRequest(url: URL(string: GFNEndpoints.deviceAuthorizeEndpoint)!)
            req.httpMethod = "POST"
            req.setValue("application/x-www-form-urlencoded; charset=UTF-8", forHTTPHeaderField: "Content-Type")
            req.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")
            if candidate.steamDeckHeaders {
                req.setValue(GFNEndpoints.webOrigin, forHTTPHeaderField: "Origin")
                req.setValue(GFNEndpoints.webReferer, forHTTPHeaderField: "Referer")
                req.setValue(GFNEndpoints.steamDeckUserAgent, forHTTPHeaderField: "User-Agent")
                req.setValue(deviceId, forHTTPHeaderField: "x-device-id")
                req.setValue(candidate.clientID, forHTTPHeaderField: "nv-client-id")
                req.setValue("WEBRTC", forHTTPHeaderField: "nv-client-streamer")
                req.setValue("BROWSER", forHTTPHeaderField: "nv-client-type")
                req.setValue("browser", forHTTPHeaderField: "nv-client-platform-name")
                req.setValue("CHROME", forHTTPHeaderField: "nv-browser-type")
                req.setValue("STEAMOS", forHTTPHeaderField: "nv-device-os")
                req.setValue("CONSOLE", forHTTPHeaderField: "nv-device-type")
                req.setValue("STEAMDECK", forHTTPHeaderField: "nv-device-model")
                req.setValue("VALVE", forHTTPHeaderField: "nv-device-make")
            } else {
                req.setValue(GFNEndpoints.userAgent, forHTTPHeaderField: "User-Agent")
            }
            req.httpBody = formBody([
                ("client_id", candidate.clientID),
                ("scope", GFNEndpoints.scopes),
                ("device_id", deviceId),
                ("display_name", "PrismPlay"),
                ("idp_id", effectiveIdp),
            ])

            let (data, resp) = try await session.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? -1
            guard code == 200 else {
                let errText = String(data: data, encoding: .utf8) ?? ""
                lastError = ProviderError.networkError("Device code request failed (HTTP \(code)): \(errText)")
                continue
            }
            struct Response: Decodable {
                let user_code: String
                let device_code: String
                let verification_uri: String
                let verification_uri_complete: String?
                let expires_in: Int
                let interval: Int?
            }
            let decoded = try JSONDecoder().decode(Response.self, from: data)
            guard let url = URL(string: decoded.verification_uri) else {
                throw ProviderError.networkError("Invalid verification URI.")
            }
            let expiresAt = Date().addingTimeInterval(TimeInterval(decoded.expires_in))
            let promptID = UUID().uuidString
            pendingDeviceCodes[promptID] = (decoded.device_code, candidate.clientID, effectiveIdp, decoded.interval ?? 5, expiresAt)
            return DeviceCodePromptInfo(
                id: promptID,
                providerID: .geforceNow,
                userCode: decoded.user_code,
                verificationURL: url,
                verificationURLComplete: decoded.verification_uri_complete.flatMap(URL.init(string:)),
                expiresAt: expiresAt,
                detailText: "Scan the QR code or open the link in Safari/browser and confirm the PIN with your NVIDIA account."
            )
        }
        throw lastError
    }

    public func pollDeviceAuthorization(promptID: String) async throws -> GFNSessionTokens {
        guard let state = pendingDeviceCodes[promptID] else {
            throw ProviderError.sessionFailed("Device authorization state missing.")
        }
        var interval = TimeInterval(max(state.interval, 2))
        while Date() < state.expiresAt {
            try Task.checkCancellation()
            try await Task.sleep(for: .seconds(interval))
            var req = URLRequest(url: URL(string: GFNEndpoints.tokenEndpoint)!)
            req.httpMethod = "POST"
            req.setValue("application/x-www-form-urlencoded; charset=UTF-8", forHTTPHeaderField: "Content-Type")
            req.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")
            req.setValue(
                state.clientID == GFNEndpoints.steamDeckClientID ? GFNEndpoints.steamDeckUserAgent : GFNEndpoints.userAgent,
                forHTTPHeaderField: "User-Agent"
            )
            req.httpBody = formBody([
                ("grant_type", "urn:ietf:params:oauth:grant-type:device_code"),
                ("device_code", state.deviceCode),
                ("client_id", state.clientID),
            ])
            let (data, resp) = try await session.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            if code == 200 {
                pendingDeviceCodes.removeValue(forKey: promptID)
                let tokens = try await buildSessionTokens(
                    fromTokenData: data,
                    authClientID: state.clientID,
                    idpID: state.idpID
                )
                try saveSession(tokens)
                return tokens
            }
            struct Err: Decodable { let error: String; let error_description: String? }
            if let err = try? JSONDecoder().decode(Err.self, from: data) {
                if err.error == "authorization_pending" { continue }
                if err.error == "slow_down" { interval += 5; continue }
                throw ProviderError.sessionFailed(err.error_description ?? err.error)
            }
        }
        pendingDeviceCodes.removeValue(forKey: promptID)
        throw ProviderError.sessionFailed("Login code expired.")
    }

    private static func orderedUniqueClientIDs(preferred: String?) -> [String] {
        var result: [String] = []
        for candidate in [preferred, GFNEndpoints.clientID, GFNEndpoints.deviceFlowClientID, GFNEndpoints.steamDeckClientID] {
            guard let cid = candidate, !cid.isEmpty, !result.contains(cid) else { continue }
            result.append(cid)
        }
        return result
    }

    private func finalizedRefreshedSession(
        _ refreshed: GFNSessionTokens,
        rejecting rejectedToken: String?
    ) -> GFNSessionTokens {
        var updated = refreshed
        if let rejectedToken, updated.idToken == rejectedToken {
            updated.idToken = nil
            updated.idTokenExpiresAt = nil
        }
        try? saveSession(updated)
        return updated
    }

    public func ensureValidSession(
        forceRefresh: Bool = false,
        rejecting rejectedToken: String? = nil
    ) async throws -> GFNSessionTokens {
        guard let current = loadSavedSession() else {
            throw ProviderError.notSignedIn("PC Cloud Stream")
        }
        let matchesRejected = rejectedToken != nil && current.serviceToken == rejectedToken
        if !forceRefresh && !current.isServiceTokenNearExpiry && !matchesRejected {
            return current
        }

        // 1. client_token exchange
        if let clientToken = current.clientToken, !clientToken.isEmpty, !current.userId.isEmpty,
           let refreshed = try? await refreshWithClientToken(clientToken, userId: current.userId, existing: current)
        {
            return finalizedRefreshedSession(refreshed, rejecting: rejectedToken)
        }

        // 2. OAuth refresh_token grant in deterministic clientID order
        if let refreshToken = current.refreshToken, !refreshToken.isEmpty {
            for clientID in Self.orderedUniqueClientIDs(preferred: current.authClientID) {
                var req = URLRequest(url: URL(string: GFNEndpoints.tokenEndpoint)!)
                req.httpMethod = "POST"
                req.setValue("application/x-www-form-urlencoded; charset=UTF-8", forHTTPHeaderField: "Content-Type")
                req.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")
                req.setValue(GFNEndpoints.nvFileOrigin, forHTTPHeaderField: "Origin")
                req.setValue(GFNEndpoints.userAgent, forHTTPHeaderField: "User-Agent")
                req.httpBody = formBody([
                    ("grant_type", "refresh_token"),
                    ("refresh_token", refreshToken),
                    ("client_id", clientID),
                ])
                if let (data, resp) = try? await session.data(for: req),
                   (resp as? HTTPURLResponse)?.statusCode == 200,
                   let refreshed = try? await buildSessionTokens(fromTokenData: data, existing: current, authClientID: clientID)
                {
                    return finalizedRefreshedSession(refreshed, rejecting: rejectedToken)
                }
            }
        }

        // 3. Fallback bootstrap via idToken -> /client_token
        if let idToken = current.idToken, !idToken.isEmpty, !current.userId.isEmpty,
           let bootstrappedClientToken = await fetchClientToken(accessToken: idToken),
           let refreshed = try? await refreshWithClientToken(bootstrappedClientToken, userId: current.userId, existing: current)
        {
            return finalizedRefreshedSession(refreshed, rejecting: rejectedToken)
        }

        // 4. If the server explicitly rejected idToken and refresh could not mint a new one,
        // fall back to accessToken when it differs from the rejected token.
        if let rejectedToken, current.idToken == rejectedToken, current.accessToken != rejectedToken {
            var fallback = current
            fallback.idToken = nil
            fallback.idTokenExpiresAt = nil
            try? saveSession(fallback)
            return fallback
        }

        return current
    }

    public func fetchClientToken(accessToken: String) async -> String? {
        var req = URLRequest(url: URL(string: GFNEndpoints.clientTokenEndpoint)!)
        req.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        req.setValue(GFNEndpoints.nvFileOrigin, forHTTPHeaderField: "Origin")
        req.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")
        req.setValue(GFNEndpoints.userAgent, forHTTPHeaderField: "User-Agent")
        guard let (data, resp) = try? await session.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        return json["client_token"] as? String
    }

    public func refreshWithClientToken(
        _ clientToken: String,
        userId: String,
        existing: GFNSessionTokens? = nil
    ) async throws -> GFNSessionTokens {
        let clientIDs = Self.orderedUniqueClientIDs(preferred: existing?.authClientID)
        var lastError: Error = ProviderError.sessionFailed("client_token refresh failed.")
        for cid in clientIDs {
            var req = URLRequest(url: URL(string: GFNEndpoints.tokenEndpoint)!)
            req.httpMethod = "POST"
            req.setValue("application/x-www-form-urlencoded; charset=UTF-8", forHTTPHeaderField: "Content-Type")
            req.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")
            req.setValue(GFNEndpoints.nvFileOrigin, forHTTPHeaderField: "Origin")
            req.setValue(GFNEndpoints.userAgent, forHTTPHeaderField: "User-Agent")
            req.httpBody = formBody([
                ("grant_type", "urn:ietf:params:oauth:grant-type:client_token"),
                ("client_token", clientToken),
                ("client_id", cid),
                ("sub", userId),
            ])
            let (data, resp) = try await session.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            if code == 200 {
                return try await buildSessionTokens(fromTokenData: data, existing: existing, authClientID: cid)
            }
            lastError = ProviderError.sessionFailed("client_token refresh HTTP \(code)")
        }
        throw lastError
    }

    private func buildSessionTokens(
        fromTokenData data: Data,
        existing: GFNSessionTokens? = nil,
        authClientID: String? = nil,
        idpID: String? = nil
    ) async throws -> GFNSessionTokens {
        struct TokenResponse: Decodable {
            let access_token: String
            let refresh_token: String?
            let id_token: String?
            let expires_in: Int?
            let client_token: String?
        }
        let decoded = try JSONDecoder().decode(TokenResponse.self, from: data)
        let resolvedIdToken = decoded.id_token ?? existing?.idToken
        let resolvedIdTokenExpiry = resolvedIdToken.flatMap(GFNSessionTokens.parseJWTExpiry) ?? existing?.idTokenExpiresAt
        let resolvedServiceToken = (resolvedIdToken?.isEmpty == false) ? resolvedIdToken! : decoded.access_token
        let jwt = resolvedServiceToken
        let claims = parseJWTClaims(jwt)
        let targetIdp = idpID ?? claims.idpId ?? existing?.idpID ?? GFNEndpoints.defaultIdpID

        async let providersTask = try? fetchLoginProviders()
        async let clientTokenTask = decoded.client_token == nil ? fetchClientToken(accessToken: decoded.access_token) : nil
        async let userInfoTask = fetchUserInfo(accessToken: decoded.access_token)

        let providers = await providersTask ?? []
        let resolvedBase = providers.first(where: { $0.idpId == targetIdp })?.streamingServiceUrl
            ?? providers.first?.streamingServiceUrl
            ?? existing?.streamingBaseURL
            ?? GFNEndpoints.defaultStreamingURL
        let awaitedClientToken = await clientTokenTask
        let resolvedClientToken = decoded.client_token ?? awaitedClientToken ?? existing?.clientToken
        let userInfo = await userInfoTask
        let userId = userInfo.sub ?? claims.sub ?? existing?.userId ?? ""
        let mesTier = await fetchMESTier(serviceToken: resolvedServiceToken, userId: userId)

        return GFNSessionTokens(
            accessToken: decoded.access_token,
            refreshToken: decoded.refresh_token ?? existing?.refreshToken,
            idToken: resolvedIdToken,
            expiresAt: Date().addingTimeInterval(TimeInterval(decoded.expires_in ?? 86400)),
            idTokenExpiresAt: resolvedIdTokenExpiry,
            clientToken: resolvedClientToken,
            streamingBaseURL: resolvedBase,
            displayName: userInfo.name ?? claims.name ?? existing?.displayName ?? "Cloud User",
            membershipTier: mesTier ?? claims.tier ?? existing?.membershipTier ?? "MEMBER",
            userId: userId,
            authClientID: authClientID ?? existing?.authClientID,
            idpID: targetIdp
        )
    }

    private func fetchUserInfo(accessToken: String) async -> (sub: String?, name: String?) {
        var req = URLRequest(url: URL(string: GFNEndpoints.userinfoEndpoint)!)
        req.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue(GFNEndpoints.userAgent, forHTTPHeaderField: "User-Agent")
        guard let (data, resp) = try? await session.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return (nil, nil) }
        let sub = json["sub"] as? String
        let name = (json["preferred_username"] as? String)
            ?? (json["name"] as? String)
            ?? (json["email"] as? String)?.components(separatedBy: "@").first
        return (sub, name)
    }

    private func fetchMESTier(serviceToken: String, userId: String) async -> String? {
        guard !userId.isEmpty,
              var comps = URLComponents(string: GFNEndpoints.mesSubscriptionsEndpoint)
        else { return nil }
        comps.queryItems = [URLQueryItem(name: "userId", value: userId)]
        guard let url = comps.url else { return nil }
        var req = URLRequest(url: url)
        req.setValue("GFNJWT \(serviceToken)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue(GFNEndpoints.gfnClientID, forHTTPHeaderField: "nv-client-id")
        req.setValue("NATIVE", forHTTPHeaderField: "nv-client-type")
        req.setValue(GFNEndpoints.gfnClientVersion, forHTTPHeaderField: "nv-client-version")
        req.setValue("NVIDIA-CLASSIC", forHTTPHeaderField: "nv-client-streamer")
        req.setValue("WINDOWS", forHTTPHeaderField: "nv-device-os")
        req.setValue("DESKTOP", forHTTPHeaderField: "nv-device-type")
        req.setValue(GFNEndpoints.userAgent, forHTTPHeaderField: "User-Agent")
        guard let (data, resp) = try? await session.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        if let tier = json["membershipTier"] as? String, !tier.isEmpty { return tier }
        if let list = json["subscriptions"] as? [[String: Any]],
           let first = list.first,
           let tier = (first["membershipTier"] as? String) ?? (first["planName"] as? String)
        {
            return tier
        }
        return nil
    }

    private func parseJWTClaims(_ jwt: String) -> (sub: String?, name: String?, tier: String?, idpId: String?) {
        let parts = jwt.split(separator: ".")
        guard parts.count >= 2 else { return (nil, nil, nil, nil) }
        var b64 = parts[1].replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while b64.count % 4 != 0 { b64 += "=" }
        guard let data = Data(base64Encoded: b64) else { return (nil, nil, nil, nil) }
        struct Claims: Decodable {
            let sub: String?
            let preferred_username: String?
            let name: String?
            let email: String?
            let gfn_tier: String?
            let membership_tier: String?
            let idp_id: String?
        }
        let c = try? JSONDecoder().decode(Claims.self, from: data)
        let name = c?.preferred_username ?? c?.name ?? c?.email?.components(separatedBy: "@").first
        return (c?.sub, name, c?.membership_tier ?? c?.gfn_tier, c?.idp_id)
    }

    private func formBody(_ items: [(String, String)]) -> Data {
        let encoded = items.map { k, v in
            "\(formComponent(k))=\(formComponent(v))"
        }.joined(separator: "&")
        return Data(encoded.utf8)
    }

    private func formComponent(_ value: String) -> String {
        var out = ""
        for b in value.utf8 {
            switch b {
            case 48 ... 57, 65 ... 90, 97 ... 122, 45, 46, 95, 126:
                out.unicodeScalars.append(UnicodeScalar(b))
            case 32:
                out.append("+")
            default:
                out.append(String(format: "%%%02X", b))
            }
        }
        return out
    }
}
