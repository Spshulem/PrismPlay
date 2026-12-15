import CryptoKit
import Foundation
import PrismCore

public struct LunaSessionTokens: Codable, Sendable, Equatable {
    public let accessToken: String
    public let refreshToken: String?
    public let accountName: String
    public let expiresAt: Date

    public var isExpired: Bool {
        Date() >= expiresAt.addingTimeInterval(-60)
    }
}

public struct LunaSessionAllocation: Codable, Sendable, Equatable {
    public let sessionId: String
    public let signalingURL: URL
    public let iceURLs: [String]
}

public enum LunaInputCodec {
    public static func encodeGamepad(_ state: GamepadInputState) -> Data {
        let obj: [String: Any] = [
            "kind": "gamepad",
            "index": state.controllerIndex,
            "buttons": state.buttons.rawValue,
            "lt": Double(state.leftTrigger),
            "rt": Double(state.rightTrigger),
            "lx": Double(state.leftStickX),
            "ly": Double(state.leftStickY),
            "rx": Double(state.rightStickX),
            "ry": Double(state.rightStickY),
        ]
        return (try? JSONSerialization.data(withJSONObject: obj)) ?? Data()
    }

    public static func encodeMouse(_ event: MouseInputEvent) -> Data {
        let obj: [String: Any]
        switch event {
        case let .relativeMove(dx, dy):
            obj = ["kind": "mouseMove", "dx": Int(dx), "dy": Int(dy)]
        case let .button(index, isDown):
            obj = ["kind": "mouseButton", "button": Int(index), "down": isDown]
        case let .wheel(deltaY):
            obj = ["kind": "mouseWheel", "dy": Int(deltaY)]
        }
        return (try? JSONSerialization.data(withJSONObject: obj)) ?? Data()
    }

    public static func encodeKeyboard(_ event: KeyboardInputEvent) -> Data {
        let obj: [String: Any] = [
            "kind": "keyboard",
            "usage": Int(event.hidUsageCode),
            "down": event.isDown,
            "shift": event.shift,
            "ctrl": event.control,
            "alt": event.alt,
            "meta": event.command,
        ]
        return (try? JSONSerialization.data(withJSONObject: obj)) ?? Data()
    }
}

/// Clean-room MIT Amazon Login-with-Amazon (LWA) PKCE + Device Code + Luna Cloud Game client.
public actor LunaAuthAndClient {
    public static let authorizeURL = URL(string: "https://www.amazon.com/ap/oa")!
    public static let deviceCodeURL = URL(string: "https://api.amazon.com/auth/o2/create/codepair")!
    public static let tokenURL = URL(string: "https://api.amazon.com/auth/o2/token")!
    public static let catalogURL = URL(string: "https://luna.amazon.com/api/v1/catalog")!
    public static let clientID = "amzn1.application-oa2-client.prismplay"
    public static let redirectURI = "prismplay://luna-callback"

    private static let tokensKey = "provider.luna.tokens"
    private let keychain: KeychainStore
    private let urlSession: URLSession

    public init(keychain: KeychainStore = KeychainStore(), urlSession: URLSession = .shared) {
        self.keychain = keychain
        self.urlSession = urlSession
    }

    public static func makePKCEPair() -> (verifier: String, challenge: String) {
        let bytes = (0 ..< 32).map { _ in UInt8.random(in: 0 ... 255) }
        let verifier = Data(bytes).base64URLEncodedString()
        let digest = SHA256.hash(data: Data(verifier.utf8))
        return (verifier, Data(digest).base64URLEncodedString())
    }

    public static func buildAuthorizeURL(codeChallenge: String, state: String = UUID().uuidString) -> URL? {
        var comps = URLComponents(url: authorizeURL, resolvingAgainstBaseURL: false)
        comps?.queryItems = [
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "scope", value: "profile"),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "code_challenge", value: codeChallenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
        ]
        return comps?.url
    }

    public func loadSavedTokens() -> LunaSessionTokens? {
        try? keychain.loadCodable(LunaSessionTokens.self, account: Self.tokensKey)
    }

    public func saveTokens(_ tokens: LunaSessionTokens) throws {
        try keychain.saveCodable(tokens, account: Self.tokensKey)
    }

    public func clearTokens() {
        try? keychain.delete(account: Self.tokensKey)
    }

    public func exchangeCode(_ code: String, verifier: String) async throws -> LunaSessionTokens {
        var req = URLRequest(url: Self.tokenURL)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var body = URLComponents()
        body.queryItems = [
            URLQueryItem(name: "grant_type", value: "authorization_code"),
            URLQueryItem(name: "code", value: code),
            URLQueryItem(name: "redirect_uri", value: Self.redirectURI),
            URLQueryItem(name: "client_id", value: Self.clientID),
            URLQueryItem(name: "code_verifier", value: verifier),
        ]
        req.httpBody = body.percentEncodedQuery?.data(using: .utf8)

        let (data, response) = try await urlSession.data(for: req)
        guard let http = response as? HTTPURLResponse, (200 ..< 300).contains(http.statusCode),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let access = json["access_token"] as? String
        else {
            throw ProviderError.sessionFailed("Amazon LWA token exchange failed.")
        }
        return LunaSessionTokens(
            accessToken: access,
            refreshToken: json["refresh_token"] as? String,
            accountName: "Amazon Account",
            expiresAt: Date().addingTimeInterval((json["expires_in"] as? TimeInterval) ?? 3600)
        )
    }

    public func startDeviceCodeAuthorization() async throws -> DeviceCodePromptInfo {
        var req = URLRequest(url: Self.deviceCodeURL)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var body = URLComponents()
        body.queryItems = [
            URLQueryItem(name: "response_type", value: "device_code"),
            URLQueryItem(name: "client_id", value: Self.clientID),
            URLQueryItem(name: "scope", value: "profile"),
        ]
        req.httpBody = body.percentEncodedQuery?.data(using: .utf8)

        let (data, response) = try await urlSession.data(for: req)
        guard let http = response as? HTTPURLResponse, (200 ..< 300).contains(http.statusCode),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let userCode = json["user_code"] as? String,
              let deviceCode = json["device_code"] as? String
        else {
            throw ProviderError.sessionFailed("Amazon LWA device code request failed.")
        }
        let uriString = (json["verification_uri"] as? String) ?? "https://www.amazon.com/a/code"
        let expires = (json["expires_in"] as? TimeInterval) ?? 300
        let interval = (json["interval"] as? TimeInterval) ?? 5
        return DeviceCodePromptInfo(
            id: "\(deviceCode)|\(interval)",
            providerID: .amazonLuna,
            userCode: userCode,
            verificationURL: URL(string: uriString) ?? URL(string: "https://www.amazon.com/a/code")!,
            expiresAt: Date().addingTimeInterval(expires)
        )
    }

    public func pollDeviceCode(prompt: DeviceCodePromptInfo) async throws -> LunaSessionTokens {
        let parts = prompt.id.split(separator: "|", maxSplits: 1).map(String.init)
        let deviceCode = parts.first ?? prompt.id
        let interval = TimeInterval(parts.count > 1 ? parts[1] : "5") ?? 5
        while Date() < prompt.expiresAt {
            try Task.checkCancellation()
            var req = URLRequest(url: Self.tokenURL)
            req.httpMethod = "POST"
            req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            var body = URLComponents()
            body.queryItems = [
                URLQueryItem(name: "grant_type", value: "device_code"),
                URLQueryItem(name: "device_code", value: deviceCode),
                URLQueryItem(name: "user_code", value: prompt.userCode),
            ]
            req.httpBody = body.percentEncodedQuery?.data(using: .utf8)
            let (data, response) = try await urlSession.data(for: req)
            if let http = response as? HTTPURLResponse, (200 ..< 300).contains(http.statusCode),
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let access = json["access_token"] as? String
            {
                return LunaSessionTokens(
                    accessToken: access,
                    refreshToken: json["refresh_token"] as? String,
                    accountName: "Amazon Account",
                    expiresAt: Date().addingTimeInterval((json["expires_in"] as? TimeInterval) ?? 3600)
                )
            }
            try await Task.sleep(for: .seconds(max(interval, 2.0)))
        }
        throw ProviderError.sessionFailed("Amazon device code expired.")
    }

    public func fetchCatalog(query: String?, accessToken: String) async throws -> [CatalogItem] {
        var req = URLRequest(url: Self.catalogURL)
        req.httpMethod = "GET"
        req.timeoutInterval = 15
        req.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await urlSession.data(for: req)
        guard let http = response as? HTTPURLResponse, (200 ..< 300).contains(http.statusCode) else {
            throw ProviderError.networkError("Amazon Luna catalog returned an authorization or network error.")
        }
        let items = Self.parseCatalog(from: data)
        if let q = query?.trimmingCharacters(in: .whitespacesAndNewlines), !q.isEmpty {
            return items.filter { $0.title.localizedCaseInsensitiveContains(q) }
        }
        return items
    }

    public static func parseCatalog(from data: Data) -> [CatalogItem] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let games = (root["games"] as? [[String: Any]]) ?? (root["items"] as? [[String: Any]])
        else { return [] }
        return games.compactMap { row in
            guard let id = row["id"] as? String,
                  let title = row["title"] as? String
            else { return nil }
            let poster = (row["posterUrl"] as? String).flatMap(URL.init(string:))
            return CatalogItem(
                id: "luna:\(id)",
                providerID: .amazonLuna,
                title: title,
                subtitle: (row["channel"] as? String) ?? "Amazon Luna",
                artworkURL: poster,
                storefront: row["genre"] as? String,
                supportsHDR: false,
                supports120Hz: false,
                metadata: ["launchId": id]
            )
        }
    }

    public func allocateSession(
        gameId: String,
        quality: StreamQualityConfig,
        accessToken: String
    ) async throws -> LunaSessionAllocation {
        let url = URL(string: "https://luna.amazon.com/api/v1/sessions")!
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 20
        req.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: [
            "gameId": gameId,
            "resolution": quality.resolution.wireResolutionString,
            "fps": min(quality.frameRate.rawValue, 60),
        ])
        let (data, response) = try await urlSession.data(for: req)
        guard let http = response as? HTTPURLResponse, (200 ..< 300).contains(http.statusCode),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let sessionId = json["sessionId"] as? String,
              let sigStr = json["signalingUrl"] as? String,
              let sigURL = URL(string: sigStr)
        else {
            throw ProviderError.sessionFailed("Amazon Luna session allocation failed.")
        }
        let ice = (json["iceServers"] as? [String]) ?? ["stun:stun.l.google.com:19302"]
        return LunaSessionAllocation(sessionId: sessionId, signalingURL: sigURL, iceURLs: ice)
    }
}

private extension Data {
    func base64URLEncodedString() -> String {
        base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
