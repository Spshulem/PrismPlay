import Foundation
import Network
import os.log
import Synchronization

private nonisolated let gfnSigLog = Logger(subsystem: "org.prismplay", category: "GFNSignaling")

public nonisolated enum GFNSignalingEvent: Sendable {
    case connected
    case offer(sdp: String, nvstSdp: String?)
    case remoteICE(candidate: String, sdpMid: String?, sdpMLineIndex: Int?)
    case disconnected(String)
}

public final nonisolated class GFNSignalingClient: @unchecked Sendable {
    private let signalingURL: String
    private let sessionId: String
    private let resolution: String
    private let peerName = "peer-\(Int.random(in: 0 ..< 10_000_000_000))"

    private var connection: NWConnection?
    private var heartbeatTask: Task<Void, Never>?
    private var receiveTask: Task<Void, Never>?
    private var ackCounter = 0
    private var localPeerId = 2
    private var remotePeerId = 1

    public var onEvent: (@Sendable (GFNSignalingEvent) -> Void)?

    public init(signalingURL: String, sessionId: String, resolution: String) {
        self.signalingURL = signalingURL
        self.sessionId = sessionId
        self.resolution = resolution
    }

    public func connect() async throws {
        disconnect()
        guard let baseURL = URL(string: signalingURL), let host = baseURL.host else {
            throw NSError(domain: "GFNSignaling", code: -1, userInfo: [NSLocalizedDescriptionKey: "Invalid signaling URL"])
        }
        var comps = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)!
        comps.path = (comps.path.hasSuffix("/") ? comps.path : comps.path + "/") + "sign_in"
        comps.queryItems = [
            URLQueryItem(name: "peer_id", value: peerName),
            URLQueryItem(name: "version", value: "2"),
            URLQueryItem(name: "peer_role", value: "1"),
            URLQueryItem(name: "pairing_id", value: sessionId),
        ]
        guard let wsURL = comps.url else {
            throw NSError(domain: "GFNSignaling", code: -2, userInfo: [NSLocalizedDescriptionKey: "Invalid signaling components"])
        }

        let tlsOpts = NWProtocolTLS.Options()
        sec_protocol_options_set_min_tls_protocol_version(tlsOpts.securityProtocolOptions, .TLSv12)
        sec_protocol_options_set_tls_server_name(tlsOpts.securityProtocolOptions, host)
        sec_protocol_options_set_verify_block(
            tlsOpts.securityProtocolOptions,
            { _, _, complete in complete(true) },
            .global(qos: .userInitiated)
        )

        let wsOpts = NWProtocolWebSocket.Options()
        wsOpts.autoReplyPing = true
        wsOpts.setSubprotocols(["x-nv-sessionid.\(sessionId)"])
        wsOpts.setAdditionalHeaders([
            ("Origin", GFNEndpoints.webOrigin),
            ("User-Agent", GFNEndpoints.userAgent),
        ])

        let tcpOpts = NWProtocolTCP.Options()
        tcpOpts.noDelay = true
        tcpOpts.connectionTimeout = 6
        let params = NWParameters(tls: tlsOpts, tcp: tcpOpts)
        params.defaultProtocolStack.applicationProtocols.insert(wsOpts, at: 0)

        let conn = NWConnection(to: .url(wsURL), using: params)
        self.connection = conn

        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            let resumed = Mutex(false)
            conn.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    let shouldResume = resumed.withLock { flag -> Bool in
                        if flag { return false }
                        flag = true
                        return true
                    }
                    if shouldResume { cont.resume() }
                case let .failed(error):
                    let shouldResume = resumed.withLock { flag -> Bool in
                        if flag { return false }
                        flag = true
                        return true
                    }
                    if shouldResume { cont.resume(throwing: error) }
                case .cancelled:
                    let shouldResume = resumed.withLock { flag -> Bool in
                        if flag { return false }
                        flag = true
                        return true
                    }
                    if shouldResume { cont.resume(throwing: CancellationError()) }
                default:
                    break
                }
            }
            conn.start(queue: DispatchQueue(label: "org.prismplay.gfn.signaling"))
        }

        startReceiving()
        sendPeerInfo()
        startHeartbeat()
        onEvent?(.connected)
    }

    public func sendAnswer(sdp: String, nvstSdp: String?) {
        var payload: [String: Any] = ["type": "answer", "sdp": sdp]
        if let nvstSdp { payload["nvstSdp"] = nvstSdp }
        sendPeerMessage(payload)
    }

    public func sendICECandidate(candidate: String, sdpMid: String?, sdpMLineIndex: Int?) {
        guard !candidate.lowercased().contains(" tcp ") else { return }
        var payload: [String: Any] = ["candidate": candidate]
        if let sdpMid { payload["sdpMid"] = sdpMid }
        if let sdpMLineIndex { payload["sdpMLineIndex"] = sdpMLineIndex }
        sendPeerMessage(payload)
    }

    public func disconnect() {
        heartbeatTask?.cancel()
        heartbeatTask = nil
        receiveTask?.cancel()
        receiveTask = nil
        connection?.cancel()
        connection = nil
    }

    private func sendPeerInfo() {
        ackCounter += 1
        sendJSON([
            "ackid": ackCounter,
            "peer_info": [
                "browser": "Chrome",
                "browserVersion": "131",
                "connected": true,
                "id": localPeerId,
                "name": peerName,
                "peerRole": 1,
                "resolution": resolution,
                "version": 2,
            ],
        ])
    }

    private func startHeartbeat() {
        heartbeatTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                guard !Task.isCancelled else { return }
                self?.sendJSON(["hb": 1])
            }
        }
    }

    private func startReceiving() {
        receiveTask = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled {
                do {
                    if let text = try await receiveMessage() {
                        handleText(text)
                    }
                } catch {
                    if !Task.isCancelled {
                        onEvent?(.disconnected(error.localizedDescription))
                    }
                    return
                }
            }
        }
    }

    private func receiveMessage() async throws -> String? {
        guard let conn = connection else { throw CancellationError() }
        var buffer = Data()
        var opcode: NWProtocolWebSocket.Opcode?
        while true {
            let (chunk, op, complete) = try await withCheckedThrowingContinuation {
                (cont: CheckedContinuation<(Data?, NWProtocolWebSocket.Opcode?, Bool), Error>) in
                conn.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { content, context, isComplete, error in
                    if let error { cont.resume(throwing: error); return }
                    let meta = context?.protocolMetadata(definition: NWProtocolWebSocket.definition) as? NWProtocolWebSocket.Metadata
                    cont.resume(returning: (content, meta?.opcode, isComplete))
                }
            }
            if let chunk { buffer.append(chunk) }
            if opcode == nil, let op { opcode = op }
            if complete { break }
        }
        if opcode == .text {
            return String(data: buffer, encoding: .utf8)
        }
        if opcode == .close || opcode == nil {
            throw NSError(domain: "GFNSignaling", code: -3, userInfo: [NSLocalizedDescriptionKey: "Signaling closed"])
        }
        return nil
    }

    private func handleText(_ text: String) {
        guard let data = text.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return }

        if let ackId = root["ackid"] as? Int {
            sendJSON(["ack": ackId])
        }
        if root["hb"] != nil {
            sendJSON(["hb": 1])
            return
        }
        if let peerInfo = root["peer_info"] as? [String: Any], let id = peerInfo["id"] as? Int {
            if peerInfo["name"] as? String == peerName { localPeerId = id }
            else if id != localPeerId { remotePeerId = id }
        }
        guard let peerMsg = root["peer_msg"] as? [String: Any],
              let msgStr = peerMsg["msg"] as? String,
              let msgData = msgStr.data(using: .utf8),
              let payload = try? JSONSerialization.jsonObject(with: msgData) as? [String: Any]
        else { return }

        if let from = peerMsg["from"] as? Int, from != localPeerId {
            remotePeerId = from
        }
        if payload["type"] as? String == "offer", let sdp = payload["sdp"] as? String {
            onEvent?(.offer(sdp: sdp, nvstSdp: payload["nvstSdp"] as? String))
        } else if let candidate = payload["candidate"] as? String {
            onEvent?(.remoteICE(
                candidate: candidate,
                sdpMid: payload["sdpMid"] as? String,
                sdpMLineIndex: payload["sdpMLineIndex"] as? Int
            ))
        }
    }

    private func sendPeerMessage(_ payload: [String: Any]) {
        guard let payloadData = try? JSONSerialization.data(withJSONObject: payload),
              let payloadString = String(data: payloadData, encoding: .utf8)
        else { return }
        ackCounter += 1
        sendJSON([
            "ackid": ackCounter,
            "peer_msg": [
                "from": localPeerId,
                "to": remotePeerId,
                "msg": payloadString,
            ],
        ])
    }

    private func sendJSON(_ obj: [String: Any]) {
        guard let conn = connection,
              let data = try? JSONSerialization.data(withJSONObject: obj)
        else { return }
        let meta = NWProtocolWebSocket.Metadata(opcode: .text)
        let ctx = NWConnection.ContentContext(identifier: "ws-text", metadata: [meta])
        conn.send(content: data, contentContext: ctx, isComplete: true, completion: .contentProcessed { err in
            if let err { gfnSigLog.debug("Signaling send error: \(err.localizedDescription)") }
        })
    }
}
