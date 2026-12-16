import Foundation
import PrismCore
import Synchronization
import os.log

private let psnSessLog = Logger(subsystem: "org.prismplay.app", category: "PSNSession")

// MARK: - Session Message Models & Console JSON Quirk Handling

public struct PSSessionCandidate: Sendable, Equatable {
    public let type: String
    public let addr: String
    public let mappedAddr: String
    public let port: Int
    public let mappedPort: Int

    public init(type: String, addr: String, mappedAddr: String = "0.0.0.0", port: Int, mappedPort: Int = 0) {
        self.type = type
        self.addr = addr
        self.mappedAddr = mappedAddr
        self.port = port
        self.mappedPort = mappedPort
    }

    public func toDictionary() -> [String: Any] {
        [
            "type": type,
            "addr": addr,
            "mappedAddr": mappedAddr,
            "port": port,
            "mappedPort": mappedPort,
        ]
    }
}

public struct PSSessionPeerAddr: Sendable, Equatable {
    public let accountId: String?
    public let platform: String?

    public init(accountId: String? = nil, platform: String? = nil) {
        self.accountId = accountId
        self.platform = platform
    }
}

public struct PSSessionConnRequest: Sendable, Equatable {
    public let sid: Int
    public let peerSid: Int
    public let skey: String
    public let natType: Int
    public let candidate: [PSSessionCandidate]
    public let defaultRouteMacAddr: String
    public let localPeerAddr: PSSessionPeerAddr
    public let localHashedId: String

    public init(
        sid: Int = 0,
        peerSid: Int = 0,
        skey: String = Data(repeating: 0, count: 16).base64EncodedString(),
        natType: Int = 0,
        candidate: [PSSessionCandidate] = [],
        defaultRouteMacAddr: String = "",
        localPeerAddr: PSSessionPeerAddr = PSSessionPeerAddr(),
        localHashedId: String = ""
    ) {
        self.sid = sid
        self.peerSid = peerSid
        self.skey = skey
        self.natType = natType
        self.candidate = candidate
        self.defaultRouteMacAddr = defaultRouteMacAddr
        self.localPeerAddr = localPeerAddr
        self.localHashedId = localHashedId
    }
}

public struct PSSessionMessageBody: Sendable, Equatable {
    public let action: String
    public let reqId: Int
    public let error: Int
    public let connRequest: PSSessionConnRequest?

    public init(action: String, reqId: Int, error: Int = 0, connRequest: PSSessionConnRequest? = nil) {
        self.action = action
        self.reqId = reqId
        self.error = error
        self.connRequest = connRequest
    }

    /// Replaces invalid console JSON like `"localPeerAddr":,` with `"localPeerAddr":{},`.
    public static func sanitizeConsoleJSON(_ raw: String) -> String {
        raw.replacingOccurrences(
            of: #""localPeerAddr"\s*:\s*,"#,
            with: #""localPeerAddr":{},"#,
            options: .regularExpression
        )
        .replacingOccurrences(
            of: #""localPeerAddr"\s*:\s*\}"#,
            with: #""localPeerAddr":{}}"#,
            options: .regularExpression
        )
    }

    public static func parse(from rawBody: String) throws -> PSSessionMessageBody {
        let cleaned = sanitizeConsoleJSON(rawBody.trimmingCharacters(in: .whitespacesAndNewlines))
        guard let data = cleaned.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let action = json["action"] as? String
        else {
            throw ProviderError.sessionFailed("Malformed PSN session message: \(rawBody.prefix(160))")
        }
        let reqId = (json["reqId"] as? Int) ?? (json["reqId"] as? NSNumber)?.intValue ?? 0
        let err = (json["error"] as? Int) ?? (json["error"] as? NSNumber)?.intValue ?? 0

        var parsedReq: PSSessionConnRequest?
        if let cr = json["connRequest"] as? [String: Any], !cr.isEmpty {
            let sid = (cr["sid"] as? Int) ?? (cr["sid"] as? NSNumber)?.intValue ?? 0
            let peerSid = (cr["peerSid"] as? Int) ?? (cr["peerSid"] as? NSNumber)?.intValue ?? 0
            let skey = (cr["skey"] as? String) ?? ""
            let natType = (cr["natType"] as? Int) ?? (cr["natType"] as? NSNumber)?.intValue ?? 0
            let mac = (cr["defaultRouteMacAddr"] as? String) ?? ""
            let hashedId = (cr["localHashedId"] as? String) ?? ""

            var peerAddr = PSSessionPeerAddr()
            if let lpa = cr["localPeerAddr"] as? [String: Any] {
                let acc: String? = (lpa["accountId"] as? String) ?? (lpa["accountId"] as? NSNumber)?.stringValue
                let plat = lpa["platform"] as? String
                peerAddr = PSSessionPeerAddr(accountId: acc, platform: plat)
            }

            var candidates: [PSSessionCandidate] = []
            if let rawCands = cr["candidate"] as? [[String: Any]] {
                for item in rawCands {
                    guard let type = item["type"] as? String,
                          let addr = item["addr"] as? String
                    else { continue }
                    let port = (item["port"] as? Int) ?? (item["port"] as? NSNumber)?.intValue ?? 0
                    let mappedAddr = (item["mappedAddr"] as? String) ?? "0.0.0.0"
                    let mappedPort = (item["mappedPort"] as? Int) ?? (item["mappedPort"] as? NSNumber)?.intValue ?? 0
                    candidates.append(
                        PSSessionCandidate(type: type, addr: addr, mappedAddr: mappedAddr, port: port, mappedPort: mappedPort)
                    )
                }
            }

            parsedReq = PSSessionConnRequest(
                sid: sid,
                peerSid: peerSid,
                skey: skey,
                natType: natType,
                candidate: candidates,
                defaultRouteMacAddr: mac,
                localPeerAddr: peerAddr,
                localHashedId: hashedId
            )
        }

        return PSSessionMessageBody(action: action, reqId: reqId, error: err, connRequest: parsedReq)
    }

    /// Encodes with deterministic field ordering matching PlayStation Remote Play peers.
    public func encodeJSONString() -> String {
        let crJSON: String
        if let cr = connRequest {
            let candParts = cr.candidate.map { cand -> String in
                "{\"type\":\"\(Self.escape(cand.type))\",\"addr\":\"\(Self.escape(cand.addr))\",\"mappedAddr\":\"\(Self.escape(cand.mappedAddr))\",\"port\":\(cand.port),\"mappedPort\":\(cand.mappedPort)}"
            }.joined(separator: ",")

            var peerParts: [String] = []
            if let acc = cr.localPeerAddr.accountId {
                peerParts.append("\"accountId\":\"\(Self.escape(acc))\"")
            }
            if let plat = cr.localPeerAddr.platform {
                peerParts.append("\"platform\":\"\(Self.escape(plat))\"")
            }
            let peerJSON = "{\(peerParts.joined(separator: ","))}"

            crJSON = "{\"sid\":\(cr.sid),\"peerSid\":\(cr.peerSid),\"skey\":\"\(Self.escape(cr.skey))\",\"natType\":\(cr.natType),\"candidate\":[\(candParts)],\"defaultRouteMacAddr\":\"\(Self.escape(cr.defaultRouteMacAddr))\",\"localPeerAddr\":\(peerJSON),\"localHashedId\":\"\(Self.escape(cr.localHashedId))\"}"
        } else {
            crJSON = "{}"
        }
        return "{\"action\":\"\(Self.escape(action))\",\"reqId\":\(reqId),\"error\":\(error),\"connRequest\":\(crJSON)}"
    }

    private static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }

    /// Decodes double-Base64 `customData1` and returns the first 16 bytes.
    public static func decodeCustomData1(_ raw: String) throws -> [UInt8] {
        guard let first = Data(base64Encoded: raw.trimmingCharacters(in: .whitespacesAndNewlines)),
              let secondStr = String(data: first, encoding: .utf8),
              let decoded = Data(base64Encoded: secondStr.trimmingCharacters(in: .whitespacesAndNewlines)),
              decoded.count >= 16
        else {
            throw ProviderError.sessionFailed("Console published invalid customData1 key material.")
        }
        return Array(decoded.prefix(16))
    }
}

// MARK: - PSN Push Notification WebSocket Channel

public struct PSNPushNotification: Sendable {
    public let dataType: String
    public let sessionId: String?
    public let deviceUniqueIds: [String]
    public let customData1: String?
    public let sessionMessagePayload: String?
    public let onlineId: String?

    public static func parse(from data: Data) -> PSNPushNotification? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let dataType = root["dataType"] as? String
        else { return nil }

        let toDict = root["to"] as? [String: Any]
        let onlineId = toDict?["onlineId"] as? String
        let body = root["body"] as? [String: Any]
        let bodyData = body?["data"] as? [String: Any]
        let sessionId = (bodyData?["sessionId"] as? String) ?? (body?["sessionId"] as? String)
        let customData1 = bodyData?["customData1"] as? String

        var duids: [String] = []
        if let members = bodyData?["members"] as? [[String: Any]] {
            for m in members {
                if let d = m["deviceUniqueId"] as? String, !d.isEmpty {
                    duids.append(d)
                }
            }
        }
        let sessionMsg = bodyData?["sessionMessage"] as? [String: Any]
        let payload = sessionMsg?["payload"] as? String

        return PSNPushNotification(
            dataType: dataType,
            sessionId: sessionId,
            deviceUniqueIds: duids,
            customData1: customData1,
            sessionMessagePayload: payload,
            onlineId: onlineId
        )
    }
}

public final class PSNPushChannel: @unchecked Sendable {
    private static let serverAddrURL = URL(
        string: "https://mobile-pushcl.np.communication.playstation.net/np/serveraddr?version=2.1&fields=keepAliveStatus&keepAliveStatusType=3"
    )!

    private let urlSession: URLSession
    private let lock = Mutex<URLSessionWebSocketTask?>(nil)
    private let pingTaskLock = Mutex<Task<Void, Never>?>(nil)
    private let receiveTaskLock = Mutex<Task<Void, Never>?>(nil)
    private let closed = Mutex(false)

    public init(urlSession: URLSession = .shared) {
        self.urlSession = urlSession
    }

    public func connect(
        accessToken: String,
        onNotification: @escaping @Sendable (PSNPushNotification) -> Void,
        onClose: @escaping @Sendable (Error?) -> Void
    ) async throws {
        var addrReq = URLRequest(url: Self.serverAddrURL)
        addrReq.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        addrReq.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, resp) = try await urlSession.data(for: addrReq)
        guard let http = resp as? HTTPURLResponse, (200 ..< 300).contains(http.statusCode),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let fqdn = json["fqdn"] as? String, !fqdn.isEmpty,
              let wsURL = URL(string: "wss://\(fqdn)/np/pushNotification")
        else {
            throw ProviderError.sessionFailed("Unable to locate PlayStation push notification server.")
        }

        var wsReq = URLRequest(url: wsURL)
        wsReq.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        wsReq.setValue("np-pushpacket", forHTTPHeaderField: "Sec-WebSocket-Protocol")
        wsReq.setValue("WebSocket++/0.8.2", forHTTPHeaderField: "User-Agent")
        wsReq.setValue("REMOTE_PLAY", forHTTPHeaderField: "X-PSN-APP-TYPE")
        wsReq.setValue("RemotePlay/1.0", forHTTPHeaderField: "X-PSN-APP-VER")
        wsReq.setValue("3", forHTTPHeaderField: "X-PSN-KEEP-ALIVE-STATUS-TYPE")
        wsReq.setValue("Windows/10.0", forHTTPHeaderField: "X-PSN-OS-VER")
        wsReq.setValue("2.1", forHTTPHeaderField: "X-PSN-PROTOCOL-VERSION")
        wsReq.setValue("false", forHTTPHeaderField: "X-PSN-RECONNECTION")

        let wsTask = urlSession.webSocketTask(with: wsReq)
        lock.withLock { $0 = wsTask }
        wsTask.resume()

        // Send initial ping to confirm WebSocket handshake completes cleanly before creating the PSN session.
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            wsTask.sendPing { error in
                if let error { cont.resume(throwing: error) }
                else { cont.resume() }
            }
        }

        let pinger = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                guard let self, !self.closed.withLock({ $0 }),
                      let current = self.lock.withLock({ $0 })
                else { return }
                current.sendPing { _ in }
            }
        }
        pingTaskLock.withLock { $0 = pinger }

        let receiver = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, !self.closed.withLock({ $0 }),
                      let current = self.lock.withLock({ $0 })
                else { return }
                do {
                    let message = try await current.receive()
                    let payload: Data?
                    switch message {
                    case let .data(d): payload = d
                    case let .string(s): payload = s.data(using: .utf8)
                    @unknown default: payload = nil
                    }
                    if let payload, let note = PSNPushNotification.parse(from: payload) {
                        onNotification(note)
                    }
                } catch {
                    let wasClosed = self.closed.withLock { $0 }
                    if !wasClosed {
                        onClose(error)
                    }
                    return
                }
            }
        }
        receiveTaskLock.withLock { $0 = receiver }
    }

    public func close() {
        closed.withLock { $0 = true }
        pingTaskLock.withLock { $0?.cancel(); $0 = nil }
        receiveTaskLock.withLock { $0?.cancel(); $0 = nil }
        let ws = lock.withLock { let t = $0; $0 = nil; return t }
        ws?.cancel(with: .normalClosure, reason: nil)
    }
}

// MARK: - PSN Remote Play Signaling Session

public actor PSNRemotePlaySession {
    public struct StartedSession: Sendable {
        public let sessionId: String
        public let numericAccountId: String
        public let data1: [UInt8]
        public let data2: [UInt8]
        public let customData1First16: [UInt8]
    }

    private let accessTokenProvider: @Sendable () async throws -> String
    private let consoleDuid: String
    private let urlSession: URLSession

    private var pushChannel: PSNPushChannel?
    private var sessionId: String?
    private var numericAccountId: String?
    private var sessionCreated = false
    private var selfMemberJoined = false
    private var consoleJoined = false
    private var consoleDeleted = false
    private var customData1First16: [UInt8]?
    private var data1: [UInt8] = []
    private var data2: [UInt8] = []

    private enum WaitCondition: Sendable {
        case sessionCreatedAndSelfJoined
        case consoleJoinedAndCustomDataReady
        case consoleDeleted
        case messageMatching(@Sendable (PSSessionMessageBody) -> Bool)
    }

    private var queuedMessages: [PSSessionMessageBody] = []
    private var waiters: [(id: UUID, condition: WaitCondition, continuation: CheckedContinuation<Void, Error>)] = []
    private var terminalError: Error?

    public init(
        consoleDuid: String,
        urlSession: URLSession = .shared,
        accessTokenProvider: @escaping @Sendable () async throws -> String
    ) {
        self.consoleDuid = consoleDuid.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        self.urlSession = urlSession
        self.accessTokenProvider = accessTokenProvider
    }

    public func start(timeoutSeconds: TimeInterval = 30) async throws -> StartedSession {
        let token = try await accessTokenProvider()

        let channel = PSNPushChannel(urlSession: urlSession)
        self.pushChannel = channel
        try await channel.connect(
            accessToken: token,
            onNotification: { [weak self] note in
                Task { await self?.handleNotification(note) }
            },
            onClose: { [weak self] error in
                Task { await self?.handleChannelClose(error) }
            }
        )

        // Step 3: Create the Remote Play session bound to pushContextId
        let pushContextId = UUID().uuidString.lowercased()
        let createURL = URL(string: "https://web.np.playstation.com/api/sessionManager/v1/remotePlaySessions")!
        var createReq = URLRequest(url: createURL)
        createReq.httpMethod = "POST"
        createReq.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        createReq.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        let createBody: [String: Any] = [
            "remotePlaySessions": [
                [
                    "members": [
                        [
                            "accountId": "me",
                            "deviceUniqueId": "me",
                            "platform": "me",
                            "pushContexts": [["pushContextId": pushContextId]],
                        ]
                    ]
                ]
            ]
        ]
        createReq.httpBody = try JSONSerialization.data(withJSONObject: createBody)

        let (createData, createResp) = try await urlSession.data(for: createReq)
        guard let http = createResp as? HTTPURLResponse, (200 ..< 300).contains(http.statusCode),
              let createJSON = try? JSONSerialization.jsonObject(with: createData) as? [String: Any],
              let sessions = createJSON["remotePlaySessions"] as? [[String: Any]],
              let firstSession = sessions.first,
              let sid = firstSession["sessionId"] as? String,
              let members = firstSession["members"] as? [[String: Any]],
              let firstMember = members.first
        else {
            let errBody = String(data: createData, encoding: .utf8) ?? ""
            throw ProviderError.sessionFailed("Unable to create PSN Remote Play session: \(errBody)")
        }

        let accID: String
        if let str = firstMember["accountId"] as? String, !str.isEmpty {
            accID = str
        } else if let num = firstMember["accountId"] as? NSNumber {
            accID = num.stringValue
        } else {
            throw ProviderError.sessionFailed("PSN Remote Play session missing accountId.")
        }

        self.sessionId = sid
        self.numericAccountId = accID

        try await waitUntil(timeoutSeconds: timeoutSeconds, condition: .sessionCreatedAndSelfJoined)

        // Step 4: Wake / start Remote Play on the console via cloudAssistedNavigation command
        var d1 = [UInt8](repeating: 0, count: 16)
        var d2 = [UInt8](repeating: 0, count: 16)
        _ = SecRandomCopyBytes(kSecRandomDefault, 16, &d1)
        _ = SecRandomCopyBytes(kSecRandomDefault, 16, &d2)
        self.data1 = d1
        self.data2 = d2

        let initialParamsJSON: String
        let accField = Int64(accID).map { "\($0)" } ?? "\"\(accID)\""
        initialParamsJSON = "{\"accountId\":\(accField),\"roomId\":0,\"sessionId\":\"\(sid)\",\"clientType\":\"Windows\",\"data1\":\"\(Data(d1).base64EncodedString())\",\"data2\":\"\(Data(d2).base64EncodedString())\"}"

        let cmdToken = try await accessTokenProvider()
        let cmdURL = URL(string: "https://web.np.playstation.com/api/cloudAssistedNavigation/v2/users/me/commands")!
        var cmdReq = URLRequest(url: cmdURL)
        cmdReq.httpMethod = "POST"
        cmdReq.setValue("Bearer \(cmdToken)", forHTTPHeaderField: "Authorization")
        cmdReq.setValue("RpNetHttpUtilImpl", forHTTPHeaderField: "User-Agent")
        cmdReq.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        let cmdBody: [String: Any] = [
            "commandDetail": [
                "commandType": "remotePlay",
                "duid": consoleDuid,
                "messageDestination": "SQS",
                "parameters": [
                    "initialParams": initialParamsJSON
                ],
                "platform": "PS5",
            ]
        ]
        cmdReq.httpBody = try JSONSerialization.data(withJSONObject: cmdBody)

        let (cmdData, cmdResp) = try await urlSession.data(for: cmdReq)
        guard let cmdHTTP = cmdResp as? HTTPURLResponse, (200 ..< 300).contains(cmdHTTP.statusCode) else {
            let status = (cmdResp as? HTTPURLResponse)?.statusCode ?? -1
            let errBody = String(data: cmdData, encoding: .utf8) ?? ""
            throw ProviderError.sessionFailed("Unable to wake/connect PS5 over PSN (HTTP \(status)): \(errBody)")
        }

        do {
            try await waitUntil(timeoutSeconds: timeoutSeconds, condition: .consoleJoinedAndCustomDataReady)
        } catch {
            throw ProviderError.sessionFailed(
                "Your PlayStation 5 did not respond in time. Verify it is on or in Rest Mode with Stay Connected to the Internet and Remote Play enabled."
            )
        }

        guard let custom1 = customData1First16 else {
            throw ProviderError.sessionFailed("Missing console key material from PSN session.")
        }

        return StartedSession(
            sessionId: sid,
            numericAccountId: accID,
            data1: d1,
            data2: d2,
            customData1First16: custom1
        )
    }

    public func sendMessage(_ body: PSSessionMessageBody) async throws {
        guard let sid = sessionId, let accID = numericAccountId else {
            throw ProviderError.sessionFailed("PSN Remote Play session is not active.")
        }
        let token = try await accessTokenProvider()
        let url = URL(string: "https://web.np.playstation.com/api/sessionManager/v1/remotePlaySessions/\(sid)/sessionMessage")!
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue(sid, forHTTPHeaderField: "X-PSN-SESSION-MANAGER-SESSION-IDS")
        req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")

        let encodedBody = body.encodeJSONString()
        let envelope: [String: Any] = [
            "channel": "remote_play:1",
            "payload": "ver=1.0, type=text, body=\(encodedBody)",
            "to": [
                [
                    "accountId": accID,
                    "deviceUniqueId": consoleDuid,
                    "platform": "PS5",
                ]
            ],
        ]
        req.httpBody = try JSONSerialization.data(withJSONObject: envelope)

        let (respData, resp) = try await urlSession.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200 ..< 300).contains(http.statusCode) else {
            let status = (resp as? HTTPURLResponse)?.statusCode ?? -1
            let errBody = String(data: respData, encoding: .utf8) ?? ""
            throw ProviderError.sessionFailed("Failed sending PSN session message (HTTP \(status)): \(errBody)")
        }
    }

    public func sendResult(reqId: Int, error: Int = 0) async throws {
        try await sendMessage(PSSessionMessageBody(action: "RESULT", reqId: reqId, error: error, connRequest: nil))
    }

    /// Awaits the next console session message matching `predicate`. Any non-matching `TERMINATE` fails immediately;
    /// `OFFER` messages with `alreadySeenOffer` are acknowledged with `RESULT` and skipped automatically.
    public func awaitMessage(
        timeoutSeconds: TimeInterval = 30,
        predicate: @escaping @Sendable (PSSessionMessageBody) -> Bool
    ) async throws -> PSSessionMessageBody {
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while true {
            if let err = terminalError { throw err }
            if let idx = queuedMessages.firstIndex(where: predicate) {
                return queuedMessages.remove(at: idx)
            }
            let remaining = deadline.timeIntervalSinceNow
            guard remaining > 0 else {
                throw ProviderError.sessionFailed("Timed out waiting for PlayStation NAT signaling response.")
            }
            try await waitUntil(timeoutSeconds: remaining, condition: .messageMatching(predicate))
        }
    }

    public func leave() async {
        defer {
            pushChannel?.close()
            pushChannel = nil
            sessionId = nil
        }
        guard let sid = sessionId else { return }
        if let token = try? await accessTokenProvider(),
           let url = URL(string: "https://web.np.playstation.com/api/sessionManager/v1/remotePlaySessions/\(sid)/members/me")
        {
            var req = URLRequest(url: url)
            req.httpMethod = "DELETE"
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            req.setValue(sid, forHTTPHeaderField: "X-PSN-SESSION-MANAGER-SESSION-IDS")
            _ = try? await urlSession.data(for: req)
        }
        try? await waitUntil(timeoutSeconds: 2.5, condition: .consoleDeleted)
    }

    // MARK: - Internal Event Handling

    private func handleNotification(_ note: PSNPushNotification) {
        psnSessLog.debug("PSN notification: \(note.dataType)")
        switch note.dataType {
        case "psn:sessionManager:sys:remotePlaySession:created":
            sessionCreated = true
        case "psn:sessionManager:sys:rps:members:created":
            if note.deviceUniqueIds.contains(where: { $0.lowercased() == consoleDuid }) {
                consoleJoined = true
            } else {
                selfMemberJoined = true
            }
        case "psn:sessionManager:sys:rps:customData1:updated":
            if let raw = note.customData1,
               let decoded = try? PSSessionMessageBody.decodeCustomData1(raw)
            {
                customData1First16 = decoded
            }
        case "psn:sessionManager:sys:rps:sessionMessage:created":
            if let payload = note.sessionMessagePayload,
               let range = payload.range(of: "body=")
            {
                let bodyRaw = String(payload[range.upperBound...])
                if let msg = try? PSSessionMessageBody.parse(from: bodyRaw) {
                    if msg.action == "TERMINATE" {
                        failWaiters(ProviderError.sessionFailed("Console terminated the Remote Play session."))
                        return
                    }
                    queuedMessages.append(msg)
                }
            }
        case "psn:sessionManager:sys:rps:members:deleted",
             "psn:sessionManager:sys:remotePlaySession:deleted":
            consoleDeleted = true
        default:
            break
        }
        resumeMatchingWaiters()
    }

    private func handleChannelClose(_ error: Error?) {
        failWaiters(error ?? ProviderError.networkError("PSN signaling WebSocket closed unexpectedly."))
    }

    private func isSatisfied(_ condition: WaitCondition) -> Bool {
        switch condition {
        case .sessionCreatedAndSelfJoined:
            sessionCreated && selfMemberJoined
        case .consoleJoinedAndCustomDataReady:
            consoleJoined && customData1First16 != nil
        case .consoleDeleted:
            consoleDeleted
        case let .messageMatching(predicate):
            queuedMessages.contains(where: predicate)
        }
    }

    private func waitUntil(
        timeoutSeconds: TimeInterval,
        condition: WaitCondition
    ) async throws {
        if let err = terminalError { throw err }
        if isSatisfied(condition) { return }

        let id = UUID()
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            waiters.append((id: id, condition: condition, continuation: cont))
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(timeoutSeconds))
                await self?.expireWaiter(id: id)
            }
        }
    }

    private func expireWaiter(id: UUID) {
        guard let idx = waiters.firstIndex(where: { $0.id == id }) else { return }
        let entry = waiters.remove(at: idx)
        entry.continuation.resume(throwing: ProviderError.sessionFailed("Timed out waiting for PSN Remote Play session event."))
    }

    private func resumeMatchingWaiters() {
        var remaining: [(id: UUID, condition: WaitCondition, continuation: CheckedContinuation<Void, Error>)] = []
        for entry in waiters {
            if isSatisfied(entry.condition) {
                entry.continuation.resume()
            } else {
                remaining.append(entry)
            }
        }
        waiters = remaining
    }

    private func failWaiters(_ error: Error) {
        if terminalError == nil {
            terminalError = error
        }
        let pending = waiters
        waiters.removeAll()
        for entry in pending {
            entry.continuation.resume(throwing: error)
        }
    }
}
