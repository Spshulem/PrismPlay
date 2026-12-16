import Foundation
import os.log
import PrismCore
import PrismMedia
import Synchronization

private nonisolated let psStreamLog = Logger(subsystem: "org.prismplay", category: "PlayStationStream")

/// Clean-room MIT DualSense / DualShock HID controller wire codec & adaptive feedback decoder.
public enum PSRemoteInputCodec {
    public static func encodeControllerState(_ state: GamepadInputState) -> Data {
        var packet = Data(capacity: 24)
        packet.append(0x01) // Report ID
        packet.append(UInt8(state.controllerIndex & 0x03))
        var buttons = state.buttons.rawValue.littleEndian
        withUnsafeBytes(of: &buttons) { packet.append(contentsOf: $0) }
        packet.append(UInt8(min(max((state.leftStickX + 1.0) * 127.5, 0), 255)))
        packet.append(UInt8(min(max((1.0 - state.leftStickY) * 127.5, 0), 255)))
        packet.append(UInt8(min(max((state.rightStickX + 1.0) * 127.5, 0), 255)))
        packet.append(UInt8(min(max((1.0 - state.rightStickY) * 127.5, 0), 255)))
        packet.append(UInt8(min(max(state.leftTrigger * 255.0, 0), 255)))
        packet.append(UInt8(min(max(state.rightTrigger * 255.0, 0), 255)))
        packet.append(state.isSonyController ? 0x01 : 0x00)
        return packet
    }

    public static func decodeRumbleFeedback(_ data: Data) -> HapticCommand? {
        guard data.count >= 6, data[0] == 0x52 else { return nil }
        let left = Float(data[1]) / 255.0
        let right = Float(data[2]) / 255.0
        let lTrig = Float(data[3]) / 255.0
        let rTrig = Float(data[4]) / 255.0
        return HapticCommand(
            controllerIndex: Int(data[5] & 0x03),
            leftMotor: left,
            rightMotor: right,
            leftTrigger: lTrig,
            rightTrigger: rTrig
        )
    }
}

/// Complete clean-room MIT PS5 Remote Play stream coordinator:
/// `/sie/ps5/rp/sess/init` -> `/sie/ps5/rp/sess/ctrl` -> Takion v12 (`BIG`/`BANG`, `GKCrypt`,
/// `STREAMINFO`, Cauchy FEC Annex-B VideoToolbox video, Opus AudioToolbox audio, and DualSense feedback).
public final nonisolated class PlayStationStreamTransport: PSTakionDelegate, @unchecked Sendable {
    private enum ConnectionMode {
        case lan(hostAddress: String, port: Int, registeredConsole: PSRegisteredConsole)
        case psn(consoleDuid: String, accountID: PSAccountID, accessTokenProvider: @Sendable () async throws -> String)
    }

    private let mode: ConnectionMode
    private let quality: StreamQualityConfig
    private let videoSink: any VideoFrameSink
    private let decoder: PrismDirectVideoDecoder

    private let streamOptions: (width: Int, height: Int, fps: Int, bitrateKbps: Int, codec: PSRPStreamingCodec)
    private let secrets = PSSessionSecrets.generate()
    private let keyExchange = PSStreamKeyExchange()

    private var psnSession: PSNRemotePlaySession?
    private var rudpChannel: PSSceRudpChannel?
    private var ctrlChannel: PSCtrlChannel?
    private var takion: PSTakionConnection?
    private var feedbackSender: PSFeedbackSender?
    private var videoReceiver: PSVideoReceiver?
    private let audioReceiver = PSAudioReceiver()
    private var audioPlayer: PrismOpusAudioPlayer?
    private var periodicTask: Task<Void, Never>?

    private struct Waiters {
        var bangContinuation: CheckedContinuation<PSBangPayload, Error>?
        var streamInfoContinuation: CheckedContinuation<PSStreamInfoPayload, Error>?
        var cachedBang: PSBangPayload?
        var cachedStreamInfo: PSStreamInfoPayload?
        var terminalError: Error?
        var hapticsHandler: (@Sendable (HapticCommand) -> Void)?
        var disconnectHandler: (@Sendable (String?) -> Void)?
        var remoteCrypt: PSGkCrypt?
        var timestampNs: Int64 = 0
        var lastMetricsUpdateNs: UInt64 = 0
        var framesInWindow: Double = 0
        var stopped = false
    }

    private let stateLock = Mutex(Waiters())

    public init(
        hostAddress: String,
        port: Int,
        registeredConsole: PSRegisteredConsole,
        quality: StreamQualityConfig,
        videoSink: any VideoFrameSink
    ) {
        self.mode = .lan(
            hostAddress: hostAddress,
            port: port > 0 ? port : 9295,
            registeredConsole: registeredConsole
        )
        self.quality = quality
        self.videoSink = videoSink
        self.streamOptions = PSLaunchSpec.clampStreamOptions(for: quality)
        let directCodec: DirectVideoCodec = (self.streamOptions.codec == .avc) ? .h264 : .hevc
        self.decoder = PrismDirectVideoDecoder(codec: directCodec, sink: videoSink)
    }

    public init(
        psnConsoleDuid: String,
        accountID: PSAccountID,
        accessTokenProvider: @escaping @Sendable () async throws -> String,
        quality: StreamQualityConfig,
        videoSink: any VideoFrameSink
    ) {
        self.mode = .psn(
            consoleDuid: psnConsoleDuid,
            accountID: accountID,
            accessTokenProvider: accessTokenProvider
        )
        self.quality = quality
        self.videoSink = videoSink
        self.streamOptions = PSLaunchSpec.clampStreamOptions(for: quality)
        let directCodec: DirectVideoCodec = (self.streamOptions.codec == .avc) ? .h264 : .hevc
        self.decoder = PrismDirectVideoDecoder(codec: directCodec, sink: videoSink)
    }

    public func start(
        hapticsHandler: @escaping @Sendable (HapticCommand) -> Void,
        disconnectHandler: (@Sendable (String?) -> Void)? = nil
    ) async throws {
        stateLock.withLock {
            $0.hapticsHandler = hapticsHandler
            $0.disconnectHandler = disconnectHandler
            $0.stopped = false
        }

        let sessionCipher: PSRpCipher
        let sessionID: String
        let conn: PSTakionConnection

        switch mode {
        case let .lan(hostAddress, port, registeredConsole):
            // 1. Session request -> nonce & session cipher
            let nonce = try await PSSessionRequestClient.requestNonce(
                host: hostAddress,
                port: port,
                registeredConsole: registeredConsole
            )
            sessionCipher = PSRpCipher.forSession(
                nonce: nonce,
                morning: [UInt8](registeredConsole.rpKey)
            )

            // 2. Ctrl channel -> sessionId + feature enables
            let ctrl = try await PSCtrlChannel.connect(
                host: hostAddress,
                port: port,
                registeredConsole: registeredConsole,
                cipher: sessionCipher,
                secrets: secrets,
                codec: streamOptions.codec
            )
            self.ctrlChannel = ctrl
            sessionID = try await ctrl.waitForSessionId(timeoutSeconds: 10)
            try await ctrl.enableFeatures(dualSense: true)

            // 3. Takion v12 handshake on UDP 9296
            conn = PSTakionConnection(host: hostAddress, port: 9296, delegate: self)

        case let .psn(consoleDuid, accountID, accessTokenProvider):
            let psn = PSNRemotePlaySession(consoleDuid: consoleDuid, accessTokenProvider: accessTokenProvider)
            self.psnSession = psn
            do {
                let started = try await psn.start(timeoutSeconds: 30)
                let puncher = PSHolePuncher(session: psn, accountIDString: started.numericAccountId)

                // Punch ctrl UDP path
                let ctrlPath = try await puncher.punchPath(pathLabel: "ctrl")
                let rudp = PSSceRudpChannel(socketFD: ctrlPath.socketFD) { reason in
                    disconnectHandler?(reason)
                }
                self.rudpChannel = rudp

                // Registration over PSN (no PIN) via SCE RUDP
                let (regReq, regCipher) = PSRegistrationClient.buildPSNRegistrationRequest(
                    hostHeader: ctrlPath.localIP,
                    data1: started.data1,
                    data2: started.data2,
                    customData1First16: started.customData1First16,
                    accountID: accountID
                )
                let regResult = try await rudp.performHTTPExchange(request: regReq, waitForFinish: true)
                guard regResult.response.statusCode == 200 else {
                    throw ProviderError.sessionFailed(
                        PSRPHostErrorMapper.message(
                            forReasonCode: regResult.response.applicationReason,
                            operation: "PSN Registration"
                        )
                    )
                }
                let decryptedReg = regCipher.decrypt(counter: 0, ciphertext: regResult.body)
                let registeredConsole = try PSRegistrationClient.parseDecryptedResponse(decryptedReg)

                // Session init over SCE RUDP (retrying on 0x80108b10 busy)
                let sessReq = PSSessionRequestClient.buildRequest(
                    host: ctrlPath.remoteIP,
                    port: Int(ctrlPath.remotePort),
                    registeredConsole: registeredConsole
                )
                var nonce: [UInt8]?
                for attempt in 0 ..< 10 {
                    let sessResult = try await rudp.performHTTPExchange(request: sessReq, waitForFinish: true)
                    if sessResult.response.statusCode == 200 {
                        nonce = try PSSessionRequestClient.parseNonceResponse(sessResult.response)
                        break
                    }
                    if sessResult.response.applicationReason == 0x8010_8b10 && attempt < 9 {
                        try await Task.sleep(for: .seconds(1))
                        continue
                    }
                    throw ProviderError.sessionFailed(
                        PSRPHostErrorMapper.message(
                            forReasonCode: sessResult.response.applicationReason,
                            operation: "PSN Session Init"
                        )
                    )
                }
                guard let validNonce = nonce else {
                    throw ProviderError.sessionFailed("Timed out waiting for Remote Play availability on console.")
                }

                sessionCipher = PSRpCipher.forSession(
                    nonce: validNonce,
                    morning: [UInt8](registeredConsole.rpKey)
                )

                // Ctrl request over SCE RUDP (stays open, no FINISH)
                let ctrlReq = PSCtrlChannel.buildRequest(
                    host: ctrlPath.remoteIP,
                    port: Int(ctrlPath.remotePort),
                    registeredConsole: registeredConsole,
                    cipher: sessionCipher,
                    secrets: secrets,
                    codec: streamOptions.codec
                )
                let ctrlResult = try await rudp.performHTTPExchange(request: ctrlReq, waitForFinish: false)
                guard ctrlResult.response.statusCode == 200 else {
                    throw ProviderError.sessionFailed(
                        PSRPHostErrorMapper.message(
                            forReasonCode: ctrlResult.response.applicationReason,
                            operation: "PSN Ctrl Channel"
                        )
                    )
                }
                var remoteCounter: UInt64 = 0
                if let srvB64 = ctrlResult.response.header("RP-Server-Type"),
                   let encSrv = Data(base64Encoded: srvB64)
                {
                    _ = sessionCipher.decrypt(counter: remoteCounter, ciphertext: encSrv)
                    remoteCounter += 1
                }

                rudp.startCtrlLoop(cipher: sessionCipher, initialRemoteCryptCounter: remoteCounter)
                sessionID = try await rudp.waitForSessionId(timeoutSeconds: 12)
                rudp.enableFeatures(dualSense: true)

                // Punch data UDP path, switch console to stream socket, then run Takion
                let dataPath = try await puncher.punchPath(pathLabel: "data")
                do {
                    try await rudp.switchToStreamConnection()
                } catch {
                    Darwin.close(dataPath.socketFD)
                    throw error
                }
                conn = PSTakionConnection(connectedUDPFD: dataPath.socketFD, delegate: self)
            } catch {
                stop()
                throw error
            }
        }

        self.takion = conn
        try await conn.connectAndHandshake()

        // 4. Launch spec + BIG -> wait for BANG -> ECDH + GKCrypt
        let launchJSON = PSLaunchSpec.buildJSON(
            width: streamOptions.width,
            height: streamOptions.height,
            maxFPS: streamOptions.fps,
            bitrateKbps: streamOptions.bitrateKbps,
            codec: streamOptions.codec,
            handshakeKey: secrets.handshakeKey
        )
        let encryptedSpec = PSLaunchSpec.encrypt(json: launchJSON, cipher: sessionCipher)
        let ecdhSig = PSStreamKeyExchange.sign(handshakeKey: secrets.handshakeKey, publicKey: keyExchange.publicKey)
        let big = PSTakionMessage(
            type: .big,
            bigPayload: PSBigPayload(
                clientVersion: 12,
                sessionKey: sessionID,
                launchSpec: encryptedSpec,
                encryptedKey: Data(repeating: 0, count: 4),
                ecdhPubKey: keyExchange.publicKey,
                ecdhSig: ecdhSig
            )
        )
        await conn.sendMessage(type: .protobuf, data: big.encode(), maxChunkData: 1180)

        let bang = try await awaitBang(timeoutSeconds: 6)
        guard bang.versionAccepted, bang.encryptedKeyAccepted,
              let remotePub = bang.ecdhPubKey,
              let remoteSig = bang.ecdhSig
        else {
            throw ProviderError.sessionFailed("PS5 rejected Takion stream setup (BANG refused).")
        }

        let sharedSecret = try keyExchange.deriveSecret(
            remotePublicKey: remotePub,
            remoteSignature: remoteSig,
            handshakeKey: secrets.handshakeKey
        )
        let localCrypt = PSGkCrypt(index: PSGkCrypt.localIndex, handshakeKey: secrets.handshakeKey, ecdhSecret: sharedSecret)
        let remoteCrypt = PSGkCrypt(index: PSGkCrypt.remoteIndex, handshakeKey: secrets.handshakeKey, ecdhSecret: sharedSecret)
        stateLock.withLock { $0.remoteCrypt = remoteCrypt }
        conn.setCrypt(local: localCrypt, remote: remoteCrypt)

        // 5. STREAMINFO -> prepare video profiles & Opus audio player -> STREAMINFOACK + CONTROLLERCONNECTION
        let streamInfo = try await awaitStreamInfo(timeoutSeconds: 6)
        let profiles = streamInfo.resolutions.map {
            PSVideoReceiver.StreamProfile(width: Int($0.width), height: Int($0.height), videoHeader: $0.videoHeader)
        }
        let codecName = streamOptions.codec == .avc ? "H264" : (streamOptions.codec == .hevcHDR ? "HEVC Main10" : "HEVC")
        let targetFPS = streamOptions.fps
        let isHDR = streamOptions.codec == .hevcHDR
        let targetBitrateMbps = Double(streamOptions.bitrateKbps) / 1000.0

        self.videoReceiver = PSVideoReceiver(
            profiles: profiles,
            onFrame: { [weak self] accessUnit, profile, _ in
                guard let self else { return }
                let (tsNs, fpsEstimate) = self.stateLock.withLock { st -> (Int64, Double?) in
                    let stepNs: Int64 = targetFPS >= 60 ? 16_666_667 : 33_333_333
                    st.timestampNs &+= stepNs
                    st.framesInWindow += 1
                    let now = DispatchTime.now().uptimeNanoseconds
                    if st.lastMetricsUpdateNs == 0 {
                        st.lastMetricsUpdateNs = now
                        return (st.timestampNs, Double(targetFPS))
                    }
                    let elapsedSec = Double(now &- st.lastMetricsUpdateNs) / 1_000_000_000.0
                    if elapsedSec >= 0.5 {
                        let fps = st.framesInWindow / elapsedSec
                        st.framesInWindow = 0
                        st.lastMetricsUpdateNs = now
                        return (st.timestampNs, fps)
                    }
                    return (st.timestampNs, nil)
                }
                self.decoder.decodeAccessUnit(accessUnit, timestampNs: tsNs)
                if let fpsEstimate {
                    self.videoSink.updateStreamMetrics { metrics in
                        metrics.width = profile.width
                        metrics.height = profile.height
                        metrics.fps = fpsEstimate
                        metrics.targetFPS = targetFPS
                        metrics.codecName = codecName
                        metrics.is10Bit = isHDR
                        metrics.isHDR = isHDR
                        metrics.bitrateMbps = targetBitrateMbps
                    }
                }
            },
            onCorrupt: { [weak conn] first, last in
                guard let conn else { return }
                let corruptMsg = PSTakionMessage(
                    type: .corruptFrame,
                    corruptPayload: PSCorruptFramePayload(start: UInt32(first), end: UInt32(last))
                )
                Task {
                    await conn.sendMessage(type: .protobuf, data: corruptMsg.encode())
                }
            }
        )

        let audioFmt = PSAudioFormat.parse(streamInfo.audioHeader)
        let player = PrismOpusAudioPlayer(
            sampleRate: audioFmt?.sampleRate ?? 48_000,
            channels: audioFmt?.channels ?? 2,
            frameSize: audioFmt?.frameSize ?? 480
        )
        try? player.start()
        self.audioPlayer = player

        await conn.sendMessage(type: .protobuf, data: PSTakionMessage(type: .streamInfoAck).encode())
        await conn.sendMessage(
            type: .protobuf,
            data: PSTakionMessage(
                type: .controllerConnection,
                controllerConnectionPayload: PSControllerConnectionPayload(
                    controllerID: nil,
                    connected: true,
                    controllerType: .dualSense
                )
            ).encode()
        )

        let sender = PSFeedbackSender(takion: conn)
        self.feedbackSender = sender
        sender.start()
        conn.silenceTimeoutSeconds = 5.0
        startPeriodicLoop()
        psStreamLog.info("PS5 Remote Play Takion stream active (\(self.streamOptions.width)x\(self.streamOptions.height)@\(self.streamOptions.fps))")
    }

    public func sendControllerReport(_ state: GamepadInputState) {
        feedbackSender?.update(state)
    }

    public func stopAndEnterRestMode() async {
        if let ctrlChannel {
            await ctrlChannel.sendStandby()
            try? await Task.sleep(for: .milliseconds(180))
        } else if let rudpChannel {
            rudpChannel.sendStandby()
            try? await Task.sleep(for: .milliseconds(180))
        }
        stop()
    }

    public func stop() {
        let alreadyStopped = stateLock.withLock { st -> Bool in
            let was = st.stopped
            st.stopped = true
            st.bangContinuation?.resume(throwing: CancellationError())
            st.bangContinuation = nil
            st.streamInfoContinuation?.resume(throwing: CancellationError())
            st.streamInfoContinuation = nil
            return was
        }
        guard !alreadyStopped else { return }

        periodicTask?.cancel()
        periodicTask = nil
        feedbackSender?.stop()
        feedbackSender = nil

        if let conn = takion {
            var payload = PSTakionMessage(type: .disconnect)
            payload.disconnectPayload = PSDisconnectPayload(reason: "Client Disconnecting")
            Task {
                await conn.sendMessage(type: .protobuf, data: payload.encode())
                conn.close()
            }
        }
        takion = nil
        if let ctrl = ctrlChannel {
            Task { await ctrl.close() }
        }
        ctrlChannel = nil
        rudpChannel?.close()
        rudpChannel = nil
        if let psn = psnSession {
            Task { await psn.leave() }
        }
        psnSession = nil
        audioPlayer?.stop()
        audioPlayer = nil
        decoder.invalidate()
    }

    // MARK: - PSTakionDelegate

    public func takionDidReceiveData(type: PSTakionDataType, data: Data) {
        switch type {
        case .protobuf:
            guard let msg = try? PSTakionMessage.decode(from: data) else { return }
            switch msg.type {
            case PSTakionPayloadType.bang.rawValue:
                if let bang = msg.bangPayload {
                    let cont = stateLock.withLock { st -> CheckedContinuation<PSBangPayload, Error>? in
                        if let c = st.bangContinuation {
                            st.bangContinuation = nil
                            return c
                        }
                        st.cachedBang = bang
                        return nil
                    }
                    cont?.resume(returning: bang)
                }
            case PSTakionPayloadType.streamInfo.rawValue:
                if let info = msg.streamInfoPayload {
                    let cont = stateLock.withLock { st -> CheckedContinuation<PSStreamInfoPayload, Error>? in
                        if let c = st.streamInfoContinuation {
                            st.streamInfoContinuation = nil
                            return c
                        }
                        st.cachedStreamInfo = info
                        return nil
                    }
                    cont?.resume(returning: info)
                }
            case PSTakionPayloadType.disconnect.rawValue:
                let reason = msg.disconnectPayload?.reason ?? "Console ended Remote Play session."
                failWaiters(with: ProviderError.sessionFailed(reason))
                let handler = stateLock.withLock { $0.disconnectHandler }
                handler?(reason)
            default:
                break
            }
        case .rumble:
            if let haptic = PSFeedbackEncoder.decodeTakionRumble(data) {
                let handler = stateLock.withLock { $0.hapticsHandler }
                handler?(haptic)
            }
        case .padInfo, .triggerEffects:
            break
        }
    }

    public func takionDidReceiveAVPacket(_ datagram: [UInt8], keyPos: UInt64) {
        guard let remoteCrypt = stateLock.withLock({ $0.remoteCrypt }),
              let av = PSAvPacket.parse(datagram: datagram)
        else { return }

        var copy = datagram
        remoteCrypt.transform(keyPos: keyPos + UInt64(PSGkCrypt.blockSize), data: &copy, range: av.payloadOffset ..< copy.count)
        let payload = Array(copy[av.payloadOffset...])

        if av.isVideo {
            videoReceiver?.onPacket(av, unitData: payload)
        } else {
            audioReceiver.processPacket(av, payload: payload) { [weak self] _, opusUnit in
                self?.audioPlayer?.enqueueOpusPacket(opusUnit)
            }
        }
    }

    public func takionDidClose(reason: String?) {
        if let reason {
            failWaiters(with: ProviderError.sessionFailed(reason))
            let handler = stateLock.withLock { $0.disconnectHandler }
            handler?(reason)
        }
    }

    // MARK: - Helpers

    private func awaitBang(timeoutSeconds: TimeInterval) async throws -> PSBangPayload {
        try await withCheckedThrowingContinuation { cont in
            enum Immediate {
                case value(PSBangPayload)
                case error(Error)
                case waiting
            }
            let immediate: Immediate = stateLock.withLock { st in
                if let cached = st.cachedBang {
                    st.cachedBang = nil
                    return .value(cached)
                }
                if let err = st.terminalError {
                    return .error(err)
                }
                st.bangContinuation = cont
                return .waiting
            }
            switch immediate {
            case let .value(val):
                cont.resume(returning: val)
            case let .error(err):
                cont.resume(throwing: err)
            case .waiting:
                Task { [weak self] in
                    try? await Task.sleep(for: .seconds(timeoutSeconds))
                    let pending = self?.stateLock.withLock { st -> CheckedContinuation<PSBangPayload, Error>? in
                        let c = st.bangContinuation
                        st.bangContinuation = nil
                        return c
                    }
                    pending?.resume(throwing: ProviderError.sessionFailed("Timed out waiting for PS5 BANG response."))
                }
            }
        }
    }

    private func awaitStreamInfo(timeoutSeconds: TimeInterval) async throws -> PSStreamInfoPayload {
        try await withCheckedThrowingContinuation { cont in
            enum Immediate {
                case value(PSStreamInfoPayload)
                case error(Error)
                case waiting
            }
            let immediate: Immediate = stateLock.withLock { st in
                if let cached = st.cachedStreamInfo {
                    st.cachedStreamInfo = nil
                    return .value(cached)
                }
                if let err = st.terminalError {
                    return .error(err)
                }
                st.streamInfoContinuation = cont
                return .waiting
            }
            switch immediate {
            case let .value(val):
                cont.resume(returning: val)
            case let .error(err):
                cont.resume(throwing: err)
            case .waiting:
                Task { [weak self] in
                    try? await Task.sleep(for: .seconds(timeoutSeconds))
                    let pending = self?.stateLock.withLock { st -> CheckedContinuation<PSStreamInfoPayload, Error>? in
                        let c = st.streamInfoContinuation
                        st.streamInfoContinuation = nil
                        return c
                    }
                    pending?.resume(throwing: ProviderError.sessionFailed("Timed out waiting for PS5 STREAMINFO response."))
                }
            }
        }
    }

    private func failWaiters(with error: Error) {
        let (bangCont, infoCont) = stateLock.withLock { st -> (CheckedContinuation<PSBangPayload, Error>?, CheckedContinuation<PSStreamInfoPayload, Error>?) in
            if st.terminalError == nil {
                st.terminalError = error
            }
            let b = st.bangContinuation
            let s = st.streamInfoContinuation
            st.bangContinuation = nil
            st.streamInfoContinuation = nil
            return (b, s)
        }
        bangCont?.resume(throwing: error)
        infoCont?.resume(throwing: error)
    }

    private func startPeriodicLoop() {
        periodicTask?.cancel()
        periodicTask = Task { [weak self] in
            var ticks = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(200))
                guard let self, let conn = self.takion else { return }
                let stopped = self.stateLock.withLock { $0.stopped }
                if stopped { return }
                if let snap = self.videoReceiver?.takePacketStatsSnapshot() {
                    conn.sendCongestion(received: snap.received, lost: snap.lost)
                }
                ticks += 1
                if ticks >= 5 {
                    ticks = 0
                    await conn.sendMessage(type: .protobuf, data: PSTakionMessage(type: .heartbeat).encode())
                }
            }
        }
    }
}
