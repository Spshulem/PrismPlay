import Darwin
import Foundation
import PrismCore
import Security
import Synchronization
import os.log

private let rudpLog = Logger(subsystem: "org.prismplay.app", category: "PSSceRudp")

// MARK: - SCE RUDP Frame Codec (MIT spec from lucasdcampos/ignite)

public struct PSSceRudpFrame: Equatable, Sendable {
    public static let magic: [UInt8] = [0x24, 0x4F, 0x24, 0x4F]

    public enum FrameType: UInt16 {
        case initRequest = 0x8030
        case initResponse = 0xD000
        case cookieRequest = 0x9030
        case cookieResponse = 0xA030
        case sessionMessage = 0x2030
        case data = 0x0230
        case dataAck12 = 0x1230
        case dataAck26 = 0x2630
        case ack = 0x2430
        case ack2E = 0x242E
        case finish = 0xC000
    }

    public let flags: UInt8
    public let type: UInt16
    public let data: Data

    public var subtype: UInt8 {
        UInt8((type >> 8) & 0xFF)
    }

    public init(flags: UInt8 = 0x0C, type: UInt16, data: Data) {
        self.flags = flags
        self.type = type
        self.data = data
    }

    public init(flags: UInt8 = 0x0C, type: FrameType, data: Data) {
        self.flags = flags
        self.type = type.rawValue
        self.data = data
    }

    public func encode() -> Data {
        let totalLen = 8 + data.count
        var out = Data(capacity: totalLen)
        let headerWord = (UInt16(flags & 0x0F) << 12) | UInt16(totalLen & 0x0FFF)
        out.appendUInt16BE(headerWord)
        out.append(contentsOf: Self.magic)
        out.appendUInt16BE(type)
        out.append(data)
        return out
    }

    public static func parseDatagram(_ datagram: Data) -> [PSSceRudpFrame] {
        var frames: [PSSceRudpFrame] = []
        var offset = 0
        while offset + 8 <= datagram.count {
            let lenField = datagram.readUInt16BE(at: offset)
            let flags = UInt8((lenField >> 12) & 0x0F)
            let totalLen = Int(lenField & 0x0FFF)
            guard totalLen >= 8, offset + totalLen <= datagram.count else { break }
            let magicSlice = datagram[datagram.startIndex + offset + 2 ..< datagram.startIndex + offset + 6]
            guard Array(magicSlice) == Self.magic else { break }
            let type = datagram.readUInt16BE(at: offset + 6)
            let payloadStart = datagram.startIndex + offset + 8
            let payloadEnd = datagram.startIndex + offset + totalLen
            let body = Data(datagram[payloadStart ..< payloadEnd])
            frames.append(PSSceRudpFrame(flags: flags, type: type, data: body))
            offset += totalLen
        }
        return frames
    }
}

// MARK: - SCE RUDP Session & Control Channel

public final class PSSceRudpChannel: @unchecked Sendable {
    private static let fixedHeaderMid: [UInt8] = [0x0B, 0x01, 0x01, 0x00, 0x01, 0x00]
    private static let fixedHeaderEnd: [UInt8] = [0x05, 0x82]
    private static let ackTail: [UInt8] = [0x00, 0x92]

    private struct OutgoingCtrlMsg {
        let rudpCounter: UInt16
        let datagram: Data
        var sentAtMs: UInt64
        var attempts: Int
    }

    private struct State {
        var localCounter: UInt16
        var remoteCounter: UInt16 = 0
        var lastDataCounterSeen: UInt16?
        var closed: Bool = false

        var ctrlCipher: PSRpCipher?
        var localCryptCounter: UInt64 = 6 // PS5 skips counter 5 after ctrl HTTP request
        var remoteCryptCounter: UInt64 = 0
        var heartbeatSeen: Bool = false
        var lastKeepaliveSentMs: UInt64 = 0
        var lastAnyPacketMs: UInt64 = 0

        var pendingOutgoing: [UInt16: OutgoingCtrlMsg] = [:]
        var sessionIDWaiter: CheckedContinuation<String, Error>?
        var cachedSessionID: String?
        var switchAckWaiter: CheckedContinuation<Void, Error>?
        var cachedSwitchAck: Bool = false
    }

    private let socketFD: Int32
    private let tag: UInt32
    private let stateLock: Mutex<State>
    private let onDisconnect: (@Sendable (String) -> Void)?

    private var ctrlLoopTask: Task<Void, Never>?

    public init(socketFD: Int32, onDisconnect: (@Sendable (String) -> Void)? = nil) {
        self.socketFD = socketFD
        self.tag = UInt32.random(in: 1 ... UInt32.max)
        self.onDisconnect = onDisconnect
        let startCtr = UInt16.random(in: 0x01FF ... 0x5FFE)
        self.stateLock = Mutex(State(localCounter: startCtr))
    }

    deinit {
        close()
    }

    // MARK: - Phase 1-3: RUDP Handshake & HTTP-like Exchanges

    public func performHTTPExchange(request: Data, waitForFinish: Bool) async throws -> PSRPHTTPResponseWithBody {
        try await handshake()

        let cnt = nextLocalCounter()
        let remoteCnt = stateLock.withLock { $0.remoteCounter }

        var sessMsgData = Data(capacity: 4)
        sessMsgData.appendUInt16BE(cnt)
        sessMsgData.appendUInt16BE(remoteCnt)
        let f1 = PSSceRudpFrame(type: .sessionMessage, data: sessMsgData).encode()

        var reqMsgData = Data(capacity: 2 + request.count)
        reqMsgData.appendUInt16BE(cnt)
        reqMsgData.append(request)
        let f2 = PSSceRudpFrame(type: .data, data: reqMsgData).encode()

        var combinedReq = f1
        combinedReq.append(f2)

        for attempt in 0 ..< 3 {
            sendRaw(combinedReq)
            let deadline = Date().addingTimeInterval(1.0)
            while Date() < deadline {
                guard let datagram = try? await receiveDatagram(timeoutSeconds: max(0.05, deadline.timeIntervalSinceNow)) else {
                    continue
                }
                let frames = PSSceRudpFrame.parseDatagram(datagram)
                for frame in frames {
                    let sub = frame.subtype
                    if ((sub & 0x0F) == 0x02 || (sub & 0x0F) == 0x06),
                       frame.data.count >= 2
                    {
                        let frameCnt = frame.data.readUInt16BE(at: 0)
                        let payloadOffset: Int
                        switch sub {
                        case 0x12: payloadOffset = 8
                        case 0x26: payloadOffset = 6
                        default: payloadOffset = 2
                        }
                        guard payloadOffset <= frame.data.count else { continue }
                        let body = Data(frame.data.dropFirst(payloadOffset))

                        stateLock.withLock { st in
                            st.remoteCounter = frameCnt &+ 1
                            st.lastDataCounterSeen = frameCnt
                        }
                        sendAck()

                        if waitForFinish {
                            _ = await awaitFinish(maxSeconds: 1.5)
                        }

                        let (parsedResp, respBody) = try PSRPHTTPResponse.splitCombinedResponse(body)
                        return PSRPHTTPResponseWithBody(response: parsedResp, body: respBody)
                    }
                }
            }
            rudpLog.debug("Retrying SCE RUDP HTTP exchange (attempt \(attempt + 2))")
        }
        throw ProviderError.networkError("Timed out waiting for SCE RUDP HTTP response from PlayStation console.")
    }

    private func handshake() async throws {
        // 1. INIT -> INIT response (cookie)
        let initCnt = nextLocalCounter()
        var initData = Data(capacity: 14)
        initData.appendUInt16BE(initCnt)
        initData.append(contentsOf: Self.fixedHeaderMid)
        initData.appendUInt32BE(tag)
        initData.append(contentsOf: Self.fixedHeaderEnd)
        let initPkt = PSSceRudpFrame(type: .initRequest, data: initData).encode()

        var cookie: Data?
        for _ in 0 ..< 3 where cookie == nil {
            sendRaw(initPkt)
            let deadline = Date().addingTimeInterval(1.0)
            while Date() < deadline {
                guard let dgram = try? await receiveDatagram(timeoutSeconds: max(0.05, deadline.timeIntervalSinceNow)) else { continue }
                for frame in PSSceRudpFrame.parseDatagram(dgram) {
                    if frame.subtype == 0xD0 && frame.data.count >= 8 {
                        cookie = Data(frame.data.dropFirst(8))
                        break
                    }
                }
                if cookie != nil { break }
            }
        }
        guard let validCookie = cookie else {
            throw ProviderError.networkError("No SCE RUDP INIT response from PlayStation console.")
        }

        // 2. COOKIE -> COOKIE response
        let cookieCnt = nextLocalCounter()
        var cookieData = Data(capacity: 14 + validCookie.count)
        cookieData.appendUInt16BE(cookieCnt)
        cookieData.append(contentsOf: Self.fixedHeaderMid)
        cookieData.appendUInt32BE(tag)
        cookieData.append(contentsOf: Self.fixedHeaderEnd)
        cookieData.append(validCookie)
        let cookiePkt = PSSceRudpFrame(type: .cookieRequest, data: cookieData).encode()

        for _ in 0 ..< 3 {
            sendRaw(cookiePkt)
            let deadline = Date().addingTimeInterval(1.0)
            while Date() < deadline {
                guard let dgram = try? await receiveDatagram(timeoutSeconds: max(0.05, deadline.timeIntervalSinceNow)) else { continue }
                for frame in PSSceRudpFrame.parseDatagram(dgram) {
                    if frame.subtype == 0xA0 && frame.data.count >= 2 {
                        let remoteStart = frame.data.readUInt16BE(at: 0)
                        stateLock.withLock { st in
                            st.remoteCounter = remoteStart &+ 1
                            st.lastDataCounterSeen = nil // Restart duplicate suppression on new console handshake
                        }
                        return
                    }
                }
            }
        }
        throw ProviderError.networkError("No SCE RUDP COOKIE acknowledgement from PlayStation console.")
    }

    // MARK: - Phase 4+: Ctrl Channel over RUDP

    public func startCtrlLoop(cipher: PSRpCipher, initialRemoteCryptCounter: UInt64) {
        stateLock.withLock { st in
            st.ctrlCipher = cipher
            st.remoteCryptCounter = initialRemoteCryptCounter
            st.localCryptCounter = 6
            st.lastAnyPacketMs = Self.nowMs()
            st.lastKeepaliveSentMs = Self.nowMs()
        }

        ctrlLoopTask?.cancel()
        ctrlLoopTask = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled {
                let closed = self.stateLock.withLock { $0.closed }
                if closed { return }

                // Poll socket briefly for incoming ctrl frames
                if let datagram = try? await self.receiveDatagram(timeoutSeconds: 0.2) {
                    self.handleCtrlDatagram(datagram)
                }

                let now = Self.nowMs()
                let (silenceExceeded, needKeepalive, resends) = self.stateLock.withLock { st -> (Bool, Bool, [Data]) in
                    if st.closed { return (false, false, []) }
                    let silence = now >= st.lastAnyPacketMs ? (now - st.lastAnyPacketMs) : 0
                    if silence >= 10_000 {
                        st.closed = true
                        return (true, false, [])
                    }
                    let shouldHB = st.heartbeatSeen && (now &- st.lastKeepaliveSentMs >= 4_500)
                    var out: [Data] = []
                    for key in Array(st.pendingOutgoing.keys) {
                        guard var item = st.pendingOutgoing[key] else { continue }
                        if now &- item.sentAtMs < 400 { continue }
                        if item.attempts >= 25 {
                            st.pendingOutgoing.removeValue(forKey: key)
                            continue
                        }
                        item.attempts += 1
                        item.sentAtMs = now
                        st.pendingOutgoing[key] = item
                        out.append(item.datagram)
                    }
                    return (false, shouldHB, out)
                }

                if silenceExceeded {
                    self.failWaiters(ProviderError.networkError("Lost SCE RUDP ctrl channel connection to PlayStation console."))
                    self.onDisconnect?("Lost PlayStation ctrl connection.")
                    return
                }
                for pkt in resends {
                    self.sendRaw(pkt)
                }
                if needKeepalive {
                    self.sendCtrlMessage(type: PSCtrlChannel.MessageType.heartbeatReply.rawValue, payload: Data(), encrypted: true)
                    self.stateLock.withLock { $0.lastKeepaliveSentMs = Self.nowMs() }
                }
            }
        }
    }

    public func waitForSessionId(timeoutSeconds: TimeInterval = 12) async throws -> String {
        enum Status { case immediate(String), waiting, closed }
        let s: Status = stateLock.withLock { st in
            if st.closed { return .closed }
            if let sid = st.cachedSessionID { return .immediate(sid) }
            return .waiting
        }
        switch s {
        case let .immediate(sid): return sid
        case .closed: throw ProviderError.sessionFailed("PS5 ctrl channel closed before returning session ID.")
        case .waiting:
            return try await withCheckedThrowingContinuation { cont in
                stateLock.withLock { st in
                    if let sid = st.cachedSessionID {
                        cont.resume(returning: sid)
                    } else {
                        st.sessionIDWaiter = cont
                    }
                }
                Task { [weak self] in
                    try? await Task.sleep(for: .seconds(timeoutSeconds))
                    let waiter = self?.stateLock.withLock { st -> CheckedContinuation<String, Error>? in
                        let w = st.sessionIDWaiter
                        st.sessionIDWaiter = nil
                        return w
                    }
                    waiter?.resume(returning: PSCtrlChannel.fallbackSessionId())
                }
            }
        }
    }

    public func enableFeatures(dualSense: Bool) {
        if dualSense {
            sendCtrlMessage(
                type: PSCtrlChannel.MessageType.enableDualSenseFeatures.rawValue,
                payload: Data([0x00, 0x40, 0x00]),
                encrypted: true
            )
            sendCtrlMessage(
                type: PSCtrlChannel.MessageType.dualSenseConnect.rawValue,
                payload: Data([0xA0, 0xAB, 0x51, 0xBD, 0xD1, 0x7E, 0x00, 0x00, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x00, 0x00, 0x00]),
                encrypted: true
            )
        }
        sendCtrlMessage(
            type: PSCtrlChannel.MessageType.displayDevices.rawValue,
            payload: Data(repeating: 0, count: 4),
            encrypted: true
        )
    }

    public func switchToStreamConnection(timeoutSeconds: TimeInterval = 5) async throws {
        var rnd = [UInt8](repeating: 0, count: 16)
        _ = SecRandomCopyBytes(kSecRandomDefault, 16, &rnd)
        sendCtrlMessage(type: PSCtrlChannel.MessageType.switchToStreamRequest.rawValue, payload: Data(rnd), encrypted: false)

        let already = stateLock.withLock { $0.cachedSwitchAck }
        if already { return }

        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            stateLock.withLock { st in
                if st.cachedSwitchAck {
                    cont.resume()
                } else {
                    st.switchAckWaiter = cont
                }
            }
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(timeoutSeconds))
                let pending = self?.stateLock.withLock { st -> CheckedContinuation<Void, Error>? in
                    let w = st.switchAckWaiter
                    st.switchAckWaiter = nil
                    return w
                }
                pending?.resume(throwing: ProviderError.sessionFailed("Console did not acknowledge stream switch over RUDP."))
            }
        }
    }

    public func sendStandby() {
        sendCtrlMessage(
            type: PSCtrlChannel.MessageType.goToRest.rawValue,
            payload: Data(),
            encrypted: true
        )
    }

    public func close() {
        let shouldClose = stateLock.withLock { st -> Bool in
            if st.closed { return false }
            st.closed = true
            return true
        }
        ctrlLoopTask?.cancel()
        ctrlLoopTask = nil
        failWaiters(CancellationError())
        if shouldClose && socketFD >= 0 {
            Darwin.close(socketFD)
        }
    }

    // MARK: - Private RUDP Frame Mechanics

    private func sendCtrlMessage(type: UInt16, payload: Data, encrypted: Bool) {
        let built: (UInt16, Data) = stateLock.withLock { st in
            var frameBody = Data(capacity: 8 + payload.count)
            frameBody.appendUInt32BE(UInt32(payload.count))
            frameBody.appendUInt16BE(type)
            frameBody.appendUInt16BE(0)
            if !payload.isEmpty {
                if encrypted, let cipher = st.ctrlCipher {
                    let ctr = st.localCryptCounter
                    st.localCryptCounter += 1
                    frameBody.append(cipher.encrypt(counter: ctr, plaintext: payload))
                } else {
                    frameBody.append(payload)
                }
            }

            let rudpCtr = st.localCounter
            st.localCounter &+= 1
            var rudpData = Data(capacity: 2 + frameBody.count)
            rudpData.appendUInt16BE(rudpCtr)
            rudpData.append(frameBody)
            let dgram = PSSceRudpFrame(type: .data, data: rudpData).encode()
            st.pendingOutgoing[rudpCtr] = OutgoingCtrlMsg(
                rudpCounter: rudpCtr,
                datagram: dgram,
                sentAtMs: Self.nowMs(),
                attempts: 0
            )
            return (rudpCtr, dgram)
        }
        sendRaw(built.1)
    }

    private func handleCtrlDatagram(_ datagram: Data) {
        let frames = PSSceRudpFrame.parseDatagram(datagram)
        guard !frames.isEmpty else { return }
        stateLock.withLock { $0.lastAnyPacketMs = Self.nowMs() }

        for frame in frames {
            let sub = frame.subtype
            if sub == 0xC0 {
                stateLock.withLock { $0.closed = true }
                failWaiters(ProviderError.sessionFailed("PlayStation console closed ctrl channel."))
                onDisconnect?("Console closed Remote Play control channel.")
                return
            }

            if sub == 0x24 {
                if frame.data.count >= 4 {
                    let acked = frame.data.readUInt16BE(at: 2)
                    applyAck(acked)
                }
                continue
            }

            let ctrlOffset: Int
            switch sub {
            case 0x02, 0x36:
                ctrlOffset = 2
            case 0x12:
                ctrlOffset = 8
            case 0x26:
                ctrlOffset = 6
            default:
                ctrlOffset = 4
            }

            if (sub == 0x12 || sub == 0x26 || sub == 0x36), frame.data.count >= 4 {
                let acked = frame.data.readUInt16BE(at: 2)
                applyAck(acked)
            }

            guard frame.data.count >= 2 else { continue }
            let frameCtr = frame.data.readUInt16BE(at: 0)
            let isDuplicate: Bool = stateLock.withLock { st in
                st.remoteCounter = frameCtr &+ 1
                if let prev = st.lastDataCounterSeen, Int16(bitPattern: frameCtr &- prev) <= 0 {
                    return true
                }
                st.lastDataCounterSeen = frameCtr
                return false
            }
            sendAck()
            if isDuplicate { continue }

            guard ctrlOffset + 8 <= frame.data.count else { continue }
            let msgSize = Int(frame.data.readUInt32BE(at: ctrlOffset))
            let msgType = frame.data.readUInt16BE(at: ctrlOffset + 4)
            let bodyStart = ctrlOffset + 8
            guard bodyStart + msgSize == frame.data.count else { continue }

            let rawPayload = msgSize > 0 ? Data(frame.data[frame.data.startIndex + bodyStart ..< frame.data.endIndex]) : Data()
            let decrypted: Data = stateLock.withLock { st in
                guard !rawPayload.isEmpty, let cipher = st.ctrlCipher else { return Data() }
                let ctr = st.remoteCryptCounter
                st.remoteCryptCounter += 1
                return cipher.decrypt(counter: ctr, ciphertext: rawPayload)
            }

            if msgType == PSCtrlChannel.MessageType.heartbeatRequest.rawValue {
                stateLock.withLock { st in
                    st.heartbeatSeen = true
                    st.lastKeepaliveSentMs = Self.nowMs()
                }
                sendCtrlMessage(type: PSCtrlChannel.MessageType.heartbeatReply.rawValue, payload: Data(), encrypted: true)
            } else if msgType == PSCtrlChannel.MessageType.sessionId.rawValue,
                      let sid = PSCtrlChannel.parseSessionId(decrypted)
            {
                let waiter = stateLock.withLock { st -> CheckedContinuation<String, Error>? in
                    st.cachedSessionID = sid
                    let w = st.sessionIDWaiter
                    st.sessionIDWaiter = nil
                    return w
                }
                waiter?.resume(returning: sid)
            } else if msgType == PSCtrlChannel.MessageType.switchToStreamConnection.rawValue {
                let waiter = stateLock.withLock { st -> CheckedContinuation<Void, Error>? in
                    st.cachedSwitchAck = true
                    let w = st.switchAckWaiter
                    st.switchAckWaiter = nil
                    return w
                }
                waiter?.resume()
            } else if msgType == PSCtrlChannel.MessageType.loginPinRequest.rawValue {
                failWaiters(ProviderError.sessionFailed("Console requested a 4-digit console login passcode on PSN account sign-in."))
            }
        }
    }

    private func applyAck(_ ackedCounter: UInt16) {
        stateLock.withLock { st in
            for key in Array(st.pendingOutgoing.keys) {
                // Cumulative ack: console acknowledges counters < ackedCounter
                if Int16(bitPattern: ackedCounter &- key) > 0 {
                    st.pendingOutgoing.removeValue(forKey: key)
                }
            }
        }
    }

    private func sendAck() {
        let dgram: Data = stateLock.withLock { st in
            var ackData = Data(capacity: 6)
            ackData.appendUInt16BE(st.localCounter) // ACK uses current counter without incrementing
            ackData.appendUInt16BE(st.remoteCounter)
            ackData.append(contentsOf: Self.ackTail)
            return PSSceRudpFrame(type: .ack, data: ackData).encode()
        }
        sendRaw(dgram)
    }

    private func awaitFinish(maxSeconds: TimeInterval) async -> Bool {
        let deadline = Date().addingTimeInterval(maxSeconds)
        while Date() < deadline {
            guard let dgram = try? await receiveDatagram(timeoutSeconds: min(0.5, max(0.05, deadline.timeIntervalSinceNow))) else {
                continue
            }
            for frame in PSSceRudpFrame.parseDatagram(dgram) where frame.subtype == 0xC0 {
                return true
            }
        }
        return false
    }

    private func nextLocalCounter() -> UInt16 {
        stateLock.withLock { st in
            let v = st.localCounter
            st.localCounter &+= 1
            return v
        }
    }

    private func sendRaw(_ data: Data) {
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            _ = Darwin.send(socketFD, base, raw.count, 0)
        }
    }

    private func receiveDatagram(timeoutSeconds: TimeInterval) async throws -> Data {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Data, Error>) in
            DispatchQueue.global(qos: .userInitiated).async { [socketFD] in
                let ms = max(1, Int32(timeoutSeconds * 1000))
                var pfd = pollfd(fd: socketFD, events: Int16(POLLIN), revents: 0)
                let ready = poll(&pfd, 1, ms)
                if ready <= 0 || (pfd.revents & Int16(POLLIN)) == 0 {
                    cont.resume(throwing: ProviderError.networkError("RUDP read timed out."))
                    return
                }
                var buf = [UInt8](repeating: 0, count: 4096)
                let n = recv(socketFD, &buf, buf.count, 0)
                if n > 0 {
                    cont.resume(returning: Data(buf[0 ..< n]))
                } else {
                    cont.resume(throwing: ProviderError.networkError("RUDP socket closed."))
                }
            }
        }
    }

    private func failWaiters(_ error: Error) {
        let (sidW, swW) = stateLock.withLock { st -> (CheckedContinuation<String, Error>?, CheckedContinuation<Void, Error>?) in
            let s = st.sessionIDWaiter
            let w = st.switchAckWaiter
            st.sessionIDWaiter = nil
            st.switchAckWaiter = nil
            return (s, w)
        }
        sidW?.resume(throwing: error)
        swW?.resume(throwing: error)
    }

    private static func nowMs() -> UInt64 {
        DispatchTime.now().uptimeNanoseconds / 1_000_000
    }
}

public struct PSRPHTTPResponseWithBody: Sendable {
    public let response: PSRPHTTPResponse
    public let body: Data
}
