import CryptoKit
import Darwin
import Foundation
import Network
import PrismCore
import Synchronization

// MARK: - Account ID & Registered Console Model

/// 8-byte little-endian PSN Account ID used by Remote Play registration (`02-psn-account.md`).
public struct PSAccountID: Equatable, Hashable, Codable, Sendable {
    public static let size = 8
    public let rawValue: UInt64

    public init(userID: Int64) {
        self.rawValue = UInt64(bitPattern: userID)
    }

    public init(rawValue: UInt64) {
        self.rawValue = rawValue
    }

    public init?(base64: String) {
        guard let data = Data(base64Encoded: base64.trimmingCharacters(in: .whitespacesAndNewlines)),
              data.count == Self.size
        else { return nil }
        var val: UInt64 = 0
        for i in 0 ..< Self.size {
            val |= UInt64(data[i]) << (i * 8)
        }
        self.rawValue = val
    }

    /// Parses either a decimal PSN user/account ID string or an 8-byte Base64 account ID string.
    public init?(parsing text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let signed = Int64(trimmed) {
            self.init(userID: signed)
            return
        }
        if let unsigned = UInt64(trimmed) {
            self.init(rawValue: unsigned)
            return
        }
        self.init(base64: trimmed)
    }

    public var data: Data {
        var le = rawValue.littleEndian
        return withUnsafeBytes(of: &le) { Data($0) }
    }

    public var base64String: String {
        data.base64EncodedString()
    }
}

/// Persistent PS5 registration credentials saved per paired console (`04-registration.md`).
public struct PSRegisteredConsole: Codable, Equatable, Sendable {
    public static let registKeySize = 16
    public static let rpKeySize = 16
    public static let macAddressSize = 6

    public let registKey: Data
    public let rpKey: Data
    public let rpKeyType: Int
    public let macAddress: Data
    public let nickname: String?

    public init(
        registKey: Data,
        rpKey: Data,
        rpKeyType: Int,
        macAddress: Data,
        nickname: String?
    ) {
        self.registKey = registKey
        self.rpKey = rpKey
        self.rpKeyType = rpKeyType
        self.macAddress = macAddress
        self.nickname = nickname
    }

    /// Lowercase hex encoding of the ASCII `registKey` bytes up to the first NUL (`RP-Registkey` header).
    public var registKeyHeaderHex: String {
        let slice = registKey.prefix(while: { $0 != 0 })
        return slice.map { String(format: "%02x", $0) }.joined()
    }

    /// Wakeup credential integer string parsed from the ASCII hex `registKey`.
    public var wakeupCredentialString: String? {
        let slice = registKey.prefix(while: { $0 != 0 })
        guard let ascii = String(data: slice, encoding: .ascii),
              !ascii.isEmpty,
              let value = UInt64(ascii, radix: 16)
        else { return nil }
        return String(value)
    }
}

public enum PSRPHostErrorMapper {
    public static func message(forReasonCode code: UInt32?, operation: String) -> String {
        guard let code else {
            return "\(operation) was rejected by the PlayStation console."
        }
        switch code {
        case 0x8010_8b09:
            return "Pairing failed (0x80108b09): wrong 8-digit PIN or PIN expired. Open Settings > System > Remote Play > Link Device on your PS5 and try again."
        case 0x8010_8b02:
            return "Invalid PSN Account ID (0x80108b02). Sign in to PlayStation Network or enter the exact Base64/decimal PSN Account ID."
        case 0x8010_8b10:
            return "Remote Play is currently busy or resetting a previous session on your console (0x80108b10)."
        case 0x8010_8b15:
            return "Remote Play stopped responding on the console (0x80108b15)."
        case 0x8010_8b11:
            return "Remote Play protocol version mismatch (0x80108b11)."
        default:
            return String(format: "%@ failed (RP-Application-Reason: 0x%08X).", operation, code)
        }
    }
}

public struct PSSessionSecrets: Sendable {
    public static let handshakeKeySize = 16
    public static let deviceIDSize = 32
    private static let deviceIDPrefix: [UInt8] = [0x00, 0x18, 0x00, 0x00, 0x00, 0x07, 0x00, 0x40, 0x00, 0x80]

    public let handshakeKey: Data
    public let deviceID: Data

    public init(handshakeKey: Data, deviceID: Data) {
        self.handshakeKey = handshakeKey
        self.deviceID = deviceID
    }

    public static func generate() -> PSSessionSecrets {
        var did = [UInt8](repeating: 0, count: deviceIDSize)
        for i in 0 ..< deviceIDPrefix.count {
            did[i] = deviceIDPrefix[i]
        }
        var mid = [UInt8](repeating: 0, count: 16)
        _ = SecRandomCopyBytes(kSecRandomDefault, 16, &mid)
        for i in 0 ..< 16 {
            did[deviceIDPrefix.count + i] = mid[i]
        }
        var hk = [UInt8](repeating: 0, count: handshakeKeySize)
        _ = SecRandomCopyBytes(kSecRandomDefault, handshakeKeySize, &hk)
        return PSSessionSecrets(handshakeKey: Data(hk), deviceID: Data(did))
    }
}

public enum PSRPStreamingCodec: UInt32, Sendable {
    case avc = 1
    case hevc = 2
    case hevcHDR = 3
}

// MARK: - Raw HTTP over TCP (NWConnection)

public struct PSRPHTTPResponse: Sendable {
    public let statusCode: Int
    public let headers: [String: String]

    public func header(_ name: String) -> String? {
        headers[name.lowercased()]
    }

    public var applicationReason: UInt32? {
        guard let raw = header("RP-Application-Reason") else { return nil }
        let cleaned = raw.hasPrefix("0x") || raw.hasPrefix("0X") ? String(raw.dropFirst(2)) : raw
        return UInt32(cleaned, radix: 16)
    }

    public static func parseHeaderBlock(_ data: Data) throws -> PSRPHTTPResponse {
        guard let text = String(data: data, encoding: .ascii) else {
            throw ProviderError.sessionFailed("Malformed Remote Play HTTP response.")
        }
        let lines = text.components(separatedBy: "\r\n")
        guard let statusLine = lines.first else {
            throw ProviderError.sessionFailed("Empty Remote Play HTTP status line.")
        }
        let parts = statusLine.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
        guard parts.count >= 2,
              parts[0].hasPrefix("HTTP/"),
              let code = Int(parts[1])
        else {
            throw ProviderError.sessionFailed("Invalid Remote Play HTTP status line: \(statusLine)")
        }
        return PSRPHTTPResponse(statusCode: code, headers: parseHeaderLines(Array(lines.dropFirst())))
    }

    /// Splits a combined single-datagram HTTP response (headers + `\r\n\r\n` + body) from SCE RUDP.
    public static func splitCombinedResponse(_ data: Data) throws -> (response: PSRPHTTPResponse, body: Data) {
        let separator = Data([0x0D, 0x0A, 0x0D, 0x0A])
        guard let range = data.range(of: separator) else {
            throw ProviderError.sessionFailed("Malformed SCE RUDP HTTP response (missing header terminator).")
        }
        let headerData = data[..<range.lowerBound]
        let bodyData = Data(data[range.upperBound...])
        let parsed = try parseHeaderBlock(Data(headerData))
        return (parsed, bodyData)
    }

    public static func parseHeaderLines(_ lines: [String]) -> [String: String] {
        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            headers[key] = value
        }
        return headers
    }
}

/// Asynchronous buffered raw TCP stream preserving leftover bytes across HTTP and binary framing.
public final actor PSRawTCPStream {
    private let connection: NWConnection
    private let queue = DispatchQueue(label: "org.prismplay.playstation.tcp", qos: .userInitiated)
    private var buffer = Data()
    private var isEOF = false

    public init(host: String, port: Int) {
        self.connection = NWConnection(
            host: NWEndpoint.Host(host),
            port: NWEndpoint.Port(integerLiteral: UInt16(port)),
            using: .tcp
        )
    }

    public func connect(timeoutSeconds: TimeInterval = 5) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let settled = Mutex(false)
            let timeoutTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(timeoutSeconds))
                if settled.withLock({ let was = $0; $0 = true; return !was }) {
                    self?.connection.cancel()
                    continuation.resume(throwing: ProviderError.networkError("Timed out connecting to PlayStation console."))
                }
            }

            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if settled.withLock({ let was = $0; $0 = true; return !was }) {
                        timeoutTask.cancel()
                        continuation.resume()
                    }
                case let .failed(error):
                    if settled.withLock({ let was = $0; $0 = true; return !was }) {
                        timeoutTask.cancel()
                        continuation.resume(throwing: ProviderError.networkError("TCP connection failed: \(error.localizedDescription)"))
                    }
                case .cancelled:
                    if settled.withLock({ let was = $0; $0 = true; return !was }) {
                        timeoutTask.cancel()
                        continuation.resume(throwing: CancellationError())
                    }
                default:
                    break
                }
            }
            connection.start(queue: queue)
        }
    }

    public func close() {
        connection.cancel()
    }

    public func send(_ data: Data) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(content: data, completion: .contentProcessed { error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume()
                }
            })
        }
    }

    public func readHTTPResponse(timeoutSeconds: TimeInterval = 5) async throws -> PSRPHTTPResponse {
        let terminator = Data([0x0D, 0x0A, 0x0D, 0x0A])
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while true {
            if let range = buffer.range(of: terminator) {
                let headerData = Data(buffer[..<range.upperBound])
                buffer.removeSubrange(..<range.upperBound)
                return try PSRPHTTPResponse.parseHeaderBlock(headerData)
            }
            let remaining = deadline.timeIntervalSinceNow
            guard remaining > 0 else {
                throw ProviderError.networkError("Timed out waiting for console HTTP response.")
            }
            let chunk = try await readNextChunk(timeoutSeconds: remaining)
            guard !chunk.isEmpty else {
                throw ProviderError.networkError("Console closed TCP connection before HTTP headers completed.")
            }
            buffer.append(chunk)
        }
    }

    public func readExact(_ byteCount: Int, timeoutSeconds: TimeInterval = 5) async throws -> Data {
        guard byteCount > 0 else { return Data() }
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while buffer.count < byteCount {
            let remaining = deadline.timeIntervalSinceNow
            guard remaining > 0 else {
                throw ProviderError.networkError("Timed out reading \(byteCount) bytes from console.")
            }
            let chunk = try await readNextChunk(timeoutSeconds: remaining)
            guard !chunk.isEmpty else {
                throw ProviderError.networkError("Console closed connection unexpectedly.")
            }
            buffer.append(chunk)
        }
        let result = Data(buffer.prefix(byteCount))
        buffer.removeFirst(byteCount)
        return result
    }

    private func readNextChunk(timeoutSeconds: TimeInterval) async throws -> Data {
        if isEOF { return Data() }
        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data, Error>) in
            let settled = Mutex(false)
            let timeoutTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(timeoutSeconds))
                if settled.withLock({ let was = $0; $0 = true; return !was }) {
                    self?.connection.cancel()
                    continuation.resume(throwing: ProviderError.networkError("Console socket read timed out."))
                }
            }

            connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, complete, error in
                if settled.withLock({ let was = $0; $0 = true; return !was }) {
                    timeoutTask.cancel()
                    if let error {
                        continuation.resume(throwing: error)
                    } else {
                        if complete {
                            Task { await self?.markEOF() }
                        }
                        continuation.resume(returning: data ?? Data())
                    }
                }
            }
        }
    }

    private func markEOF() {
        isEOF = true
    }
}

// MARK: - PIN Registration Client (SRC3/RES3 + /sie/ps5/rp/sess/rgst)

public enum PSRegistrationClient {
    public static let defaultPort = 9295
    public static let clientTypeHex = "dabfa2ec873de5839bee8d3f4c0239c4282c07c25c6077a2931afcf0adc0d34f"
    private static let innerHeaderOffset = 0x1E0
    private static let key0OffsetPosition = 0x18D
    private static let aeropauseHighPosition = 0xC7
    private static let aeropauseLowPosition = 0x191

    public static func buildRegistrationPayload(
        tables: PSRpCryptTables = .default,
        ambassador: [UInt8],
        accountID: PSAccountID,
        pin: UInt32
    ) -> (payload: Data, cipher: PSRpCipher) {
        let innerString = "Client-Type: \(clientTypeHex)\r\nNp-AccountId: \(accountID.base64String)\r\n"
        let innerData = Data(innerString.utf8)

        var payload = [UInt8](repeating: 0x41, count: innerHeaderOffset + innerData.count)
        let key0Offset = Int(payload[key0OffsetPosition] & 0x1F)
        let key1Offset = Int(payload[0] >> 3)

        let cipher = PSRpCipher.forRegistration(tables: tables, ambassador: ambassador, keyOffset: key0Offset, pin: pin)
        let aeropause = PSRpCipher.aeropause(tables: tables, ambassador: ambassador, keyOffset: key1Offset)

        for i in 0 ..< 8 {
            payload[aeropauseHighPosition + i] = aeropause[8 + i]
            payload[aeropauseLowPosition + i] = aeropause[i]
        }

        let encryptedInner = cipher.encrypt(counter: 0, plaintext: innerData)
        for i in 0 ..< encryptedInner.count {
            payload[innerHeaderOffset + i] = encryptedInner[i]
        }
        return (Data(payload), cipher)
    }

    public static func buildPSNRegistrationPayload(
        tables: PSRpCryptTables = .default,
        data1: [UInt8],
        data2: [UInt8],
        customData1First16: [UInt8],
        accountID: PSAccountID,
        fillerByte: UInt8 = 0x41
    ) -> (payload: Data, cipher: PSRpCipher) {
        let innerString = "Client-Type: \(clientTypeHex)\r\nNp-AccountId: \(accountID.base64String)\r\n"
        let innerData = Data(innerString.utf8)

        var payload = [UInt8](repeating: fillerByte, count: innerHeaderOffset + innerData.count)
        let key0Offset = Int(payload[key0OffsetPosition] & 0x1F)
        let key1Offset = Int(payload[0] >> 3)

        let cipher = PSRpCipher.forPSNRegistration(
            tables: tables,
            data1: data1,
            data2: data2,
            customData1First16: customData1First16,
            keyOffset: key0Offset
        )
        let aeropause = PSRpCipher.psnAeropause(tables: tables, ambassador: data2, keyOffset: key1Offset)

        for i in 0 ..< 8 {
            payload[aeropauseHighPosition + i] = aeropause[8 + i]
            payload[aeropauseLowPosition + i] = aeropause[i]
        }

        let encryptedInner = cipher.encrypt(counter: 0, plaintext: innerData)
        for i in 0 ..< encryptedInner.count {
            payload[innerHeaderOffset + i] = encryptedInner[i]
        }
        return (Data(payload), cipher)
    }

    public static func buildPSNRegistrationRequest(
        tables: PSRpCryptTables = .default,
        hostHeader: String,
        data1: [UInt8],
        data2: [UInt8],
        customData1First16: [UInt8],
        accountID: PSAccountID
    ) -> (request: Data, cipher: PSRpCipher) {
        let (payload, cipher) = buildPSNRegistrationPayload(
            tables: tables,
            data1: data1,
            data2: data2,
            customData1First16: customData1First16,
            accountID: accountID
        )
        var req = buildRequestHead(payloadLength: payload.count, hostHeader: hostHeader)
        req.append(payload)
        return (req, cipher)
    }

    public static func buildRequestHead(payloadLength: Int, hostHeader: String = "10.0.2.15") -> Data {
        let head =
            "POST /sie/ps5/rp/sess/rgst HTTP/1.1\r\n HTTP/1.1\r\n"
            + "HOST: \(hostHeader)\r\n"
            + "User-Agent: remoteplay Windows\r\n"
            + "Connection: close\r\n"
            + "Content-Length: \(payloadLength)\r\n"
            + "RP-Version: 1.0\r\n"
            + "\r\n"
        return Data(head.asciiCStringOrUTF8)
    }

    public static func parseDecryptedResponse(_ decryptedBody: Data) throws -> PSRegisteredConsole {
        guard let text = String(data: decryptedBody, encoding: .ascii) else {
            throw ProviderError.sessionFailed("Unable to decode console registration response.")
        }
        let fields = PSRPHTTPResponse.parseHeaderLines(text.components(separatedBy: "\r\n"))
        guard let registKeyHex = fields["ps5-registkey"],
              let decodedRegistASCII = Data(hexString: registKeyHex),
              decodedRegistASCII.count <= PSRegisteredConsole.registKeySize,
              let rpKeyHex = fields["rp-key"],
              let rpKey = Data(hexString: rpKeyHex),
              rpKey.count == PSRegisteredConsole.rpKeySize,
              let macHex = fields["ps5-mac"],
              let mac = Data(hexString: macHex),
              mac.count == PSRegisteredConsole.macAddressSize
        else {
            throw ProviderError.sessionFailed("Console registration response is missing required keys.")
        }

        var paddedRegistKey = Data(repeating: 0, count: PSRegisteredConsole.registKeySize)
        paddedRegistKey.replaceSubrange(0 ..< decodedRegistASCII.count, with: decodedRegistASCII)

        let keyType = fields["rp-keytype"].flatMap(Int.init) ?? 0
        return PSRegisteredConsole(
            registKey: paddedRegistKey,
            rpKey: rpKey,
            rpKeyType: keyType,
            macAddress: mac,
            nickname: fields["ps5-nickname"]
        )
    }

    /// Searches with UDP `SRC3\0` on port 9295, then POSTs the encrypted registration payload over TCP.
    public static func register(
        address: String,
        port: Int = defaultPort,
        accountID: PSAccountID,
        pinString: String
    ) async throws -> PSRegisteredConsole {
        guard pinString.count == 8, let pin = UInt32(pinString) else {
            throw ProviderError.sessionFailed("PlayStation 5 pairing requires an 8-digit numeric PIN.")
        }

        let resolvedAddress = await searchRegistrationResponder(targetAddress: address, port: port)
        try? await Task.sleep(for: .milliseconds(100))

        var ambassador = [UInt8](repeating: 0, count: PSRpCipher.keySize)
        _ = SecRandomCopyBytes(kSecRandomDefault, PSRpCipher.keySize, &ambassador)
        let (payload, cipher) = buildRegistrationPayload(ambassador: ambassador, accountID: accountID, pin: pin)
        let head = buildRequestHead(payloadLength: payload.count)

        let stream = PSRawTCPStream(host: resolvedAddress, port: port)
        try await stream.connect(timeoutSeconds: 4)
        defer { Task { await stream.close() } }

        var fullReq = head
        fullReq.append(payload)
        try await stream.send(fullReq)

        let response = try await stream.readHTTPResponse(timeoutSeconds: 4)
        guard response.statusCode == 200 else {
            throw ProviderError.sessionFailed(PSRPHostErrorMapper.message(forReasonCode: response.applicationReason, operation: "Registration"))
        }
        guard let lenStr = response.header("Content-Length"),
              let contentLength = Int(lenStr),
              contentLength > 0
        else {
            throw ProviderError.sessionFailed("Registration response missing Content-Length.")
        }

        let encryptedBody = try await stream.readExact(contentLength, timeoutSeconds: 4)
        let decryptedBody = cipher.decrypt(counter: 0, ciphertext: encryptedBody)
        return try parseDecryptedResponse(decryptedBody)
    }

    private static func searchRegistrationResponder(targetAddress: String, port: Int) async -> String {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let fd = socket(AF_INET, SOCK_DGRAM, 0)
                guard fd >= 0 else {
                    continuation.resume(returning: targetAddress)
                    return
                }
                defer { close(fd) }

                var broadcastEnable: Int32 = 1
                setsockopt(fd, SOL_SOCKET, SO_BROADCAST, &broadcastEnable, socklen_t(MemoryLayout<Int32>.size))

                let probe = Data("SRC3\0".utf8)
                let destinations = [targetAddress, "255.255.255.255"]
                for dest in destinations {
                    var addr = sockaddr_in()
                    addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
                    addr.sin_family = sa_family_t(AF_INET)
                    addr.sin_port = UInt16(port).bigEndian
                    if inet_pton(AF_INET, dest, &addr.sin_addr) == 1 {
                        probe.withUnsafeBytes { raw in
                            guard let base = raw.baseAddress else { return }
                            withUnsafePointer(to: &addr) {
                                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                                    _ = sendto(fd, base, raw.count, 0, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
                                }
                            }
                        }
                    }
                }

                let deadline = Date().addingTimeInterval(2.5)
                var recvBuf = [UInt8](repeating: 0, count: 512)
                while Date() < deadline {
                    let remainingMs = max(1, Int32(deadline.timeIntervalSinceNow * 1000))
                    var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                    guard poll(&pfd, 1, remainingMs) > 0, (pfd.revents & Int16(POLLIN)) != 0 else { break }

                    var senderAddr = sockaddr_in()
                    var senderLen = socklen_t(MemoryLayout<sockaddr_in>.size)
                    let n = withUnsafeMutablePointer(to: &senderAddr) {
                        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                            recvfrom(fd, &recvBuf, recvBuf.count, 0, sa, &senderLen)
                        }
                    }
                    if n >= 4 && recvBuf[0] == 0x52 && recvBuf[1] == 0x45 && recvBuf[2] == 0x53 && recvBuf[3] == 0x33 { // "RES3"
                        var ipBuf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                        var addrCopy = senderAddr.sin_addr
                        if inet_ntop(AF_INET, &addrCopy, &ipBuf, socklen_t(INET_ADDRSTRLEN)) != nil {
                            let ip = ipBuf.withUnsafeBytes { String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self) }
                            continuation.resume(returning: ip)
                            return
                        }
                    }
                }
                continuation.resume(returning: targetAddress)
            }
        }
    }
}

// MARK: - Session Request (/sie/ps5/rp/sess/init)

public enum PSSessionRequestClient {
    public static func buildRequest(
        host: String,
        port: Int = 9295,
        registeredConsole: PSRegisteredConsole
    ) -> Data {
        let req =
            "GET /sie/ps5/rp/sess/init HTTP/1.1\r\n"
            + "Host: \(host):\(port)\r\n"
            + "User-Agent: remoteplay Windows\r\n"
            + "Connection: close\r\n"
            + "Content-Length: 0\r\n"
            + "RP-Registkey: \(registeredConsole.registKeyHeaderHex)\r\n"
            + "Rp-Version: 1.0\r\n"
            + "\r\n"
        return Data(req.asciiCStringOrUTF8)
    }

    public static func parseNonceResponse(_ resp: PSRPHTTPResponse) throws -> [UInt8] {
        guard let nonceB64 = resp.header("RP-Nonce"),
              let nonceData = Data(base64Encoded: nonceB64),
              nonceData.count == PSRpCipher.keySize
        else {
            throw ProviderError.sessionFailed("Console session response is missing a valid RP-Nonce.")
        }
        return [UInt8](nonceData)
    }

    public static func requestNonce(
        host: String,
        port: Int = 9295,
        registeredConsole: PSRegisteredConsole
    ) async throws -> [UInt8] {
        let requestData = buildRequest(host: host, port: port, registeredConsole: registeredConsole)
        for attempt in 0 ..< 10 {
            let stream = PSRawTCPStream(host: host, port: port)
            try await stream.connect(timeoutSeconds: 5)
            do {
                try await stream.send(requestData)
                let resp = try await stream.readHTTPResponse(timeoutSeconds: 5)
                await stream.close()

                if resp.statusCode == 200 {
                    return try parseNonceResponse(resp)
                }

                if resp.applicationReason == 0x8010_8b10 && attempt < 9 {
                    try await Task.sleep(for: .seconds(1))
                    continue
                }
                throw ProviderError.sessionFailed(PSRPHostErrorMapper.message(forReasonCode: resp.applicationReason, operation: "Session init"))
            } catch {
                await stream.close()
                throw error
            }
        }
        throw ProviderError.sessionFailed("Timed out waiting for Remote Play availability on console.")
    }
}

// MARK: - Ctrl Channel (/sie/ps5/rp/sess/ctrl)

public final class PSCtrlChannel: @unchecked Sendable {
    public enum MessageType: UInt16 {
        case displayA = 0x0001
        case loginPinRequest = 0x0004
        case loginResult = 0x0005
        case switchToStreamRequest = 0x000D
        case dualSenseConnect = 0x0011
        case enableDualSenseFeatures = 0x0013
        case goHome = 0x0014
        case displayB = 0x0016
        case sessionId = 0x0033
        case switchToStreamConnection = 0x0034
        case goToRest = 0x0050
        case heartbeatRequest = 0x00FE
        case heartbeatReply = 0x01FE
        case displayDevices = 0x0910
        case loginPinReply = 0x8004
    }

    private let stream: PSRawTCPStream
    private let cipher: PSRpCipher
    private let lock = Mutex<(localCounter: UInt64, remoteCounter: UInt64)>((0, 0))
    private var readTask: Task<Void, Never>?

    public private(set) var serverType: Int?

    private init(stream: PSRawTCPStream, cipher: PSRpCipher, initialLocalCounter: UInt64, initialRemoteCounter: UInt64, serverType: Int?) {
        self.stream = stream
        self.cipher = cipher
        self.serverType = serverType
        self.lock.withLock {
            $0.localCounter = initialLocalCounter
            $0.remoteCounter = initialRemoteCounter
        }
    }

    public static func buildRequest(
        host: String,
        port: Int = 9295,
        registeredConsole: PSRegisteredConsole,
        cipher: PSRpCipher,
        secrets: PSSessionSecrets,
        codec: PSRPStreamingCodec
    ) -> Data {
        var auth = Data(repeating: 0, count: PSRpCipher.keySize)
        let copyLen = min(registeredConsole.registKey.count, PSRpCipher.keySize)
        auth.replaceSubrange(0 ..< copyLen, with: registeredConsole.registKey.prefix(copyLen))

        let osType = Data("Win10.0.0\0".utf8)
        let zeroBitrate = Data(repeating: 0, count: 4)
        var stRaw = codec.rawValue.littleEndian
        let streamingType = withUnsafeBytes(of: &stRaw) { Data($0) }

        func encB64(_ counter: UInt64, _ data: Data) -> String {
            cipher.encrypt(counter: counter, plaintext: data).base64EncodedString()
        }

        let req =
            "GET /sie/ps5/rp/sess/ctrl HTTP/1.1\r\n"
            + "Host: \(host):\(port)\r\n"
            + "User-Agent: remoteplay Windows\r\n"
            + "Connection: keep-alive\r\n"
            + "Content-Length: 0\r\n"
            + "RP-Auth: \(encB64(0, auth))\r\n"
            + "RP-Version: 1.0\r\n"
            + "RP-Did: \(encB64(1, secrets.deviceID))\r\n"
            + "RP-ControllerType: 3\r\n"
            + "RP-ClientType: 11\r\n"
            + "RP-OSType: \(encB64(2, osType))\r\n"
            + "RP-ConPath: 1\r\n"
            + "RP-PadProcNo: 3\r\n"
            + "RP-StartBitrate: \(encB64(3, zeroBitrate))\r\n"
            + "RP-StreamingType: \(encB64(4, streamingType))\r\n"
            + "\r\n"
        return Data(req.asciiCStringOrUTF8)
    }

    public static func parseSessionId(_ payload: Data) -> String? {
        guard payload.count >= 2, payload[0] == 0x4A else { return nil }
        let slice = payload.dropFirst()
        guard (24 ... 78).contains(slice.count),
              slice.allSatisfy({ b in
                  (b >= 0x30 && b <= 0x39) || (b >= 0x41 && b <= 0x5A) || (b >= 0x61 && b <= 0x7A)
              })
        else { return nil }
        return String(data: slice, encoding: .ascii)
    }

    public static func connect(
        host: String,
        port: Int = 9295,
        registeredConsole: PSRegisteredConsole,
        cipher: PSRpCipher,
        secrets: PSSessionSecrets,
        codec: PSRPStreamingCodec
    ) async throws -> PSCtrlChannel {
        let request = buildRequest(
            host: host,
            port: port,
            registeredConsole: registeredConsole,
            cipher: cipher,
            secrets: secrets,
            codec: codec
        )

        var lastError: Error?
        for _ in 0 ..< 2 {
            let tcp = PSRawTCPStream(host: host, port: port)
            do {
                try await tcp.connect(timeoutSeconds: 5)
                try await tcp.send(request)
                let response = try await tcp.readHTTPResponse(timeoutSeconds: 5)
                guard response.statusCode == 200 else {
                    await tcp.close()
                    throw ProviderError.sessionFailed(PSRPHostErrorMapper.message(forReasonCode: response.applicationReason, operation: "Ctrl channel"))
                }
                var remoteCounter: UInt64 = 0
                var serverType: Int?
                if let srvB64 = response.header("RP-Server-Type"),
                   let encSrv = Data(base64Encoded: srvB64)
                {
                    let dec = cipher.decrypt(counter: remoteCounter, ciphertext: encSrv)
                    remoteCounter += 1
                    serverType = dec.first.map(Int.init)
                }
                return PSCtrlChannel(
                    stream: tcp,
                    cipher: cipher,
                    initialLocalCounter: 5,
                    initialRemoteCounter: remoteCounter,
                    serverType: serverType
                )
            } catch {
                await tcp.close()
                lastError = error
            }
        }
        throw lastError ?? ProviderError.networkError("Unable to open PS5 ctrl channel.")
    }

    public func waitForSessionId(timeoutSeconds: TimeInterval = 10) async throws -> String {
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while Date() < deadline {
            do {
                let header = try await stream.readExact(8, timeoutSeconds: min(5, max(0.5, deadline.timeIntervalSinceNow)))
                let payloadSize = header.readUInt32BE(at: 0)
                let msgType = header.readUInt16BE(at: 4)
                guard payloadSize <= 64 * 1024 else {
                    throw ProviderError.sessionFailed("Invalid PS5 ctrl frame size \(payloadSize).")
                }
                let rawPayload = payloadSize > 0 ? try await stream.readExact(Int(payloadSize), timeoutSeconds: 5) : Data()
                let payload: Data = if rawPayload.isEmpty {
                    Data()
                } else {
                    cipher.decrypt(counter: nextRemoteCounter(), ciphertext: rawPayload)
                }

                if msgType == MessageType.heartbeatRequest.rawValue {
                    try await sendMessage(type: .heartbeatReply, payload: Data())
                    continue
                }
                if msgType == MessageType.loginPinRequest.rawValue {
                    throw ProviderError.sessionFailed("Console requested a 4-digit console login passcode on PSN account sign-in.")
                }
                if msgType == MessageType.sessionId.rawValue,
                   let sid = Self.parseSessionId(payload)
                {
                    startBackgroundLoop()
                    return sid
                }
            } catch let error as ProviderError {
                throw error
            } catch {
                break
            }
        }
        startBackgroundLoop()
        return Self.fallbackSessionId()
    }

    public func enableFeatures(dualSense: Bool) async throws {
        if dualSense {
            try await sendMessage(type: .enableDualSenseFeatures, payload: Data([0x00, 0x40, 0x00]))
            try await sendMessage(
                type: .dualSenseConnect,
                payload: Data([0xA0, 0xAB, 0x51, 0xBD, 0xD1, 0x7E, 0x00, 0x00, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x00, 0x00, 0x00])
            )
        }
        try await sendMessage(type: .displayDevices, payload: Data(repeating: 0, count: 4))
    }

    public func sendMessage(type: MessageType, payload: Data) async throws {
        var frame = Data(capacity: 8 + payload.count)
        frame.appendUInt32BE(UInt32(payload.count))
        frame.appendUInt16BE(type.rawValue)
        frame.appendUInt16BE(0)
        if !payload.isEmpty {
            let ctr = nextLocalCounter()
            frame.append(cipher.encrypt(counter: ctr, plaintext: payload))
        }
        try await stream.send(frame)
    }

    public func sendStandby() async {
        try? await sendMessage(type: .goToRest, payload: Data())
    }

    public func close() async {
        readTask?.cancel()
        readTask = nil
        await stream.close()
    }

    private func startBackgroundLoop() {
        readTask?.cancel()
        readTask = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled {
                do {
                    let header = try await stream.readExact(8, timeoutSeconds: 30)
                    let payloadSize = header.readUInt32BE(at: 0)
                    let msgType = header.readUInt16BE(at: 4)
                    guard payloadSize <= 64 * 1024 else { break }
                    let rawPayload = payloadSize > 0 ? try await stream.readExact(Int(payloadSize), timeoutSeconds: 5) : Data()
                    if !rawPayload.isEmpty {
                        _ = cipher.decrypt(counter: nextRemoteCounter(), ciphertext: rawPayload)
                    }
                    if msgType == MessageType.heartbeatRequest.rawValue {
                        try? await sendMessage(type: .heartbeatReply, payload: Data())
                    }
                } catch {
                    break
                }
            }
        }
    }

    private func nextLocalCounter() -> UInt64 {
        lock.withLock {
            let v = $0.localCounter
            $0.localCounter += 1
            return v
        }
    }

    private func nextRemoteCounter() -> UInt64 {
        lock.withLock {
            let v = $0.remoteCounter
            $0.remoteCounter += 1
            return v
        }
    }

    public static func fallbackSessionId() -> String {
        let secs = Int(Date().timeIntervalSince1970)
        var bytes = [UInt8](repeating: 0, count: 48)
        _ = SecRandomCopyBytes(kSecRandomDefault, 48, &bytes)
        let allowed = Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "A")
            .replacingOccurrences(of: "/", with: "B")
            .replacingOccurrences(of: "=", with: "")
        return "\(secs)\(allowed)"
    }
}

// MARK: - Small Data Helpers

extension Data {
    init?(hexString: String) {
        let clean = hexString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard clean.count % 2 == 0 else { return nil }
        var bytes = [UInt8]()
        bytes.reserveCapacity(clean.count / 2)
        var idx = clean.startIndex
        while idx < clean.endIndex {
            let next = clean.index(idx, offsetBy: 2)
            guard let byte = UInt8(clean[idx ..< next], radix: 16) else { return nil }
            bytes.append(byte)
            idx = next
        }
        self.init(bytes)
    }

    func readUInt16BE(at offset: Int) -> UInt16 {
        precondition(offset + 2 <= count)
        return (UInt16(self[startIndex + offset]) << 8) | UInt16(self[startIndex + offset + 1])
    }

    func readUInt32BE(at offset: Int) -> UInt32 {
        precondition(offset + 4 <= count)
        return (UInt32(self[startIndex + offset]) << 24)
            | (UInt32(self[startIndex + offset + 1]) << 16)
            | (UInt32(self[startIndex + offset + 2]) << 8)
            | UInt32(self[startIndex + offset + 3])
    }

    mutating func appendUInt16BE(_ value: UInt16) {
        var be = value.bigEndian
        Swift.withUnsafeBytes(of: &be) { append(contentsOf: $0) }
    }

    mutating func appendUInt32BE(_ value: UInt32) {
        var be = value.bigEndian
        Swift.withUnsafeBytes(of: &be) { append(contentsOf: $0) }
    }
}

private extension String {
    var asciiCStringOrUTF8: [UInt8] {
        Array(utf8)
    }
}
