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
    public static let defaultStreamingURL = "https://prod.cloudmatchbeta.nvidiagrid.net/"

    public static let clientID = "ZU7sPN-miLujMD95LfOQ453IB0AtjM8sMyvgJ9wCXEQ"
    public static let deviceFlowClientID = "zp4TWyCwtbLiUfcG0_ecveyZEK1OlNiee-8qthakGn8"
    public static let scopes = "openid consent email tk_client age"
    public static let defaultIdpID = "PDiAhv2kJTFeQ7WOPqiQ2tRZ7lGhR2X11dXvM4TZSxg"
    public static let gfnClientID = "ec7e38d4-03af-4b58-b131-cfb0495903ab"
    public static let gfnClientVersion = "2.0.86.124"
    public static let webOrigin = "https://play.geforcenow.com"
    public static let webReferer = "https://play.geforcenow.com/"
    public static let nvFileOrigin = "https://nvfile"
    public static let userAgent = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/128.0.0.0 Safari/537.36 NVIDIACEFClient/HEAD/debb5919f6 GFN-PC/\(gfnClientVersion)"
}

public nonisolated struct GFNSessionTokens: Codable, Sendable {
    public var accessToken: String
    public var refreshToken: String?
    public var idToken: String?
    public var expiresAt: Date
    public var clientToken: String?
    public var streamingBaseURL: String
    public var displayName: String
    public var membershipTier: String
    public var userId: String

    public var isNearExpiry: Bool {
        expiresAt.timeIntervalSinceNow < 600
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
    private var pendingDeviceCodes: [String: (deviceCode: String, interval: Int, expiresAt: Date)] = [:]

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

    public func buildAuthorizeURL(redirectURI: String, pkce: GFNPKCEChallenge) -> URL? {
        var comps = URLComponents(string: GFNEndpoints.authEndpoint)
        comps?.queryItems = [
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "client_id", value: GFNEndpoints.clientID),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "scope", value: GFNEndpoints.scopes),
            URLQueryItem(name: "code_challenge", value: pkce.challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "state", value: pkce.state),
            URLQueryItem(name: "nonce", value: pkce.nonce),
            URLQueryItem(name: "idp_id", value: GFNEndpoints.defaultIdpID),
            URLQueryItem(name: "device_id", value: Self.stableDeviceId()),
        ]
        return comps?.url
    }

    public func exchangeCode(_ code: String, verifier: String, redirectURI: String) async throws -> GFNSessionTokens {
        var req = URLRequest(url: URL(string: GFNEndpoints.tokenEndpoint)!)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        req.setValue(GFNEndpoints.nvFileOrigin, forHTTPHeaderField: "Origin")
        req.setValue(GFNEndpoints.userAgent, forHTTPHeaderField: "User-Agent")
        req.httpBody = formBody([
            ("grant_type", "authorization_code"),
            ("code", code),
            ("redirect_uri", redirectURI),
            ("code_verifier", verifier),
        ])
        let (data, resp) = try await session.data(for: req)
        guard (resp as? HTTPURLResponse)?.statusCode == 200 else {
            throw ProviderError.sessionFailed("Token exchange HTTP \((resp as? HTTPURLResponse)?.statusCode ?? -1)")
        }
        return try await buildSessionTokens(fromTokenData: data)
    }

    public func startDeviceAuthorization() async throws -> DeviceCodePromptInfo {
        var req = URLRequest(url: URL(string: GFNEndpoints.deviceAuthorizeEndpoint)!)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue(GFNEndpoints.userAgent, forHTTPHeaderField: "User-Agent")
        req.httpBody = formBody([
            ("client_id", GFNEndpoints.deviceFlowClientID),
            ("scope", GFNEndpoints.scopes),
            ("device_id", Self.stableDeviceId()),
            ("display_name", "PrismPlay"),
            ("idp_id", GFNEndpoints.defaultIdpID),
        ])
        let (data, resp) = try await session.data(for: req)
        guard (resp as? HTTPURLResponse)?.statusCode == 200 else {
            throw ProviderError.networkError("Device code request failed (HTTP \((resp as? HTTPURLResponse)?.statusCode ?? -1)).")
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
        pendingDeviceCodes[promptID] = (decoded.device_code, decoded.interval ?? 5, expiresAt)
        return DeviceCodePromptInfo(
            id: promptID,
            providerID: .geforceNow,
            userCode: decoded.user_code,
            verificationURL: url,
            verificationURLComplete: decoded.verification_uri_complete.flatMap(URL.init(string:)),
            expiresAt: expiresAt,
            detailText: "Sign in to your PC Cloud Stream account in any browser and confirm the code."
        )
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
            req.setValue("application/json", forHTTPHeaderField: "Accept")
            req.setValue(GFNEndpoints.userAgent, forHTTPHeaderField: "User-Agent")
            req.httpBody = formBody([
                ("grant_type", "urn:ietf:params:oauth:grant-type:device_code"),
                ("device_code", state.deviceCode),
                ("client_id", GFNEndpoints.deviceFlowClientID),
            ])
            let (data, resp) = try await session.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            if code == 200 {
                pendingDeviceCodes.removeValue(forKey: promptID)
                let tokens = try await buildSessionTokens(fromTokenData: data)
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

    public func ensureValidSession() async throws -> GFNSessionTokens {
        guard let current = loadSavedSession() else {
            throw ProviderError.notSignedIn("PC Cloud Stream")
        }
        if !current.isNearExpiry {
            return current
        }
        guard let refreshToken = current.refreshToken else {
            return current
        }
        for clientID in [GFNEndpoints.deviceFlowClientID, GFNEndpoints.clientID] {
            var req = URLRequest(url: URL(string: GFNEndpoints.tokenEndpoint)!)
            req.httpMethod = "POST"
            req.setValue("application/x-www-form-urlencoded; charset=UTF-8", forHTTPHeaderField: "Content-Type")
            req.setValue(GFNEndpoints.nvFileOrigin, forHTTPHeaderField: "Origin")
            req.setValue(GFNEndpoints.userAgent, forHTTPHeaderField: "User-Agent")
            req.httpBody = formBody([
                ("grant_type", "refresh_token"),
                ("refresh_token", refreshToken),
                ("client_id", clientID),
            ])
            if let (data, resp) = try? await session.data(for: req),
               (resp as? HTTPURLResponse)?.statusCode == 200,
               let refreshed = try? await buildSessionTokens(fromTokenData: data, existing: current)
            {
                try? saveSession(refreshed)
                return refreshed
            }
        }
        return current
    }

    private func buildSessionTokens(fromTokenData data: Data, existing: GFNSessionTokens? = nil) async throws -> GFNSessionTokens {
        struct TokenResponse: Decodable {
            let access_token: String
            let refresh_token: String?
            let id_token: String?
            let expires_in: Int?
            let client_token: String?
        }
        let decoded = try JSONDecoder().decode(TokenResponse.self, from: data)
        let jwt = decoded.id_token ?? decoded.access_token
        let claims = parseJWTClaims(jwt)
        let streamingBase = await resolveDefaultStreamingURL() ?? existing?.streamingBaseURL ?? GFNEndpoints.defaultStreamingURL
        return GFNSessionTokens(
            accessToken: decoded.access_token,
            refreshToken: decoded.refresh_token ?? existing?.refreshToken,
            idToken: decoded.id_token ?? existing?.idToken,
            expiresAt: Date().addingTimeInterval(TimeInterval(decoded.expires_in ?? 86400)),
            clientToken: decoded.client_token ?? existing?.clientToken,
            streamingBaseURL: streamingBase,
            displayName: claims.name ?? existing?.displayName ?? "Cloud User",
            membershipTier: claims.tier ?? existing?.membershipTier ?? "MEMBER",
            userId: claims.sub ?? existing?.userId ?? ""
        )
    }

    private func resolveDefaultStreamingURL() async -> String? {
        var req = URLRequest(url: URL(string: GFNEndpoints.serviceUrlsEndpoint)!)
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue(GFNEndpoints.userAgent, forHTTPHeaderField: "User-Agent")
        guard let (data, resp) = try? await session.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200
        else { return nil }
        struct ServiceResp: Decodable {
            struct Info: Decodable {
                struct Endpoint: Decodable {
                    let idpId: String
                    let streamingServiceUrl: String
                }
                let gfnServiceEndpoints: [Endpoint]?
            }
            let gfnServiceInfo: Info?
        }
        let parsed = try? JSONDecoder().decode(ServiceResp.self, from: data)
        let url = parsed?.gfnServiceInfo?.gfnServiceEndpoints?.first(where: { $0.idpId == GFNEndpoints.defaultIdpID })?.streamingServiceUrl
            ?? parsed?.gfnServiceInfo?.gfnServiceEndpoints?.first?.streamingServiceUrl
        return url.map { $0.hasSuffix("/") ? $0 : "\($0)/" }
    }

    private func parseJWTClaims(_ jwt: String) -> (sub: String?, name: String?, tier: String?) {
        let parts = jwt.split(separator: ".")
        guard parts.count == 3 else { return (nil, nil, nil) }
        var b64 = parts[1].replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while b64.count % 4 != 0 { b64 += "=" }
        guard let data = Data(base64Encoded: b64) else { return (nil, nil, nil) }
        struct Claims: Decodable {
            let sub: String?
            let preferred_username: String?
            let email: String?
            let gfn_tier: String?
        }
        let c = try? JSONDecoder().decode(Claims.self, from: data)
        let name = c?.preferred_username ?? c?.email?.components(separatedBy: "@").first
        return (c?.sub, name, c?.gfn_tier)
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
