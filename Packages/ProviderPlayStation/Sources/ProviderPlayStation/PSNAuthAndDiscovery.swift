import CryptoKit
import Darwin
import Foundation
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

/// Clean-room MIT PSN PKCE OAuth, POSIX BSD UDP broadcast console discovery (`9302` PS5 / `987` PS4)
/// reading the true console IP via `recvfrom`, `WAKEUP`, and 8-digit PIN registration.
public actor PSNAuthAndDiscoveryClient {
    public static let authorizeBaseURL = URL(string: "https://ca.account.sony.com/api/authz/v3/oauth/authorize")!
    public static let tokenEndpointURL = URL(string: "https://ca.account.sony.com/api/authz/v3/oauth/token")!
    public static let profileURL = URL(string: "https://m.np.playstation.com/api/userProfile/v1/internal/users/me/profiles")!
    public static let clientID = "09515159-7237-4370-9b40-3806e67c0891"
    public static let basicAuthHeader = "Basic MDk1MTUxNTktNzIzNy00MzcwLTliNDAtMzgwNmU2N2MwODkxOnVjUGprYTV0bnRCMktxc1A="
    public static let redirectURI = "com.scee.psxandroid.scecompcall://redirect"

    private static let tokensKey = "provider.playstation.tokens"
    private static let consolesKey = "provider.playstation.consoles"
    private static let registeredConsolesKey = "provider.playstation.registeredConsoles"
    private static let manualAccountIDKey = "provider.playstation.manualAccountID"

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

    public func ensureValidTokens() async throws -> PSNSessionTokens {
        guard let saved = loadTokens() else {
            throw ProviderError.notSignedIn("PlayStation Network")
        }
        if !saved.isExpired {
            return saved
        }
        return try await refreshTokens(saved)
    }

    public func refreshTokens(_ current: PSNSessionTokens) async throws -> PSNSessionTokens {
        guard let refreshToken = current.refreshToken, !refreshToken.isEmpty else {
            throw ProviderError.notSignedIn("PlayStation Network")
        }
        var req = URLRequest(url: Self.tokenEndpointURL)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.setValue(Self.basicAuthHeader, forHTTPHeaderField: "Authorization")
        var bodyComps = URLComponents()
        bodyComps.queryItems = [
            URLQueryItem(name: "refresh_token", value: refreshToken),
            URLQueryItem(name: "grant_type", value: "refresh_token"),
            URLQueryItem(name: "token_format", value: "jwt"),
            URLQueryItem(name: "scope", value: "psn:mobile.v2.core psn:clientapp"),
        ]
        req.httpBody = bodyComps.percentEncodedQuery?.data(using: .utf8)

        let (data, response) = try await urlSession.data(for: req)
        guard let http = response as? HTTPURLResponse, (200 ..< 300).contains(http.statusCode),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let access = json["access_token"] as? String
        else {
            let errText = String(data: data, encoding: .utf8) ?? ""
            throw ProviderError.sessionFailed("PSN token refresh failed: \(errText)")
        }
        let nextRefresh = (json["refresh_token"] as? String) ?? refreshToken
        let ttl = (json["expires_in"] as? TimeInterval) ?? 3600
        let updated = PSNSessionTokens(
            accessToken: access,
            refreshToken: nextRefresh,
            accountID: current.accountID,
            onlineID: current.onlineID,
            expiresAt: Date().addingTimeInterval(ttl)
        )
        try saveTokens(updated)
        return updated
    }

    public func loadConsoles() -> [ManualHostEntry] {
        (try? keychain.loadCodable([ManualHostEntry].self, account: Self.consolesKey)) ?? []
    }

    public func saveConsoles(_ entries: [ManualHostEntry]) throws {
        try keychain.saveCodable(entries, account: Self.consolesKey)
    }

    public func loadRegisteredConsole(for hostID: String) -> PSRegisteredConsole? {
        let map = (try? keychain.loadCodable([String: PSRegisteredConsole].self, account: Self.registeredConsolesKey)) ?? [:]
        return map[hostID]
    }

    public func saveRegisteredConsole(_ reg: PSRegisteredConsole, for hostID: String) throws {
        var map = (try? keychain.loadCodable([String: PSRegisteredConsole].self, account: Self.registeredConsolesKey)) ?? [:]
        map[hostID] = reg
        try keychain.saveCodable(map, account: Self.registeredConsolesKey)
    }

    public func deleteRegisteredConsole(for hostID: String) {
        var map = (try? keychain.loadCodable([String: PSRegisteredConsole].self, account: Self.registeredConsolesKey)) ?? [:]
        map.removeValue(forKey: hostID)
        try? keychain.saveCodable(map, account: Self.registeredConsolesKey)
    }

    public func loadManualAccountID() -> PSAccountID? {
        guard let raw = UserDefaults.standard.string(forKey: Self.manualAccountIDKey) else { return nil }
        return PSAccountID(parsing: raw)
    }

    public func saveManualAccountID(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            UserDefaults.standard.removeObject(forKey: Self.manualAccountIDKey)
        } else {
            UserDefaults.standard.set(trimmed, forKey: Self.manualAccountIDKey)
        }
    }

    public func exchangeCode(_ code: String, verifier: String) async throws -> PSNSessionTokens {
        var req = URLRequest(url: Self.tokenEndpointURL)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.setValue(Self.basicAuthHeader, forHTTPHeaderField: "Authorization")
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
            let errText = String(data: data, encoding: .utf8) ?? ""
            throw ProviderError.sessionFailed("PSN OAuth code exchange failed: \(errText)")
        }
        let refresh = json["refresh_token"] as? String
        let ttl = (json["expires_in"] as? TimeInterval) ?? 3600
        let profile = await fetchProfile(accessToken: access)
        let accountID = profile.accountId ?? (json["user_id"] as? String) ?? "psn-user"
        let onlineID = profile.onlineId ?? "PSN Player"

        return PSNSessionTokens(
            accessToken: access,
            refreshToken: refresh,
            accountID: accountID,
            onlineID: onlineID,
            expiresAt: Date().addingTimeInterval(ttl)
        )
    }

    private func fetchProfile(accessToken: String) async -> (onlineId: String?, accountId: String?) {
        var req = URLRequest(url: Self.profileURL)
        req.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        guard let (data, resp) = try? await urlSession.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return (nil, nil) }
        return (json["onlineId"] as? String, json["accountId"] as? String)
    }

    /// Broadcasts UDP `SRCH` on both PS5 port `9302` and PS4 port `987` and extracts the true responder LAN IP via `recvfrom`.
    public func discoverConsoles(timeout: TimeInterval = 1.6) async -> [ManualHostEntry] {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let entries = Self.performBroadcastDiscovery(timeoutSeconds: timeout)
                continuation.resume(returning: entries)
            }
        }
    }

    public func sendWakeupPacket(address: String, hostID: String? = nil, isPS5: Bool = true) {
        let port: UInt16 = isPS5 ? 9302 : 987
        let regCred = hostID.flatMap { loadRegisteredConsole(for: $0)?.wakeupCredentialString }
        let credentialID = regCred ?? loadTokens()?.accountID ?? "0000000000000000"
        let payload = Self.buildWakeupPacket(credentialID: credentialID, isPS5: isPS5)

        DispatchQueue.global(qos: .userInitiated).async {
            let fd = socket(AF_INET, SOCK_DGRAM, 0)
            guard fd >= 0 else { return }
            defer { close(fd) }

            var broadcastEnable: Int32 = 1
            setsockopt(fd, SOL_SOCKET, SO_BROADCAST, &broadcastEnable, socklen_t(MemoryLayout<Int32>.size))

            var addr = sockaddr_in()
            addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_port = port.bigEndian
            if inet_pton(AF_INET, address, &addr.sin_addr) != 1 {
                addr.sin_addr.s_addr = INADDR_BROADCAST
            }

            payload.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return }
                withUnsafePointer(to: &addr) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                        _ = sendto(fd, base, raw.count, 0, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
                    }
                }
            }
        }
    }

    public func registerConsole(host: ManualHostEntry, pin: String, accountID: String) async throws -> ManualHostEntry {
        guard pin.count == 8, pin.allSatisfy(\.isNumber) else {
            throw ProviderError.sessionFailed("PlayStation Remote Play registration requires an 8-digit numeric PIN.")
        }
        guard let parsedAccountID = PSAccountID(parsing: accountID)
            ?? loadTokens().flatMap({ PSAccountID(parsing: $0.accountID) })
            ?? loadManualAccountID()
        else {
            throw ProviderError.notSignedIn("Sign in to PlayStation Network (or enter your PSN Account ID when pairing) first.")
        }

        let registered = try await PSRegistrationClient.register(
            address: host.hostAddress,
            port: host.port > 0 ? host.port : 9295,
            accountID: parsedAccountID,
            pinString: pin
        )
        try saveRegisteredConsole(registered, for: host.id)
        var updated = host
        updated.isPaired = true
        updated.certificateFingerprint = registered.registKeyHeaderHex
        if let nickname = registered.nickname, !nickname.isEmpty, updated.name.hasPrefix("PS5 (") {
            updated.name = nickname
        }
        return updated
    }

    private static func performBroadcastDiscovery(timeoutSeconds: TimeInterval) -> [ManualHostEntry] {
        let fd = socket(AF_INET, SOCK_DGRAM, 0)
        guard fd >= 0 else { return [] }
        defer { close(fd) }

        var broadcast: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_BROADCAST, &broadcast, socklen_t(MemoryLayout<Int32>.size))

        let targets: [(port: UInt16, isPS5: Bool)] = [(9302, true), (987, false)]
        for target in targets {
            let probe = buildDiscoveryProbePacket(isPS5: target.isPS5)
            var bcast = sockaddr_in()
            bcast.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            bcast.sin_family = sa_family_t(AF_INET)
            bcast.sin_port = target.port.bigEndian
            bcast.sin_addr.s_addr = INADDR_BROADCAST

            probe.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return }
                withUnsafePointer(to: &bcast) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                        _ = sendto(fd, base, raw.count, 0, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
                    }
                }
            }
        }

        var entries: [ManualHostEntry] = []
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        var recvBuf = [UInt8](repeating: 0, count: 4096)

        while Date() < deadline {
            let remainingMs = max(1, Int32(deadline.timeIntervalSinceNow * 1000))
            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let ready = poll(&pfd, 1, remainingMs)
            guard ready > 0, (pfd.revents & Int16(POLLIN)) != 0 else { break }

            var senderAddr = sockaddr_in()
            var senderLen = socklen_t(MemoryLayout<sockaddr_in>.size)
            let n = withUnsafeMutablePointer(to: &senderAddr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                    recvfrom(fd, &recvBuf, recvBuf.count, 0, sa, &senderLen)
                }
            }
            guard n > 0 else { continue }

            var ipBuf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            var addrCopy = senderAddr.sin_addr
            guard inet_ntop(AF_INET, &addrCopy, &ipBuf, socklen_t(INET_ADDRSTRLEN)) != nil else { continue }
            let ipString = ipBuf.withUnsafeBytes { String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self) }
            let data = Data(recvBuf.prefix(n))

            if let parsed = parseDiscoveryResponse(data, sourceAddress: ipString) {
                let entry = ManualHostEntry(
                    id: "psn:\(parsed.hostID)",
                    providerID: .playStationRemote,
                    name: "\(parsed.name) (\(parsed.model))",
                    hostAddress: parsed.address,
                    port: parsed.port,
                    isPaired: false
                )
                if !entries.contains(where: { $0.id == entry.id }) {
                    entries.append(entry)
                }
            }
        }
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
