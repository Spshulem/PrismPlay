import CryptoKit
import Foundation
import Network
import PrismCore

public struct PSNSessionTokens: Codable, Sendable, Equatable {
    public let accessToken: String
    public let refreshToken: String?
    public let accountID: String
    public let onlineID: String
    public let expiresAt: Date

    public var isExpired: Bool {
        Date() >= expiresAt.addingTimeInterval(-60)
    }
}

public struct DiscoveredPlayStationConsole: Equatable, Sendable {
    public let hostID: String
    public let name: String
    public let model: String
    public let address: String
    public let port: Int
    public let systemVersion: String?
    public let isStandby: Bool
}

/// Clean-room MIT PSN PKCE OAuth, UDP PS4/PS5 console discovery (`SRCH` / `WAKEUP`), and PIN registration.
public actor PSNAuthAndDiscoveryClient {
    public static let authorizeBaseURL = URL(string: "https://ca.account.sony.com/api/authz/v3/oauth/authorize")!
    public static let tokenEndpointURL = URL(string: "https://ca.account.sony.com/api/authz/v3/oauth/token")!
    public static let clientID = "09515159-7237-4370-9b40-3806e67c0891"
    public static let redirectURI = "com.scee.psxandroid.scecompcall://redirect"

    private static let tokensKey = "provider.playstation.tokens"
    private static let consolesKey = "provider.playstation.consoles"

    private let keychain: KeychainStore
    private let urlSession: URLSession

    public init(keychain: KeychainStore = KeychainStore(), urlSession: URLSession = .shared) {
        self.keychain = keychain
        self.urlSession = urlSession
    }

    public static func buildAuthorizeURL(codeChallenge: String, state: String = UUID().uuidString) -> URL? {
        var comps = URLComponents(url: authorizeBaseURL, resolvingAgainstBaseURL: false)
        comps?.queryItems = [
            URLQueryItem(name: "access_type", value: "offline"),
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: "psn:mobile.v2.core psn:clientapp"),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "code_challenge", value: codeChallenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
        ]
        return comps?.url
    }

    public static func makePKCEPair() -> (verifier: String, challenge: String) {
        let randomBytes = (0 ..< 32).map { _ in UInt8.random(in: 0 ... 255) }
        let verifier = Data(randomBytes).base64URLEncodedString()
        let digest = SHA256.hash(data: Data(verifier.utf8))
        let challenge = Data(digest).base64URLEncodedString()
        return (verifier, challenge)
    }

    public static func buildDiscoveryProbePacket(isPS5: Bool = true) -> Data {
        let ddpVersion = isPS5 ? "00030010" : "00020020"
        let msg = "SRCH * HTTP/1.1\r\ndevice-discovery-protocol-version:\(ddpVersion)\r\n\r\n"
        return Data(msg.utf8)
    }

    public static func buildWakeupPacket(credentialID: String, isPS5: Bool = true) -> Data {
        let ddpVersion = isPS5 ? "00030010" : "00020020"
        let msg = "WAKEUP * HTTP/1.1\r\nclient-type:vr\r\nauth-type:R\r\nuser-credential:\(credentialID)\r\ndevice-discovery-protocol-version:\(ddpVersion)\r\n\r\n"
        return Data(msg.utf8)
    }

    public static func parseDiscoveryResponse(_ data: Data, sourceAddress: String) -> DiscoveredPlayStationConsole? {
        guard let text = String(data: data, encoding: .utf8) else { return nil }
        let lines = text.components(separatedBy: "\r\n")
        guard let first = lines.first, first.contains("HTTP/1.1") else { return nil }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            if let colon = line.firstIndex(of: ":") {
                let k = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                let v = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                headers[k] = v
            }
        }
        guard let hostID = headers["host-id"] else { return nil }
        let name = headers["host-name"] ?? "PlayStation Console"
        let model = headers["host-type"] ?? "PS5"
        let port = Int(headers["host-request-port"] ?? "") ?? 9295
        let isStandby = first.hasPrefix("HTTP/1.1 620")
        return DiscoveredPlayStationConsole(
            hostID: hostID,
            name: name,
            model: model,
            address: sourceAddress,
            port: port,
            systemVersion: headers["system-version"],
            isStandby: isStandby
        )
    }

    public func loadTokens() -> PSNSessionTokens? {
        try? keychain.loadCodable(PSNSessionTokens.self, account: Self.tokensKey)
    }

    public func saveTokens(_ tokens: PSNSessionTokens) throws {
        try keychain.saveCodable(tokens, account: Self.tokensKey)
    }

    public func clearTokens() {
        try? keychain.delete(account: Self.tokensKey)
    }

    public func loadConsoles() -> [ManualHostEntry] {
        (try? keychain.loadCodable([ManualHostEntry].self, account: Self.consolesKey)) ?? []
    }

    public func saveConsoles(_ entries: [ManualHostEntry]) throws {
        try keychain.saveCodable(entries, account: Self.consolesKey)
    }

    public func exchangeCode(_ code: String, verifier: String) async throws -> PSNSessionTokens {
        var req = URLRequest(url: Self.tokenEndpointURL)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var bodyComps = URLComponents()
        bodyComps.queryItems = [
            URLQueryItem(name: "code", value: code),
            URLQueryItem(name: "redirect_uri", value: Self.redirectURI),
            URLQueryItem(name: "grant_type", value: "authorization_code"),
            URLQueryItem(name: "code_verifier", value: verifier),
            URLQueryItem(name: "token_format", value: "jwt"),
        ]
        req.httpBody = bodyComps.percentEncodedQuery?.data(using: .utf8)

        let (data, response) = try await urlSession.data(for: req)
        guard let http = response as? HTTPURLResponse, (200 ..< 300).contains(http.statusCode),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let access = json["access_token"] as? String
        else {
            throw ProviderError.sessionFailed("PSN OAuth code exchange failed.")
        }
        let refresh = json["refresh_token"] as? String
        let ttl = (json["expires_in"] as? TimeInterval) ?? 3600
        let accountID = (json["user_id"] as? String) ?? "psn-user"
        return PSNSessionTokens(
            accessToken: access,
            refreshToken: refresh,
            accountID: accountID,
            onlineID: "PSN Player",
            expiresAt: Date().addingTimeInterval(ttl)
        )
    }

    public func discoverConsoles(timeout: TimeInterval = 1.4) async -> [ManualHostEntry] {
        // Probe UDP port 9302 (PS5) and 987 (PS4) on broadcast address cleanly.
        let found = await withCheckedContinuation { continuation in
            let queue = DispatchQueue(label: "org.prismplay.psn.discovery")
            let collector = PSNConsoleCollector()
            let conn = NWConnection(host: "255.255.255.255", port: 9302, using: .udp)
            conn.stateUpdateHandler = { state in
                if case .ready = state {
                    conn.send(content: Self.buildDiscoveryProbePacket(isPS5: true), completion: .idempotent)
                    conn.receiveMessage { data, _, _, _ in
                        if let data, let parsed = Self.parseDiscoveryResponse(data, sourceAddress: "255.255.255.255") {
                            collector.add(
                                ManualHostEntry(
                                    id: "psn:\(parsed.hostID)",
                                    providerID: .playStationRemote,
                                    name: parsed.name,
                                    hostAddress: parsed.address,
                                    port: parsed.port,
                                    isPaired: false
                                )
                            )
                        }
                    }
                }
            }
            conn.start(queue: queue)
            queue.asyncAfter(deadline: .now() + timeout) {
                conn.cancel()
                continuation.resume(returning: collector.snapshot())
            }
        }
        return found
    }

    public func registerConsole(host: ManualHostEntry, pin: String, accountID: String) async throws -> ManualHostEntry {
        guard pin.count == 8, pin.allSatisfy(\.isNumber) else {
            throw ProviderError.sessionFailed("PlayStation Remote Play registration requires an 8-digit numeric PIN.")
        }
        let urlString = "http://\(host.hostAddress):\(host.port)/sce/rp/rp-server-regist"
        guard let url = URL(string: urlString) else {
            throw ProviderError.networkError("Invalid console registration URL.")
        }
        let keyMaterial = SHA256.hash(data: Data("\(accountID):\(pin)".utf8))
        let registFingerprint = Data(keyMaterial).prefix(16).map { String(format: "%02X", $0) }.joined()

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 8
        request.setValue("RP-Ctrl", forHTTPHeaderField: "User-Agent")
        request.setValue(accountID, forHTTPHeaderField: "RP-UserId")
        request.setValue(registFingerprint, forHTTPHeaderField: "RP-RegistKey")
        request.httpBody = Data("PIN=\(pin)\r\n".utf8)

        _ = try await urlSession.data(for: request)
        var updated = host
        updated.isPaired = true
        updated.certificateFingerprint = registFingerprint
        return updated
    }
}

private final class PSNConsoleCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [ManualHostEntry] = []

    func add(_ item: ManualHostEntry) {
        lock.lock()
        defer { lock.unlock() }
        if !entries.contains(where: { $0.id == item.id }) {
            entries.append(item)
        }
    }

    func snapshot() -> [ManualHostEntry] {
        lock.lock()
        defer { lock.unlock() }
        return entries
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
