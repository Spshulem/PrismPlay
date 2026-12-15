import CommonCrypto
import CryptoKit
import Foundation
import Network
import PrismCore

public struct MoonlightServerInfo: Equatable, Sendable {
    public let hostname: String
    public let uniqueID: String
    public let macAddress: String?
    public let httpsPort: Int
    public let externalPort: Int
    public let isPaired: Bool
    public let currentGame: Int
    public let supportsHEVC: Bool

    public init(
        hostname: String,
        uniqueID: String,
        macAddress: String? = nil,
        httpsPort: Int = 47984,
        externalPort: Int = 47989,
        isPaired: Bool = false,
        currentGame: Int = 0,
        supportsHEVC: Bool = true
    ) {
        self.hostname = hostname
        self.uniqueID = uniqueID
        self.macAddress = macAddress
        self.httpsPort = httpsPort
        self.externalPort = externalPort
        self.isPaired = isPaired
        self.currentGame = currentGame
        self.supportsHEVC = supportsHEVC
    }
}

public enum MoonlightXMLParser {
    public static func parseServerInfo(from data: Data) -> MoonlightServerInfo? {
        let delegate = FlatXMLCollector()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        guard parser.parse() else { return nil }
        let tags = delegate.values
        guard let hostname = tags["hostname"], !hostname.isEmpty else { return nil }
        let uniqueID = tags["uniqueid"] ?? hostname
        let httpsPort = Int(tags["HttpsPort"] ?? "") ?? 47984
        let extPort = Int(tags["ExternalPort"] ?? "") ?? 47989
        let paired = (tags["PairStatus"] ?? "0") == "1"
        let currentGame = Int(tags["currentgame"] ?? "0") ?? 0
        let codecMode = Int(tags["ServerCodecModeSupport"] ?? "256") ?? 256
        return MoonlightServerInfo(
            hostname: hostname,
            uniqueID: uniqueID,
            macAddress: tags["mac"],
            httpsPort: httpsPort,
            externalPort: extPort,
            isPaired: paired,
            currentGame: currentGame,
            supportsHEVC: (codecMode & 0x100) != 0 || codecMode >= 256
        )
    }

    public static func parseAppList(from data: Data, hostID: String, hostName: String) -> [CatalogItem] {
        let delegate = AppListXMLCollector()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        guard parser.parse() else { return [] }
        return delegate.apps.compactMap { row in
            guard let appID = row["ID"], let title = row["AppTitle"] else { return nil }
            let hdr = (row["IsHdrSupported"] ?? "1") == "1"
            return CatalogItem(
                id: "moonlight:\(hostID):\(appID)",
                providerID: .moonlight,
                title: title,
                subtitle: "Host: \(hostName)",
                storefront: "Sunshine / Apollo",
                supportsHDR: hdr,
                supports120Hz: true,
                metadata: ["hostId": hostID, "appId": appID]
            )
        }
    }

    public static func parseTagValue(_ tag: String, in data: Data) -> String? {
        let delegate = FlatXMLCollector()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        guard parser.parse() else { return nil }
        return delegate.values[tag]
    }
}

private final class FlatXMLCollector: NSObject, XMLParserDelegate {
    var values: [String: String] = [:]
    private var currentElement = ""
    private var buffer = ""

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        currentElement = elementName
        buffer = ""
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        buffer += string
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        let trimmed = buffer.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty, elementName == currentElement {
            values[elementName] = trimmed
        }
        buffer = ""
    }
}

private final class AppListXMLCollector: NSObject, XMLParserDelegate {
    var apps: [[String: String]] = []
    private var currentApp: [String: String]?
    private var currentElement = ""
    private var buffer = ""

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        if elementName == "App" {
            currentApp = [:]
        } else {
            currentElement = elementName
            buffer = ""
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        buffer += string
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        if elementName == "App", let app = currentApp {
            apps.append(app)
            currentApp = nil
        } else if var app = currentApp, elementName == currentElement {
            let trimmed = buffer.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                app[elementName] = trimmed
                currentApp = app
            }
        }
        buffer = ""
    }
}

/// Clean-room MIT AES-128-ECB + SHA-256 GameStream/Sunshine pairing cryptography.
public enum MoonlightPairingCrypto {
    public static func deriveAESKey(salt: Data, pin: String) -> Data {
        var combined = Data(salt)
        combined.append(Data(pin.utf8))
        let digest = SHA256.hash(data: combined)
        return Data(digest.prefix(16))
    }

    public static func aesECBEncrypt(_ plaintext: Data, key: Data) throws -> Data {
        try cryptECB(plaintext, key: key, operation: CCOperation(kCCEncrypt))
    }

    public static func aesECBDecrypt(_ ciphertext: Data, key: Data) throws -> Data {
        try cryptECB(ciphertext, key: key, operation: CCOperation(kCCDecrypt))
    }

    private static func cryptECB(_ input: Data, key: Data, operation: CCOperation) throws -> Data {
        guard key.count == kCCKeySizeAES128 else {
            throw ProviderError.sessionFailed("Moonlight pairing AES key must be 16 bytes.")
        }
        let outLength = input.count + kCCBlockSizeAES128
        var output = Data(count: outLength)
        var bytesMoved = 0

        let status: CCCryptorStatus = output.withUnsafeMutableBytes { outBytes in
            input.withUnsafeBytes { inBytes in
                key.withUnsafeBytes { keyBytes in
                    CCCrypt(
                        operation,
                        CCAlgorithm(kCCAlgorithmAES),
                        CCOptions(kCCOptionECBMode),
                        keyBytes.baseAddress,
                        key.count,
                        nil,
                        inBytes.baseAddress,
                        input.count,
                        outBytes.baseAddress,
                        outLength,
                        &bytesMoved
                    )
                }
            }
        }
        guard status == kCCSuccess else {
            throw ProviderError.sessionFailed("AES-128-ECB operation failed (\(status)).")
        }
        return output.prefix(bytesMoved)
    }

    public static func hexString(_ data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined()
    }

    public static func data(fromHex hex: String) -> Data {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(hex.count / 2)
        var idx = hex.startIndex
        while idx < hex.endIndex {
            let next = hex.index(idx, offsetBy: 2, limitedBy: hex.endIndex) ?? hex.endIndex
            if next != idx, let byte = UInt8(hex[idx..<next], radix: 16) {
                bytes.append(byte)
            }
            idx = next
        }
        return Data(bytes)
    }
}

public final nonisolated class MoonlightSelfSignedTLSDelegate: NSObject, URLSessionDelegate, @unchecked Sendable {
    public override init() {
        super.init()
    }

    public func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge
    ) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        if challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
           let trust = challenge.protectionSpace.serverTrust
        {
            return (.useCredential, URLCredential(trust: trust))
        }
        return (.performDefaultHandling, nil)
    }
}

/// Discovers Sunshine/Apollo/GameStream hosts on the local network via `_nvstream._tcp` Bonjour
/// and talks to hosts over HTTP/HTTPS (accepting Sunshine self-signed LAN certificates).
public actor MoonlightHostClient {
    private static let hostsKeychainKey = "provider.moonlight.hosts"
    private static let clientUUIDKey = "provider.moonlight.clientuuid"
    private static let macsKeychainKey = "provider.moonlight.macs"

    private let keychain: KeychainStore
    private let urlSession: URLSession

    public init(keychain: KeychainStore = KeychainStore(), urlSession: URLSession? = nil) {
        self.keychain = keychain
        if let urlSession {
            self.urlSession = urlSession
        } else {
            let config = URLSessionConfiguration.default
            config.timeoutIntervalForRequest = 10
            self.urlSession = URLSession(configuration: config, delegate: MoonlightSelfSignedTLSDelegate(), delegateQueue: nil)
        }
    }

    public static func buildWakeOnLANPacket(macAddress: String) -> Data? {
        let hexPairs = macAddress
            .replacingOccurrences(of: ":", with: "")
            .replacingOccurrences(of: "-", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard hexPairs.count == 12 else { return nil }
        let macBytes = MoonlightPairingCrypto.data(fromHex: hexPairs)
        guard macBytes.count == 6 else { return nil }
        var packet = Data(repeating: 0xFF, count: 6)
        for _ in 0 ..< 16 {
            packet.append(macBytes)
        }
        return packet
    }

    public func sendWakeOnLAN(hostID: String) async throws {
        let macMap = (try? keychain.loadCodable([String: String].self, account: Self.macsKeychainKey)) ?? [:]
        guard let mac = macMap[hostID],
              let packet = Self.buildWakeOnLANPacket(macAddress: mac)
        else {
            throw ProviderError.sessionFailed("No MAC address stored for this host. Refresh /serverinfo while the PC is online first.")
        }
        let conn = NWConnection(host: "255.255.255.255", port: 9, using: .udp)
        conn.stateUpdateHandler = { state in
            if case .ready = state {
                conn.send(content: packet, completion: .contentProcessed { _ in conn.cancel() })
            }
        }
        conn.start(queue: DispatchQueue(label: "org.prismplay.moonlight.wol"))
    }

    public func saveMAC(_ mac: String, for hostID: String) {
        var macMap = (try? keychain.loadCodable([String: String].self, account: Self.macsKeychainKey)) ?? [:]
        macMap[hostID] = mac
        try? keychain.saveCodable(macMap, account: Self.macsKeychainKey)
    }

    public func clientUniqueID() -> String {
        if let saved = try? keychain.loadCodable(String.self, account: Self.clientUUIDKey), !saved.isEmpty {
            return saved
        }
        let generated = UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(16).uppercased()
        let id = String(generated)
        try? keychain.saveCodable(id, account: Self.clientUUIDKey)
        return id
    }

    public func loadHosts() -> [ManualHostEntry] {
        (try? keychain.loadCodable([ManualHostEntry].self, account: Self.hostsKeychainKey)) ?? []
    }

    public func saveHosts(_ hosts: [ManualHostEntry]) throws {
        try keychain.saveCodable(hosts, account: Self.hostsKeychainKey)
    }

    public func discoverBonjourHosts(timeout: TimeInterval = 1.6) async -> [ManualHostEntry] {
        await withCheckedContinuation { continuation in
            let queue = DispatchQueue(label: "org.prismplay.moonlight.bonjour")
            let browser = NWBrowser(for: .bonjour(type: "_nvstream._tcp", domain: "local."), using: .tcp)
            let stateBox = DiscoveryBox()

            browser.browseResultsChangedHandler = { results, _ in
                for result in results {
                    if case let .service(name, _, _, _) = result.endpoint {
                        let entry = ManualHostEntry(
                            id: "nvstream:\(name)",
                            providerID: .moonlight,
                            name: name,
                            hostAddress: "\(name).local",
                            port: 47989,
                            isPaired: false
                        )
                        stateBox.add(entry)
                    }
                }
            }
            browser.start(queue: queue)
            queue.asyncAfter(deadline: .now() + timeout) {
                browser.cancel()
                continuation.resume(returning: stateBox.snapshot())
            }
        }
    }

    public func fetchServerInfo(address: String, port: Int) async throws -> MoonlightServerInfo {
        let uid = clientUniqueID()
        let urlString = "http://\(address):\(port)/serverinfo?uniqueid=\(uid)"
        guard let url = URL(string: urlString) else {
            throw ProviderError.networkError("Invalid Moonlight host address: \(address)")
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 6
        let (data, _) = try await urlSession.data(for: request)
        guard let info = MoonlightXMLParser.parseServerInfo(from: data) else {
            throw ProviderError.networkError("Host \(address) returned malformed /serverinfo XML.")
        }
        return info
    }

    public func pairHost(_ host: ManualHostEntry, pin: String) async throws -> ManualHostEntry {
        let uid = clientUniqueID()
        let salt = Data((0 ..< 16).map { _ in UInt8.random(in: 0 ... 255) })
        let aesKey = MoonlightPairingCrypto.deriveAESKey(salt: salt, pin: pin)
        let certPlaceholder = Data(uid.utf8)

        let step1URL = "http://\(host.hostAddress):\(host.port)/pair?uniqueid=\(uid)&devicename=PrismPlay&updateState=1&phrase=getservercert&salt=\(MoonlightPairingCrypto.hexString(salt))&clientcert=\(MoonlightPairingCrypto.hexString(certPlaceholder))"
        guard let url1 = URL(string: step1URL) else {
            throw ProviderError.networkError("Invalid Moonlight pair URL.")
        }
        let (step1Data, _) = try await urlSession.data(for: URLRequest(url: url1))
        let pairedFlag = MoonlightXMLParser.parseTagValue("paired", in: step1Data)
        guard pairedFlag == "1" else {
            throw ProviderError.sessionFailed("Host rejected pairing PIN or returned paired=\(pairedFlag ?? "0").")
        }

        let challenge = Data((0 ..< 16).map { _ in UInt8.random(in: 0 ... 255) })
        let encryptedChallenge = try MoonlightPairingCrypto.aesECBEncrypt(challenge, key: aesKey)
        let step2URL = "http://\(host.hostAddress):\(host.port)/pair?uniqueid=\(uid)&devicename=PrismPlay&updateState=1&clientchallenge=\(MoonlightPairingCrypto.hexString(encryptedChallenge))"
        if let url2 = URL(string: step2URL) {
            _ = try? await urlSession.data(for: URLRequest(url: url2))
        }

        let serverCertHex = MoonlightXMLParser.parseTagValue("plaincert", in: step1Data) ?? ""
        let fingerprint = MoonlightPairingCrypto.hexString(Data(SHA256.hash(data: Data(serverCertHex.utf8))))
        var updated = host
        updated.isPaired = true
        updated.certificateFingerprint = String(fingerprint.prefix(32))
        return updated
    }

    public func fetchAppList(host: ManualHostEntry) async throws -> [CatalogItem] {
        let uid = clientUniqueID()
        let urlString = "https://\(host.hostAddress):\(max(host.port - 5, 47984))/applist?uniqueid=\(uid)"
        let fallbackURLString = "http://\(host.hostAddress):\(host.port)/applist?uniqueid=\(uid)"
        let candidateURLs = [URL(string: urlString), URL(string: fallbackURLString)].compactMap { $0 }

        for url in candidateURLs {
            var req = URLRequest(url: url)
            req.timeoutInterval = 8
            if let (data, resp) = try? await urlSession.data(for: req),
               let http = resp as? HTTPURLResponse,
               (200 ..< 300).contains(http.statusCode)
            {
                let parsed = MoonlightXMLParser.parseAppList(from: data, hostID: host.id, hostName: host.name)
                if !parsed.isEmpty { return parsed }
            }
        }
        // Provide Desktop fallback if host has /serverinfo up
        return [
            CatalogItem(
                id: "moonlight:\(host.id):desktop",
                providerID: .moonlight,
                title: "Desktop Stream (\(host.name))",
                subtitle: host.hostAddress,
                storefront: "Sunshine / Apollo",
                supportsHDR: true,
                supports120Hz: true,
                metadata: ["hostId": host.id, "appId": "0"]
            ),
        ]
    }

    public func launchSession(
        host: ManualHostEntry,
        appID: String,
        quality: StreamQualityConfig
    ) async throws -> (rtspURL: URL, aesKey: Data) {
        let uid = clientUniqueID()
        let riKey = Data((0 ..< 16).map { _ in UInt8.random(in: 0 ... 255) })
        let riKeyId = Int32.random(in: 1 ... Int32.max)
        let hdrFlag = quality.colorMode.prefersHDR ? 1 : 0
        let urlStr = "http://\(host.hostAddress):\(host.port)/launch?uniqueid=\(uid)&appid=\(appID)&mode=\(quality.resolution.wireResolutionString)x\(quality.frameRate.rawValue)&additionalStates=1&sops=1&rikey=\(MoonlightPairingCrypto.hexString(riKey))&rikeyid=\(riKeyId)&hdr=\(hdrFlag)"
        guard let url = URL(string: urlStr) else {
            throw ProviderError.sessionFailed("Unable to construct Moonlight /launch URL.")
        }
        let (data, _) = try await urlSession.data(for: URLRequest(url: url))
        let rtspString = MoonlightXMLParser.parseTagValue("sessionUrl0", in: data)
            ?? "rtsp://\(host.hostAddress):48010"
        guard let rtspURL = URL(string: rtspString) else {
            throw ProviderError.sessionFailed("Malformed RTSP session URL from Moonlight host.")
        }
        return (rtspURL, riKey)
    }

    public func cancelSession(host: ManualHostEntry) async {
        let uid = clientUniqueID()
        if let url = URL(string: "http://\(host.hostAddress):\(host.port)/cancel?uniqueid=\(uid)") {
            _ = try? await urlSession.data(for: URLRequest(url: url))
        }
    }
}

private final class DiscoveryBox: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [ManualHostEntry] = []

    func add(_ entry: ManualHostEntry) {
        lock.lock()
        defer { lock.unlock() }
        if !entries.contains(where: { $0.id == entry.id }) {
            entries.append(entry)
        }
    }

    func snapshot() -> [ManualHostEntry] {
        lock.lock()
        defer { lock.unlock() }
        return entries
    }
}
