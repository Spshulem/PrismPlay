import Foundation
@preconcurrency import LiveKitWebRTC
import os.log
import PrismCore
import Synchronization

private nonisolated let boosteroidSignalingLog = Logger(subsystem: "org.prismplay", category: "BoosteroidSignaling")

public enum BoosteroidInputCodec {
    public static func encodeGamepad(_ state: GamepadInputState) -> Data {
        let payload: [String: Any] = [
            "type": "controller",
            "action": "state",
            "id": state.controllerIndex,
            "buttons": state.buttons.rawValue,
            "lt": Double(state.leftTrigger),
            "rt": Double(state.rightTrigger),
            "lx": Int(state.leftStickX * 32767.0),
            "ly": Int(state.leftStickY * 32767.0),
            "rx": Int(state.rightStickX * 32767.0),
            "ry": Int(state.rightStickY * 32767.0),
        ]
        return (try? JSONSerialization.data(withJSONObject: payload)) ?? Data()
    }

    public static func encodeControllerConnected(id: Int, name: String) -> Data {
        let payload: [String: Any] = [
            "type": "controller",
            "action": "connected",
            "id": id,
            "name": name,
        ]
        return (try? JSONSerialization.data(withJSONObject: payload)) ?? Data()
    }

    public static func encodeMouse(_ event: MouseInputEvent) -> Data {
        let payload: [String: Any]
        switch event {
        case let .relativeMove(dx, dy):
            payload = ["type": "mouseMove", "dx": Int(dx), "dy": Int(dy)]
        case let .button(index, isDown):
            payload = ["type": "mouseButton", "button": Int(index), "down": isDown]
        case let .wheel(deltaY):
            payload = ["type": "mouseWheel", "dy": Int(deltaY)]
        }
        return (try? JSONSerialization.data(withJSONObject: payload)) ?? Data()
    }

    public static func encodeKeyboard(_ event: KeyboardInputEvent) -> Data {
        let payload: [String: Any] = [
            "type": "key",
            "code": Int(event.hidUsageCode),
            "down": event.isDown,
            "shift": event.shift,
            "ctrl": event.control,
            "alt": event.alt,
            "meta": event.command,
        ]
        return (try? JSONSerialization.data(withJSONObject: payload)) ?? Data()
    }

    public static func decodeHaptics(_ data: Data) -> HapticCommand? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (obj["type"] as? String) == "rumble"
        else { return nil }
        let left = Float((obj["left"] as? Double) ?? 0)
        let right = Float((obj["right"] as? Double) ?? 0)
        let index = (obj["index"] as? Int) ?? 0
        return HapticCommand(controllerIndex: index, leftMotor: left, rightMotor: right)
    }
}

/// Manages Boosteroid gateway WebSocket + OpenStroid HTTP signaling (`/api/getIceServers`, `/api/call?peerid=&sessionId=`, etc.).
public final nonisolated class BoosteroidWebRTCClient: NSObject, @unchecked Sendable {
    public let peerID = UUID().uuidString.lowercased()
    private let details: BoosteroidSessionDetails
    private let urlSession: URLSession
    private var socket: URLSessionWebSocketTask?
    private let isConnectedLock = Mutex(false)

    public init(details: BoosteroidSessionDetails, urlSession: URLSession = .shared) {
        self.details = details
        self.urlSession = urlSession
        super.init()
    }

    public var gatewayBaseURL: URL {
        URL(string: "https://\(details.gatewayHost)") ?? BoosteroidClient.baseURL
    }

    public func connectGatewaySocket() {
        guard let wsURL = URL(string: "wss://\(details.gatewayHost)/?\(details.query)") else { return }
        var request = URLRequest(url: wsURL)
        for (k, v) in BoosteroidClient.defaultHeaders(accessToken: details.callToken) {
            request.setValue(v, forHTTPHeaderField: k)
        }
        let task = urlSession.webSocketTask(with: request)
        socket = task
        isConnectedLock.withLock { $0 = true }
        task.resume()
        receiveLoop(task: task)
    }

    public func fetchIceServers() async -> [LKRTCIceServer] {
        guard let url = URL(string: "\(gatewayBaseURL.absoluteString)/api/getIceServers?sessionId=\(encoded(details.sessionId))") else {
            return [LKRTCIceServer(urlStrings: ["stun:stun.l.google.com:19302"])]
        }
        var request = URLRequest(url: url)
        for (k, v) in BoosteroidClient.defaultHeaders(accessToken: details.callToken) {
            request.setValue(v, forHTTPHeaderField: k)
        }
        do {
            let (data, _) = try await urlSession.data(for: request)
            if let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let list = root["iceServers"] as? [[String: Any]]
            {
                let mapped = list.compactMap { entry -> LKRTCIceServer? in
                    guard let urls = entry["urls"] as? [String] ?? (entry["urls"] as? String).map({ [$0] }) else {
                        return nil
                    }
                    let user = entry["username"] as? String
                    let cred = entry["credential"] as? String
                    return LKRTCIceServer(urlStrings: urls, username: user, credential: cred)
                }
                if !mapped.isEmpty { return mapped }
            }
        } catch {
            boosteroidSignalingLog.debug("Boosteroid ICE fetch fallback: \(error.localizedDescription)")
        }
        return [LKRTCIceServer(urlStrings: ["stun:stun.l.google.com:19302"])]
    }

    public func sendOfferAndGetAnswer(offerSDP: String) async throws -> String {
        guard let url = URL(string: "\(gatewayBaseURL.absoluteString)/api/call?peerid=\(encoded(peerID))&sessionId=\(encoded(details.sessionId))") else {
            throw ProviderError.networkError("Invalid Boosteroid gateway URL.")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        for (k, v) in BoosteroidClient.defaultHeaders(accessToken: details.callToken) {
            request.setValue(v, forHTTPHeaderField: k)
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "sdp": offerSDP,
            "type": "offer",
        ])
        let (data, response) = try await urlSession.data(for: request)
        guard let http = response as? HTTPURLResponse, (200 ..< 300).contains(http.statusCode) else {
            throw ProviderError.sessionFailed("Boosteroid /api/call rejected offer.")
        }
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let answerSDP = (root["sdp"] as? String)
              ?? ((root["answer"] as? [String: Any])?["sdp"] as? String)
              ?? ((root["data"] as? [String: Any])?["sdp"] as? String)
        else {
            throw ProviderError.sessionFailed("Boosteroid /api/call did not return an SDP answer.")
        }
        return answerSDP
    }

    public func addLocalIceCandidate(_ candidate: LKRTCIceCandidate) async {
        guard let url = URL(string: "\(gatewayBaseURL.absoluteString)/api/addIceCandidate?peerid=\(encoded(peerID))&sessionId=\(encoded(details.sessionId))") else { return }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        for (k, v) in BoosteroidClient.defaultHeaders(accessToken: details.callToken) {
            request.setValue(v, forHTTPHeaderField: k)
        }
        request.httpBody = try? JSONSerialization.data(withJSONObject: [
            "candidate": candidate.sdp,
            "sdpMid": candidate.sdpMid ?? "0",
            "sdpMLineIndex": candidate.sdpMLineIndex,
        ])
        _ = try? await urlSession.data(for: request)
    }

    public func fetchRemoteIceCandidates() async -> [LKRTCIceCandidate] {
        guard let url = URL(string: "\(gatewayBaseURL.absoluteString)/api/getIceCandidate?peerid=\(encoded(peerID))&sessionId=\(encoded(details.sessionId))") else {
            return []
        }
        var request = URLRequest(url: url)
        for (k, v) in BoosteroidClient.defaultHeaders(accessToken: details.callToken) {
            request.setValue(v, forHTTPHeaderField: k)
        }
        guard let (data, _) = try? await urlSession.data(for: request),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rows = (root["candidates"] as? [[String: Any]]) ?? (root["data"] as? [[String: Any]])
        else { return [] }
        return rows.compactMap { row in
            guard let sdp = row["candidate"] as? String else { return nil }
            let mid = row["sdpMid"] as? String
            let idx = (row["sdpMLineIndex"] as? Int32) ?? 0
            return LKRTCIceCandidate(sdp: sdp, sdpMLineIndex: idx, sdpMid: mid)
        }
    }

    public func hangup() async {
        isConnectedLock.withLock { $0 = false }
        socket?.cancel(with: .normalClosure, reason: nil)
        socket = nil
        guard let url = URL(string: "\(gatewayBaseURL.absoluteString)/api/hangup?peerid=\(encoded(peerID))&sessionId=\(encoded(details.sessionId))") else { return }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        for (k, v) in BoosteroidClient.defaultHeaders(accessToken: details.callToken) {
            request.setValue(v, forHTTPHeaderField: k)
        }
        _ = try? await urlSession.data(for: request)
    }

    private func encoded(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? value
    }

    private func receiveLoop(task: URLSessionWebSocketTask) {
        task.receive { [weak self] result in
            guard let self, self.isConnectedLock.withLock({ $0 }) else { return }
            if case .success = result {
                self.receiveLoop(task: task)
            }
        }
    }
}
