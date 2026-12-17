import Foundation
import PrismCore

public nonisolated enum XboxEndpoints {
    public static let microsoftClientID = "1f907974-e22b-4810-a9de-d9647380c97e"
    public static let scope = "xboxlive.signin openid profile offline_access"
    public static let deviceCodeURL = URL(string: "https://login.microsoftonline.com/consumers/oauth2/v2.0/devicecode")!
    public static let tokenURL = URL(string: "https://login.microsoftonline.com/consumers/oauth2/v2.0/token")!
    public static let liveTokenURL = URL(string: "https://login.live.com/oauth20_token.srf")!
    public static let userAuthURL = URL(string: "https://user.auth.xboxlive.com/user/authenticate")!
    public static let xstsAuthURL = URL(string: "https://xsts.auth.xboxlive.com/xsts/authorize")!
}

public nonisolated enum XboxOffering: String, Codable, Sendable {
    case home = "xhome"
    case cloud = "xgpuweb"
    case cloudFreeToPlay = "xgpuwebf2p"

    public var loginURL: URL {
        URL(string: "https://\(rawValue).gssv-play-prod.xboxlive.com/v2/login/user")!
    }
}

public nonisolated struct XboxStoredAccount: Codable, Sendable {
    public var xuid: String
    public var gamertag: String
    public var accessToken: String
    public var refreshToken: String?
    public var expiresAt: Date
    public var cloudOffering: XboxOffering?

    public var isNearExpiry: Bool {
        expiresAt.timeIntervalSinceNow < 300
    }
}

public nonisolated struct XboxStreamingSessionContext: Sendable {
    public let token: String
    public let baseURL: URL
    public let offering: XboxOffering
}

public actor XboxAuthClient {
    public static let shared = XboxAuthClient()

    private let session: URLSession
    private let keychain = KeychainStore()
    private let keychainAccount = "xbox.account.v1"
    private var pendingDevicePrompts: [String: (deviceCode: String, interval: Int, expiresAt: Date)] = [:]
    private var cachedStreaming: [XboxOffering: (token: String, baseURL: URL, expiresAt: Date)] = [:]

    public init(session: URLSession = .shared) {
        self.session = session
    }

    public func loadSavedAccount() -> XboxStoredAccount? {
        try? keychain.loadCodable(XboxStoredAccount.self, account: keychainAccount)
    }

    public func saveAccount(_ account: XboxStoredAccount) throws {
        cachedStreaming.removeAll()
        try keychain.saveCodable(account, account: keychainAccount)
    }

    public func signOut() {
        cachedStreaming.removeAll()
        try? keychain.delete(account: keychainAccount)
    }

    public func startDeviceCodeSignIn(for providerID: ProviderID) async throws -> DeviceCodePromptInfo {
        var req = URLRequest(url: XboxEndpoints.deviceCodeURL)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        req.httpBody = formBody([
            ("client_id", XboxEndpoints.microsoftClientID),
            ("scope", XboxEndpoints.scope),
            ("response_type", "device_code"),
        ])
        let (data, resp) = try await session.data(for: req)
        guard (resp as? HTTPURLResponse)?.statusCode == 200 else {
            throw ProviderError.networkError("Microsoft device code request failed.")
        }
        struct Resp: Decodable {
            let device_code: String
            let user_code: String
            let verification_uri: String
            let verification_uri_complete: String?
            let expires_in: Int
            let interval: Int?
        }
        let decoded = try JSONDecoder().decode(Resp.self, from: data)
        guard let url = URL(string: decoded.verification_uri) else {
            throw ProviderError.networkError("Invalid verification URI.")
        }
        let expiresAt = Date().addingTimeInterval(TimeInterval(decoded.expires_in))
        let id = UUID().uuidString
        pendingDevicePrompts[id] = (decoded.device_code, decoded.interval ?? 5, expiresAt)
        return DeviceCodePromptInfo(
            id: id,
            providerID: providerID,
            userCode: decoded.user_code,
            verificationURL: url,
            verificationURLComplete: decoded.verification_uri_complete.flatMap(URL.init(string:))
                ?? url.appending(queryItems: [URLQueryItem(name: "otc", value: decoded.user_code)]),
            expiresAt: expiresAt,
            detailText: "Open Microsoft's verification page and enter the code to sign in with your Xbox account."
        )
    }

    public func completeDeviceCodeSignIn(promptID: String) async throws -> XboxStoredAccount {
        guard let pending = pendingDevicePrompts[promptID] else {
            throw ProviderError.sessionFailed("Device sign-in session expired.")
        }
        var interval = TimeInterval(max(pending.interval, 3))
        while Date() < pending.expiresAt {
            try Task.checkCancellation()
            try await Task.sleep(for: .seconds(interval))
            var req = URLRequest(url: XboxEndpoints.tokenURL)
            req.httpMethod = "POST"
            req.setValue("application/x-www-form-urlencoded; charset=UTF-8", forHTTPHeaderField: "Content-Type")
            req.httpBody = formBody([
                ("client_id", XboxEndpoints.microsoftClientID),
                ("grant_type", "urn:ietf:params:oauth:grant-type:device_code"),
                ("device_code", pending.deviceCode),
            ])
            let (data, _) = try await session.data(for: req)
            struct TokenResp: Decodable {
                let access_token: String?
                let refresh_token: String?
                let expires_in: Int?
                let error: String?
                let error_description: String?
            }
            let decoded = try JSONDecoder().decode(TokenResp.self, from: data)
            if let access = decoded.access_token {
                pendingDevicePrompts.removeValue(forKey: promptID)
                let userToken = try await fetchUserToken(msAccessToken: access)
                let xsts = try await fetchXSTSToken(userToken: userToken, relyingParty: "http://xboxlive.com")
                let account = XboxStoredAccount(
                    xuid: xsts.xuid ?? "xbox-user",
                    gamertag: xsts.gamertag ?? "Xbox Player",
                    accessToken: access,
                    refreshToken: decoded.refresh_token,
                    expiresAt: Date().addingTimeInterval(TimeInterval(decoded.expires_in ?? 3600)),
                    cloudOffering: nil
                )
                try keychain.saveCodable(account, account: keychainAccount)
                return account
            }
            if decoded.error == "authorization_pending" { continue }
            if decoded.error == "slow_down" { interval += 5; continue }
            if let err = decoded.error {
                throw ProviderError.sessionFailed(decoded.error_description ?? err)
            }
        }
        pendingDevicePrompts.removeValue(forKey: promptID)
        throw ProviderError.sessionFailed("Microsoft sign-in timed out.")
    }

    public func streamingContext(for offering: XboxOffering) async throws -> XboxStreamingSessionContext {
        if let cached = cachedStreaming[offering], cached.expiresAt.timeIntervalSinceNow > 120 {
            return XboxStreamingSessionContext(token: cached.token, baseURL: cached.baseURL, offering: offering)
        }
        let account = try await validAccount()
        let userToken = try await fetchUserToken(msAccessToken: account.accessToken)
        let gssvXSTS = try await fetchXSTSToken(userToken: userToken, relyingParty: "http://gssv.xboxlive.com/")

        do {
            return try await loginGSSV(gssvToken: gssvXSTS.token, offering: offering)
        } catch {
            if offering == .cloud {
                return try await loginGSSV(gssvToken: gssvXSTS.token, offering: .cloudFreeToPlay)
            }
            throw error
        }
    }

    public func transferToken() async throws -> String {
        let account = try await validAccount()
        guard let refresh = account.refreshToken else {
            throw ProviderError.notSignedIn("Console Cloud / Remote")
        }
        var req = URLRequest(url: XboxEndpoints.liveTokenURL)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        req.httpBody = formBody([
            ("client_id", XboxEndpoints.microsoftClientID),
            ("grant_type", "refresh_token"),
            ("refresh_token", refresh),
            ("scope", "service::http://Passport.NET/purpose::PURPOSE_XBOX_CLOUD_CONSOLE_TRANSFER_TOKEN"),
        ])
        let (data, resp) = try await session.data(for: req)
        guard (resp as? HTTPURLResponse)?.statusCode == 200 else {
            throw ProviderError.sessionFailed("Unable to acquire Xbox transfer token.")
        }
        struct Resp: Decodable { let access_token: String }
        return try JSONDecoder().decode(Resp.self, from: data).access_token
    }

    private func validAccount() async throws -> XboxStoredAccount {
        guard var account = loadSavedAccount() else {
            throw ProviderError.notSignedIn("Console Cloud / Remote")
        }
        if !account.isNearExpiry {
            return account
        }
        guard let refresh = account.refreshToken else {
            return account
        }
        var req = URLRequest(url: XboxEndpoints.tokenURL)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        req.httpBody = formBody([
            ("client_id", XboxEndpoints.microsoftClientID),
            ("grant_type", "refresh_token"),
            ("refresh_token", refresh),
            ("scope", XboxEndpoints.scope),
        ])
        if let (data, resp) = try? await session.data(for: req),
           (resp as? HTTPURLResponse)?.statusCode == 200
        {
            struct Resp: Decodable { let access_token: String; let refresh_token: String?; let expires_in: Int? }
            if let decoded = try? JSONDecoder().decode(Resp.self, from: data) {
                account.accessToken = decoded.access_token
                account.refreshToken = decoded.refresh_token ?? refresh
                account.expiresAt = Date().addingTimeInterval(TimeInterval(decoded.expires_in ?? 3600))
                try? keychain.saveCodable(account, account: keychainAccount)
            }
        }
        return account
    }

    private func fetchUserToken(msAccessToken: String) async throws -> String {
        let body: [String: Any] = [
            "Properties": [
                "AuthMethod": "RPS",
                "RpsTicket": "d=\(msAccessToken)",
                "SiteName": "user.auth.xboxlive.com",
            ],
            "RelyingParty": "http://auth.xboxlive.com",
            "TokenType": "JWT",
        ]
        let (token, _, _) = try await postXboxToken(url: XboxEndpoints.userAuthURL, body: body)
        return token
    }

    private func fetchXSTSToken(userToken: String, relyingParty: String) async throws -> (token: String, gamertag: String?, xuid: String?) {
        let body: [String: Any] = [
            "Properties": ["SandboxId": "RETAIL", "UserTokens": [userToken]],
            "RelyingParty": relyingParty,
            "TokenType": "JWT",
        ]
        return try await postXboxToken(url: XboxEndpoints.xstsAuthURL, body: body)
    }

    private func postXboxToken(url: URL, body: [String: Any]) async throws -> (token: String, gamertag: String?, xuid: String?) {
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("1", forHTTPHeaderField: "x-xbl-contract-version")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("https://www.xbox.com", forHTTPHeaderField: "Origin")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, resp) = try await session.data(for: req)
        guard (resp as? HTTPURLResponse)?.statusCode == 200 else {
            throw ProviderError.sessionFailed("Xbox Live authentication failed (HTTP \((resp as? HTTPURLResponse)?.statusCode ?? -1)).")
        }
        struct Resp: Decodable {
            struct Claims: Decodable {
                struct User: Decodable {
                    let gtg: String?
                    let xid: String?
                }
                let xui: [User]
            }
            let Token: String
            let DisplayClaims: Claims
        }
        let decoded = try JSONDecoder().decode(Resp.self, from: data)
        return (decoded.Token, decoded.DisplayClaims.xui.first?.gtg, decoded.DisplayClaims.xui.first?.xid)
    }

    private func loginGSSV(gssvToken: String, offering: XboxOffering) async throws -> XboxStreamingSessionContext {
        var req = URLRequest(url: offering.loginURL)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("XboxComBrowser", forHTTPHeaderField: "x-gssv-client")
        req.httpBody = try JSONSerialization.data(withJSONObject: ["token": gssvToken, "offeringId": offering.rawValue])
        let (data, resp) = try await session.data(for: req)
        guard (resp as? HTTPURLResponse)?.statusCode == 200 else {
            throw ProviderError.sessionFailed("Xbox GSSV login failed for \(offering.rawValue).")
        }
        struct LoginResp: Decodable {
            struct Settings: Decodable {
                struct Region: Decodable {
                    let baseUri: String
                    let isDefault: Bool?
                }
                let regions: [Region]
            }
            let gsToken: String
            let durationInSeconds: Int
            let offeringSettings: Settings
        }
        let decoded = try JSONDecoder().decode(LoginResp.self, from: data)
        guard let region = decoded.offeringSettings.regions.first(where: { $0.isDefault == true }) ?? decoded.offeringSettings.regions.first,
              let baseURL = URL(string: region.baseUri)
        else {
            throw ProviderError.sessionFailed("No Xbox streaming region available.")
        }
        let expiresAt = Date().addingTimeInterval(TimeInterval(decoded.durationInSeconds))
        cachedStreaming[offering] = (decoded.gsToken, baseURL, expiresAt)
        return XboxStreamingSessionContext(token: decoded.gsToken, baseURL: baseURL, offering: offering)
    }

    private func formBody(_ fields: [(String, String)]) -> Data {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        let str = fields.map { k, v in
            let ek = k.addingPercentEncoding(withAllowedCharacters: allowed) ?? k
            let ev = v.addingPercentEncoding(withAllowedCharacters: allowed) ?? v
            return "\(ek)=\(ev)"
        }.joined(separator: "&")
        return Data(str.utf8)
    }
}
