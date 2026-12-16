import Darwin
import Foundation
import PrismCore
import Security
import Synchronization
import os.log

private let punchLog = Logger(subsystem: "org.prismplay.app", category: "PSHolePunch")

// MARK: - RFC 5389 STUN Client & Port Prediction

public enum PSStunClient {
    public static let defaultServers: [(host: String, port: UInt16)] = [
        ("stun.l.google.com", 19302),
        ("stun1.l.google.com", 19302),
        ("stun.cloudflare.com", 3478),
        ("stun2.l.google.com", 19302),
    ]

    private static let magicCookie: UInt32 = 0x2112_A442
    private static let bindingRequestType: UInt16 = 0x0001
    private static let bindingResponseType: UInt16 = 0x0101
    private static let attrMappedAddress: UInt16 = 0x0001
    private static let attrXorMappedAddress: UInt16 = 0x0020

    public static func buildBindingRequest(transactionID: [UInt8]) -> Data {
        precondition(transactionID.count == 12)
        var data = Data(capacity: 20)
        data.appendUInt16BE(bindingRequestType)
        data.appendUInt16BE(0)
        data.appendUInt32BE(magicCookie)
        data.append(contentsOf: transactionID)
        return data
    }

    public static func parseBindingResponse(
        _ data: Data,
        expectedTransactionID: [UInt8]
    ) -> (ip: String, port: UInt16)? {
        guard expectedTransactionID.count == 12,
              data.count >= 20,
              data.readUInt16BE(at: 0) == bindingResponseType,
              data.readUInt32BE(at: 4) == magicCookie
        else { return nil }

        let msgLen = Int(data.readUInt16BE(at: 2))
        guard 20 + msgLen <= data.count else { return nil }
        for i in 0 ..< 12 where data[data.startIndex + 8 + i] != expectedTransactionID[i] {
            return nil
        }

        var fallbackMapped: (ip: String, port: UInt16)?
        var offset = 20
        let endOffset = 20 + msgLen
        while offset + 4 <= endOffset {
            let attrType = data.readUInt16BE(at: offset)
            let attrLen = Int(data.readUInt16BE(at: offset + 2))
            offset += 4
            guard offset + attrLen <= endOffset else { break }

            if attrType == attrXorMappedAddress && attrLen >= 8 {
                let family = data[data.startIndex + offset + 1]
                if family == 0x01 {
                    let xorPort = data.readUInt16BE(at: offset + 2) ^ UInt16(magicCookie >> 16)
                    let xorIP = data.readUInt32BE(at: offset + 4) ^ magicCookie
                    let ip = ipv4String(fromHostOrder: xorIP)
                    return (ip, xorPort)
                }
            } else if attrType == attrMappedAddress && attrLen >= 8 && fallbackMapped == nil {
                let family = data[data.startIndex + offset + 1]
                if family == 0x01 {
                    let port = data.readUInt16BE(at: offset + 2)
                    let ipVal = data.readUInt32BE(at: offset + 4)
                    fallbackMapped = (ipv4String(fromHostOrder: ipVal), port)
                }
            }

            let paddedLen = (attrLen + 3) & ~3
            offset += paddedLen
        }
        return fallbackMapped
    }

    public static func predictPorts(mappedPortsInOrder: [UInt16], predictionCount: Int = 3) -> [UInt16] {
        guard let first = mappedPortsInOrder.first else { return [] }
        guard mappedPortsInOrder.count >= 2 else { return [first] }
        let p0 = Int(first)
        let p1 = Int(mappedPortsInOrder[1])
        if p0 == p1 {
            return [first]
        }

        var ports: [UInt16] = [first, mappedPortsInOrder[1]]
        let step = p1 - p0
        if step != 0 && abs(step) <= 64 {
            for k in 1 ... predictionCount {
                let candidate = p1 + (k * step)
                if candidate > 0 && candidate <= 65_535 {
                    let port = UInt16(candidate)
                    if !ports.contains(port) {
                        ports.append(port)
                    }
                }
            }
        }
        return ports
    }

    public static func probeSTUN(
        socketFD: Int32,
        servers: [(host: String, port: UInt16)] = defaultServers,
        timeoutSeconds: TimeInterval = 2.0
    ) async -> [(ip: String, port: UInt16)] {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                struct ResolvedTarget: @unchecked Sendable {
                    let index: Int
                    let sockaddr: sockaddr_in
                    let txID: [UInt8]
                }

                let group = DispatchGroup()
                let resolvedTargets = Mutex<[ResolvedTarget]>([])

                for (idx, srv) in servers.enumerated() {
                    group.enter()
                    DispatchQueue.global(qos: .userInitiated).async {
                        defer { group.leave() }
                        var hints = addrinfo(
                            ai_flags: 0,
                            ai_family: AF_INET,
                            ai_socktype: SOCK_DGRAM,
                            ai_protocol: IPPROTO_UDP,
                            ai_addrlen: 0,
                            ai_canonname: nil,
                            ai_addr: nil,
                            ai_next: nil
                        )
                        var infoPtr: UnsafeMutablePointer<addrinfo>?
                        guard getaddrinfo(srv.host, "\(srv.port)", &hints, &infoPtr) == 0,
                              let info = infoPtr
                        else { return }
                        defer { freeaddrinfo(info) }

                        if let aiAddr = info.pointee.ai_addr {
                            var sin = sockaddr_in()
                            memcpy(&sin, aiAddr, min(MemoryLayout<sockaddr_in>.size, Int(info.pointee.ai_addrlen)))
                            var tx = [UInt8](repeating: 0, count: 12)
                            _ = SecRandomCopyBytes(kSecRandomDefault, 12, &tx)
                            resolvedTargets.withLock {
                                $0.append(ResolvedTarget(index: idx, sockaddr: sin, txID: tx))
                            }
                        }
                    }
                }
                _ = group.wait(timeout: .now() + 1.0)
                let targets = resolvedTargets.withLock { $0.sorted { $0.index < $1.index } }
                guard !targets.isEmpty else {
                    continuation.resume(returning: [])
                    return
                }

                for t in targets {
                    let pkt = buildBindingRequest(transactionID: t.txID)
                    var addr = t.sockaddr
                    pkt.withUnsafeBytes { raw in
                        guard let base = raw.baseAddress else { return }
                        withUnsafePointer(to: &addr) {
                            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                                _ = sendto(socketFD, base, raw.count, 0, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
                            }
                        }
                    }
                }

                var matchedByIndex: [Int: (ip: String, port: UInt16)] = [:]
                let deadline = Date().addingTimeInterval(timeoutSeconds)
                var recvBuf = [UInt8](repeating: 0, count: 512)

                while Date() < deadline && matchedByIndex.count < targets.count {
                    let remMs = max(1, Int32(deadline.timeIntervalSinceNow * 1000))
                    var pfd = pollfd(fd: socketFD, events: Int16(POLLIN), revents: 0)
                    guard poll(&pfd, 1, remMs) > 0, (pfd.revents & Int16(POLLIN)) != 0 else { break }

                    var senderAddr = sockaddr_in()
                    var senderLen = socklen_t(MemoryLayout<sockaddr_in>.size)
                    let n = withUnsafeMutablePointer(to: &senderAddr) {
                        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                            recvfrom(socketFD, &recvBuf, recvBuf.count, 0, sa, &senderLen)
                        }
                    }
                    guard n >= 20 else { continue }
                    let pktData = Data(recvBuf[0 ..< n])
                    for t in targets where matchedByIndex[t.index] == nil {
                        if let mapped = parseBindingResponse(pktData, expectedTransactionID: t.txID) {
                            matchedByIndex[t.index] = mapped
                            break
                        }
                    }
                }

                let ordered = targets.compactMap { matchedByIndex[$0.index] }
                continuation.resume(returning: ordered)
            }
        }
    }

    /// Detects the active outbound IPv4 LAN address via UDP routing lookup (with `getifaddrs` fallback).
    public static func detectLocalIPv4() -> String {
        let probeFD = socket(AF_INET, SOCK_DGRAM, 0)
        if probeFD >= 0 {
            defer { close(probeFD) }
            var remote = sockaddr_in()
            remote.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            remote.sin_family = sa_family_t(AF_INET)
            remote.sin_port = UInt16(53).bigEndian
            if inet_pton(AF_INET, "8.8.8.8", &remote.sin_addr) == 1 {
                let ok = withUnsafePointer(to: &remote) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                        connect(probeFD, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
                    }
                }
                if ok == 0 {
                    var local = sockaddr_in()
                    var localLen = socklen_t(MemoryLayout<sockaddr_in>.size)
                    let sockOK = withUnsafeMutablePointer(to: &local) {
                        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                            getsockname(probeFD, sa, &localLen)
                        }
                    }
                    if sockOK == 0, let ip = ipv4String(fromInAddr: local.sin_addr), ip != "0.0.0.0" {
                        return ip
                    }
                }
            }
        }
        return "127.0.0.1"
    }

    public static func isPrivateIPv4(_ ip: String) -> Bool {
        let parts = ip.split(separator: ".").compactMap { UInt8($0) }
        guard parts.count == 4 else { return false }
        if parts[0] == 10 { return true }
        if parts[0] == 172 && (16 ... 31).contains(parts[1]) { return true }
        if parts[0] == 192 && parts[1] == 168 { return true }
        if parts[0] == 169 && parts[1] == 254 { return true }
        if parts[0] == 127 { return true }
        return false
    }

    static func ipv4String(fromHostOrder addr: UInt32) -> String {
        let b0 = (addr >> 24) & 0xFF
        let b1 = (addr >> 16) & 0xFF
        let b2 = (addr >> 8) & 0xFF
        let b3 = addr & 0xFF
        return "\(b0).\(b1).\(b2).\(b3)"
    }

    static func ipv4HostOrder(from ip: String) -> UInt32? {
        var addr = in_addr()
        guard inet_pton(AF_INET, ip, &addr) == 1 else { return nil }
        return UInt32(bigEndian: addr.s_addr)
    }

    static func ipv4String(fromInAddr addr: in_addr) -> String? {
        var copy = addr
        var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        guard inet_ntop(AF_INET, &copy, &buf, socklen_t(INET_ADDRSTRLEN)) != nil else { return nil }
        return buf.withUnsafeBytes { String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self) }
    }
}

// MARK: - 88-byte Connectivity Check Packet Codec

public struct PSHolePunchPacket: Equatable, Sendable {
    public static let size = 88

    public let isResponse: Bool
    public let senderHashedId: Data
    public let receiverHashedId: Data
    public let senderSid: UInt16
    public let receiverSid: UInt16
    public let requestId: Data
    public let mappedIP: String?
    public let mappedPort: UInt16?

    public init(
        isResponse: Bool,
        senderHashedId: Data,
        receiverHashedId: Data,
        senderSid: UInt16,
        receiverSid: UInt16,
        requestId: Data,
        mappedIP: String? = nil,
        mappedPort: UInt16? = nil
    ) {
        self.isResponse = isResponse
        self.senderHashedId = senderHashedId.prefix(20)
        self.receiverHashedId = receiverHashedId.prefix(20)
        self.senderSid = senderSid
        self.receiverSid = receiverSid
        self.requestId = requestId.prefix(5)
        self.mappedIP = mappedIP
        self.mappedPort = mappedPort
    }

    public func encode() -> [UInt8] {
        var buf = [UInt8](repeating: 0, count: Self.size)
        buf[0] = isResponse ? 0x07 : 0x06

        let sh = Array(senderHashedId.prefix(20))
        for i in 0 ..< sh.count { buf[0x04 + i] = sh[i] }

        let rh = Array(receiverHashedId.prefix(20))
        for i in 0 ..< rh.count { buf[0x24 + i] = rh[i] }

        buf[0x44] = UInt8(senderSid >> 8)
        buf[0x45] = UInt8(senderSid & 0xFF)
        buf[0x46] = UInt8(receiverSid >> 8)
        buf[0x47] = UInt8(receiverSid & 0xFF)

        let req = Array(requestId.prefix(5))
        for i in 0 ..< req.count { buf[0x4B + i] = req[i] }

        if isResponse, let ipStr = mappedIP, let port = mappedPort,
           let ipHost = PSStunClient.ipv4HostOrder(from: ipStr)
        {
            let mask32 = (UInt32(senderSid) << 16) | UInt32(receiverSid)
            let xorIP = ipHost ^ mask32
            buf[0x50] = UInt8((xorIP >> 24) & 0xFF)
            buf[0x51] = UInt8((xorIP >> 16) & 0xFF)
            buf[0x52] = UInt8((xorIP >> 8) & 0xFF)
            buf[0x53] = UInt8(xorIP & 0xFF)

            let xorPort = port ^ senderSid
            buf[0x54] = UInt8(xorPort >> 8)
            buf[0x55] = UInt8(xorPort & 0xFF)
        }

        return buf
    }

    public static func decode(_ bytes: [UInt8]) -> PSHolePunchPacket? {
        guard bytes.count >= Self.size else { return nil }
        guard (bytes[0] == 0x06 || bytes[0] == 0x07),
              bytes[1] == 0, bytes[2] == 0, bytes[3] == 0
        else { return nil }

        let isResp = (bytes[0] == 0x07)
        let sHashed = Data(bytes[0x04 ..< 0x18])
        let rHashed = Data(bytes[0x24 ..< 0x38])
        let sSid = (UInt16(bytes[0x44]) << 8) | UInt16(bytes[0x45])
        let rSid = (UInt16(bytes[0x46]) << 8) | UInt16(bytes[0x47])
        let reqId = Data(bytes[0x4B ..< 0x50])

        var ipOut: String?
        var portOut: UInt16?
        if isResp {
            let rawIP = (UInt32(bytes[0x50]) << 24)
                | (UInt32(bytes[0x51]) << 16)
                | (UInt32(bytes[0x52]) << 8)
                | UInt32(bytes[0x53])
            let mask32 = (UInt32(sSid) << 16) | UInt32(rSid)
            let xorPort = (UInt16(bytes[0x54]) << 8) | UInt16(bytes[0x55])
            ipOut = PSStunClient.ipv4String(fromHostOrder: rawIP ^ mask32)
            portOut = xorPort ^ sSid
        }

        return PSHolePunchPacket(
            isResponse: isResp,
            senderHashedId: sHashed,
            receiverHashedId: rHashed,
            senderSid: sSid,
            receiverSid: rSid,
            requestId: reqId,
            mappedIP: ipOut,
            mappedPort: portOut
        )
    }
}

// MARK: - UDP NAT Hole Puncher

public struct PSPunchedPath: Sendable {
    public let socketFD: Int32
    public let localIP: String
    public let localPort: UInt16
    public let remoteIP: String
    public let remotePort: UInt16
    public let remoteSid: UInt16
    public let remoteHashedId: Data
}

public actor PSHolePuncher {
    private let session: PSNRemotePlaySession
    private let accountIDString: String
    private let clientSid: UInt16
    private let clientHashedId: Data
    private var nextReqId: Int = 1
    private var seenOfferReqIds: Set<Int> = []

    public init(session: PSNRemotePlaySession, accountIDString: String) {
        self.session = session
        self.accountIDString = accountIDString
        self.clientSid = UInt16.random(in: 1 ... UInt16.max)
        var hid = [UInt8](repeating: 0, count: 20)
        _ = SecRandomCopyBytes(kSecRandomDefault, 20, &hid)
        self.clientHashedId = Data(hid)
    }

    public func punchPath(pathLabel: String) async throws -> PSPunchedPath {
        // 1. Open and bind UDP socket to ephemeral local port
        let fd = socket(AF_INET, SOCK_DGRAM, 0)
        guard fd >= 0 else {
            throw ProviderError.networkError("Unable to open UDP socket for PlayStation \(pathLabel) hole punching.")
        }
        var shouldCloseOnError = true
        defer {
            if shouldCloseOnError {
                close(fd)
            }
        }

        var bindAddr = sockaddr_in()
        bindAddr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        bindAddr.sin_family = sa_family_t(AF_INET)
        bindAddr.sin_addr.s_addr = in_addr_t(INADDR_ANY)
        bindAddr.sin_port = 0
        let boundOK = withUnsafePointer(to: &bindAddr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                bind(fd, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard boundOK == 0 else {
            throw ProviderError.networkError("Failed to bind local UDP socket for PlayStation \(pathLabel).")
        }

        var actualAddr = sockaddr_in()
        var actualLen = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &actualAddr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                getsockname(fd, sa, &actualLen)
            }
        }
        let localPort = UInt16(bigEndian: actualAddr.sin_port)
        let localIP = PSStunClient.detectLocalIPv4()

        // Run parallel STUN discovery to build STUN / STATIC / LOCAL candidates
        let stunMapped = await PSStunClient.probeSTUN(socketFD: fd)
        let publicIP = stunMapped.first?.ip
        var clientCandidates: [PSSessionCandidate] = []
        if let pubIP = publicIP {
            let predictedPorts = PSStunClient.predictPorts(mappedPortsInOrder: stunMapped.map(\.port))
            for port in predictedPorts where port != localPort {
                clientCandidates.append(PSSessionCandidate(type: "STUN", addr: pubIP, port: Int(port)))
            }
            clientCandidates.append(PSSessionCandidate(type: "STATIC", addr: pubIP, port: Int(localPort)))
        }
        let localCandidate = PSSessionCandidate(type: "LOCAL", addr: localIP, port: Int(localPort))
        clientCandidates.append(localCandidate)
        let staticCandidate = PSSessionCandidate(type: "STATIC", addr: publicIP ?? localIP, port: Int(localPort))

        // 2. Wait for console's OFFER with a new reqId, respond with RESULT
        let consoleOffer = try await session.awaitMessage(timeoutSeconds: 30) { msg in
            msg.action == "OFFER"
        }
        // Check duplicate offers cleanly
        var activeOffer = consoleOffer
        while seenOfferReqIds.contains(activeOffer.reqId) {
            try? await session.sendResult(reqId: activeOffer.reqId)
            activeOffer = try await session.awaitMessage(timeoutSeconds: 30) { msg in
                msg.action == "OFFER"
            }
        }
        seenOfferReqIds.insert(activeOffer.reqId)

        guard let remoteReq = activeOffer.connRequest,
              let remoteHashedId = Data(base64Encoded: remoteReq.localHashedId),
              !remoteReq.candidate.isEmpty
        else {
            throw ProviderError.sessionFailed("PS5 \(pathLabel) OFFER did not include any reachable candidates.")
        }
        let remoteSid = UInt16(truncatingIfNeeded: remoteReq.sid)
        try await session.sendResult(reqId: activeOffer.reqId)

        // 3. Send client OFFER and await matching RESULT (answering any stray OFFERs cleanly)
        let offerReqId = nextReqId
        nextReqId += 1
        let clientOffer = PSSessionMessageBody(
            action: "OFFER",
            reqId: offerReqId,
            error: 0,
            connRequest: PSSessionConnRequest(
                sid: Int(clientSid),
                peerSid: Int(remoteSid),
                skey: Data(repeating: 0, count: 16).base64EncodedString(),
                natType: 2,
                candidate: clientCandidates,
                defaultRouteMacAddr: "",
                localPeerAddr: PSSessionPeerAddr(accountId: accountIDString, platform: "REMOTE_PLAY"),
                localHashedId: clientHashedId.base64EncodedString()
            )
        )
        try await session.sendMessage(clientOffer)

        while true {
            let msg = try await session.awaitMessage(timeoutSeconds: 15) { m in
                (m.action == "RESULT" && m.reqId == offerReqId) || m.action == "OFFER"
            }
            if msg.action == "OFFER" {
                try? await session.sendResult(reqId: msg.reqId)
                continue
            }
            if msg.error != 0 {
                throw ProviderError.sessionFailed("PS5 rejected NAT offer for \(pathLabel) (error \(msg.error)).")
            }
            break
        }

        // 4. Probe console candidates over UDP until first verified match
        let selected = try await probeAndSelectCandidate(
            socketFD: fd,
            candidates: remoteReq.candidate,
            remoteSid: remoteSid,
            remoteHashedId: remoteHashedId,
            pathLabel: pathLabel
        )
        punchLog.info("PSN \(pathLabel) hole punch selected \(selected.type) \(selected.addr):\(selected.port)")

        // 5. Send ACCEPT naming selected candidate + which of our addresses console should target
        let acceptReqId = nextReqId
        nextReqId += 1
        let isLocal = selected.type == "LOCAL" || PSStunClient.isPrivateIPv4(selected.addr)
        let preferredSelf = isLocal ? localCandidate : staticCandidate
        let acceptedCandidate = PSSessionCandidate(
            type: selected.type,
            addr: selected.addr,
            mappedAddr: preferredSelf.addr,
            port: selected.port,
            mappedPort: preferredSelf.port
        )
        let acceptBody = PSSessionMessageBody(
            action: "ACCEPT",
            reqId: acceptReqId,
            error: 0,
            connRequest: PSSessionConnRequest(
                sid: Int(clientSid),
                peerSid: Int(remoteSid),
                skey: Data(repeating: 0, count: 16).base64EncodedString(),
                natType: 0,
                candidate: [acceptedCandidate],
                defaultRouteMacAddr: "",
                localPeerAddr: PSSessionPeerAddr(accountId: accountIDString, platform: "REMOTE_PLAY"),
                localHashedId: ""
            )
        )
        try await session.sendMessage(acceptBody)

        // 6. Wait for console's ACCEPT and acknowledge with RESULT (skipping/acking any duplicate OFFERs)
        while true {
            let msg = try await session.awaitMessage(timeoutSeconds: 15) { m in
                m.action == "ACCEPT" || m.action == "OFFER"
            }
            try? await session.sendResult(reqId: msg.reqId)
            if msg.action == "ACCEPT" {
                break
            }
        }

        // 7. Answer any trailing connectivity probes until 1s passes cleanly
        await answerTrailingChecks(
            socketFD: fd,
            remoteSid: remoteSid,
            remoteHashedId: remoteHashedId,
            silenceSeconds: 1.0
        )

        // Connect the punched UDP socket directly to the selected remote candidate
        var targetAddr = sockaddr_in()
        targetAddr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        targetAddr.sin_family = sa_family_t(AF_INET)
        targetAddr.sin_port = UInt16(selected.port).bigEndian
        guard inet_pton(AF_INET, selected.addr, &targetAddr.sin_addr) == 1 else {
            throw ProviderError.networkError("Invalid selected console IPv4 address \(selected.addr).")
        }
        let connRes = withUnsafePointer(to: &targetAddr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                connect(fd, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard connRes == 0 else {
            throw ProviderError.networkError("Failed connecting punched UDP socket to \(selected.addr):\(selected.port).")
        }

        shouldCloseOnError = false
        return PSPunchedPath(
            socketFD: fd,
            localIP: localIP,
            localPort: localPort,
            remoteIP: selected.addr,
            remotePort: UInt16(selected.port),
            remoteSid: remoteSid,
            remoteHashedId: remoteHashedId
        )
    }

    private func probeAndSelectCandidate(
        socketFD: Int32,
        candidates initialCandidates: [PSSessionCandidate],
        remoteSid: UInt16,
        remoteHashedId: Data,
        pathLabel: String
    ) async throws -> PSSessionCandidate {
        let localSid = clientSid
        let localHid = clientHashedId

        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                var candidates = initialCandidates
                var derivedCount = 0
                var roundReqIDs: [Data] = []

                func sendProbe(to cand: PSSessionCandidate, reqId: Data) {
                    var addr = sockaddr_in()
                    addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
                    addr.sin_family = sa_family_t(AF_INET)
                    addr.sin_port = UInt16(cand.port).bigEndian
                    guard inet_pton(AF_INET, cand.addr, &addr.sin_addr) == 1 else { return }
                    let pkt = PSHolePunchPacket(
                        isResponse: false,
                        senderHashedId: localHid,
                        receiverHashedId: remoteHashedId,
                        senderSid: localSid,
                        receiverSid: remoteSid,
                        requestId: reqId
                    ).encode()
                    pkt.withUnsafeBytes { raw in
                        guard let base = raw.baseAddress else { return }
                        withUnsafePointer(to: &addr) {
                            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                                _ = sendto(socketFD, base, raw.count, 0, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
                            }
                        }
                    }
                }

                var recvBuf = [UInt8](repeating: 0, count: 512)
                for _ in 0 ..< 20 {
                    var req = [UInt8](repeating: 0, count: 5)
                    _ = SecRandomCopyBytes(kSecRandomDefault, 5, &req)
                    let reqData = Data(req)
                    roundReqIDs.append(reqData)
                    for cand in candidates {
                        sendProbe(to: cand, reqId: reqData)
                    }

                    let sliceEnd = Date().addingTimeInterval(0.5)
                    while Date() < sliceEnd {
                        let remMs = max(1, Int32(sliceEnd.timeIntervalSinceNow * 1000))
                        var pfd = pollfd(fd: socketFD, events: Int16(POLLIN), revents: 0)
                        let ready = poll(&pfd, 1, remMs)
                        if ready <= 0 { break }
                        guard (pfd.revents & Int16(POLLIN)) != 0 else { break }

                        var sender = sockaddr_in()
                        var senderLen = socklen_t(MemoryLayout<sockaddr_in>.size)
                        let n = withUnsafeMutablePointer(to: &sender) {
                            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                                recvfrom(socketFD, &recvBuf, recvBuf.count, 0, sa, &senderLen)
                            }
                        }
                        guard n >= PSHolePunchPacket.size,
                              let decoded = PSHolePunchPacket.decode(Array(recvBuf[0 ..< n])),
                              let srcIP = PSStunClient.ipv4String(fromInAddr: sender.sin_addr)
                        else { continue }

                        let srcPort = Int(UInt16(bigEndian: sender.sin_port))
                        if !decoded.isResponse {
                            // Answer console connectivity probe and record DERIVED peer-reflexive candidate
                            let reply = PSHolePunchPacket(
                                isResponse: true,
                                senderHashedId: localHid,
                                receiverHashedId: remoteHashedId,
                                senderSid: localSid,
                                receiverSid: remoteSid,
                                requestId: decoded.requestId,
                                mappedIP: srcIP,
                                mappedPort: UInt16(srcPort)
                            ).encode()
                            reply.withUnsafeBytes { raw in
                                guard let base = raw.baseAddress else { return }
                                withUnsafePointer(to: &sender) {
                                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                                        _ = sendto(socketFD, base, raw.count, 0, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
                                    }
                                }
                            }
                            if !candidates.contains(where: { $0.addr == srcIP && $0.port == srcPort }),
                               derivedCount < 3
                            {
                                derivedCount += 1
                                let derived = PSSessionCandidate(type: "DERIVED", addr: srcIP, port: srcPort)
                                candidates.append(derived)
                                sendProbe(to: derived, reqId: reqData)
                            }
                        } else if roundReqIDs.contains(decoded.requestId) {
                            if let matched = candidates.first(where: { $0.addr == srcIP && $0.port == srcPort }) {
                                continuation.resume(returning: matched)
                                return
                            }
                            continuation.resume(returning: PSSessionCandidate(type: "DERIVED", addr: srcIP, port: srcPort))
                            return
                        }
                    }
                }

                continuation.resume(
                    throwing: ProviderError.networkError(
                        "Unable to punch a direct UDP path to your PlayStation 5 (\(pathLabel)). Both networks may use strict symmetric NAT."
                    )
                )
            }
        }
    }

    private func answerTrailingChecks(
        socketFD: Int32,
        remoteSid: UInt16,
        remoteHashedId: Data,
        silenceSeconds: TimeInterval
    ) async {
        let localSid = clientSid
        let localHid = clientHashedId
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                var recvBuf = [UInt8](repeating: 0, count: 512)
                let overallLimit = Date().addingTimeInterval(2.5)
                var lastCheckAt = Date()

                while Date() < overallLimit {
                    let silenceRemaining = silenceSeconds - Date().timeIntervalSince(lastCheckAt)
                    if silenceRemaining <= 0 { break }
                    let waitMs = max(10, Int32(silenceRemaining * 1000))
                    var pfd = pollfd(fd: socketFD, events: Int16(POLLIN), revents: 0)
                    let ready = poll(&pfd, 1, waitMs)
                    if ready <= 0 || (pfd.revents & Int16(POLLIN)) == 0 { break }

                    var sender = sockaddr_in()
                    var senderLen = socklen_t(MemoryLayout<sockaddr_in>.size)
                    let n = withUnsafeMutablePointer(to: &sender) {
                        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                            recvfrom(socketFD, &recvBuf, recvBuf.count, 0, sa, &senderLen)
                        }
                    }
                    guard n >= PSHolePunchPacket.size,
                          let decoded = PSHolePunchPacket.decode(Array(recvBuf[0 ..< n])),
                          !decoded.isResponse,
                          let srcIP = PSStunClient.ipv4String(fromInAddr: sender.sin_addr)
                    else { continue }

                    lastCheckAt = Date()
                    let srcPort = UInt16(bigEndian: sender.sin_port)
                    let reply = PSHolePunchPacket(
                        isResponse: true,
                        senderHashedId: localHid,
                        receiverHashedId: remoteHashedId,
                        senderSid: localSid,
                        receiverSid: remoteSid,
                        requestId: decoded.requestId,
                        mappedIP: srcIP,
                        mappedPort: srcPort
                    ).encode()
                    reply.withUnsafeBytes { raw in
                        guard let base = raw.baseAddress else { return }
                        withUnsafePointer(to: &sender) {
                            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                                _ = sendto(socketFD, base, raw.count, 0, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
                            }
                        }
                    }
                }
                continuation.resume()
            }
        }
    }
}
