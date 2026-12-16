import CryptoKit
import Foundation
import Testing
@testable import PrismCore
@testable import ProviderPlayStation

@Suite("ProviderPlayStation Tests")
struct ProviderPlayStationTests {
    @Test("UDP SRCH discovery packet and response parser work cleanly")
    func discoveryProbeAndParse() {
        let probe = PSNAuthAndDiscoveryClient.buildDiscoveryProbePacket(isPS5: true)
        let probeText = String(data: probe, encoding: .utf8) ?? ""
        #expect(probeText.contains("SRCH * HTTP/1.1"))
        #expect(probeText.contains("00030010"))

        let ps4Probe = String(data: PSNAuthAndDiscoveryClient.buildDiscoveryProbePacket(isPS5: false), encoding: .utf8) ?? ""
        #expect(ps4Probe.contains("00020020"))

        let wakeup = PSNAuthAndDiscoveryClient.buildWakeupPacket(credentialID: "123456", isPS5: true)
        let wakeupText = String(data: wakeup, encoding: .utf8) ?? ""
        #expect(wakeupText.contains("WAKEUP * HTTP/1.1"))
        #expect(wakeupText.contains("user-credential:123456"))

        let responseText = "HTTP/1.1 620 Server Standby\r\nhost-id:PS5AABBCC\r\nhost-name:LivingRoom-PS5\r\nhost-type:PS5\r\nhost-request-port:9295\r\n\r\n"
        let parsed = PSNAuthAndDiscoveryClient.parseDiscoveryResponse(Data(responseText.utf8), sourceAddress: "192.168.1.99")
        #expect(parsed?.hostID == "PS5AABBCC")
        #expect(parsed?.name == "LivingRoom-PS5")
        #expect(parsed?.isStandby == true)
    }

    @Test("PSRpCryptTables loads embedded 8208-byte tables with verified SHA-256")
    func rpCryptTablesLoad() throws {
        let tables = try PSRpCryptTables.loadDefault()
        #expect(tables.hmacKey.count == 16)
        #expect(tables.registKeys0.count == 512)
        #expect(tables.sessionKeysA.count == 0x70 * 0x20)
    }

    @Test("PSRpCipher AES-128-CFB128 roundtrips registration, session, and launch spec payloads")
    func rpCipherRoundtrip() throws {
        let ambassador = [UInt8](0 ..< 16)
        let cipher = PSRpCipher.forRegistration(ambassador: ambassador, keyOffset: 0x01, pin: 12_345_678)
        let plain = Data("Client-Type: test\r\nNp-AccountId: AAAAAAAAAAA=\r\n".utf8)
        let enc = cipher.encrypt(counter: 0, plaintext: plain)
        let dec = cipher.decrypt(counter: 0, ciphertext: enc)
        #expect(dec == plain)

        let nonce = [UInt8](16 ..< 32)
        let morning = [UInt8](repeating: 0x5A, count: 16)
        let sessCipher = PSRpCipher.forSession(nonce: nonce, morning: morning)
        let sample = Data("Hello PS5 Remote Play!".utf8)
        #expect(sessCipher.decrypt(counter: 4, ciphertext: sessCipher.encrypt(counter: 4, plaintext: sample)) == sample)

        let json = PSLaunchSpec.buildJSON(width: 1920, height: 1080, maxFPS: 60, bitrateKbps: 25_000, codec: .hevcHDR, handshakeKey: Data(repeating: 0x11, count: 16))
        let launchB64 = PSLaunchSpec.encrypt(json: json, cipher: sessCipher)
        #expect(!launchB64.isEmpty)
    }

    @Test("PSSecp256k1 matches known 2G vector and ECDH commutativity")
    func secp256k1AndECDH() throws {
        let two = PSSecp256k1.U256(w0: 2, w1: 0, w2: 0, w3: 0)
        let pub2G = try #require(PSSecp256k1.publicKey(forPrivateKey: two))
        let expected2GHex = "04c6047f9441ed7d6d3045406e95c07cd85c778e4b8cef3ca7abac09b95c709ee51ae168fea63dc339a3c58419466ceaeef7f632653266d0e1236431a950cfe52a"
        #expect(pub2G.map { String(format: "%02x", $0) }.joined() == expected2GHex)

        let handshakeKey = Data(repeating: 0x42, count: 16)
        let alice = PSStreamKeyExchange()
        let bob = PSStreamKeyExchange()
        let bobSig = PSStreamKeyExchange.sign(handshakeKey: handshakeKey, publicKey: bob.publicKey)
        let aliceSig = PSStreamKeyExchange.sign(handshakeKey: handshakeKey, publicKey: alice.publicKey)
        let secretA = try alice.deriveSecret(remotePublicKey: bob.publicKey, remoteSignature: bobSig, handshakeKey: handshakeKey)
        let secretB = try bob.deriveSecret(remotePublicKey: alice.publicKey, remoteSignature: aliceSig, handshakeKey: handshakeKey)
        #expect(secretA == secretB)
        #expect(secretA.count == 32)
    }

    @Test("PSGHash matches CryptoKit AES-GCM tag and PSGkCrypt signs/verifies across GMAC rotation")
    func ghashAndGkCrypt() throws {
        // Check PSGHash against CryptoKit AES-128-GCM for 12-byte nonce & empty plaintext + AAD
        let keyBytes = [UInt8](0 ..< 16)
        let nonceBytes = [UInt8](repeating: 0xAB, count: 12)
        let aad = [UInt8]("takion-gmac-test-aad".utf8)
        let sealed = try AES.GCM.seal(Data(), using: SymmetricKey(data: keyBytes), nonce: AES.GCM.Nonce(data: nonceBytes), authenticating: aad)
        let expectedTag = [UInt8](sealed.tag)

        let hashKey = PSAES128ECB.encryptBlock([UInt8](repeating: 0, count: 16), key: keyBytes)
        var ghash = PSGHash(hashKey: hashKey)
        let preCounter = nonceBytes + [0x00, 0x00, 0x00, 0x01]
        let mask = PSAES128ECB.encryptBlock(preCounter, key: keyBytes)
        ghash.update(aad)
        ghash.updateLengths(aadBits: UInt64(aad.count) * 8, ciphertextBits: 0)
        let rawTag = ghash.result()
        let actualTag = (0 ..< 16).map { rawTag[$0] ^ mask[$0] }
        #expect(actualTag == expectedTag)

        // Check PSGkCrypt keystream symmetry & GMAC verification across 45000 boundary
        let hk = Data(repeating: 0x22, count: 16)
        let secret = Data(repeating: 0x33, count: 32)
        let tx = PSGkCrypt(index: PSGkCrypt.localIndex, handshakeKey: hk, ecdhSecret: secret)
        let rx = PSGkCrypt(index: PSGkCrypt.localIndex, handshakeKey: hk, ecdhSecret: secret)

        var payload = [UInt8]("secret frame payload".utf8)
        let original = payload
        tx.transform(keyPos: 45_001, data: &payload)
        #expect(payload != original)
        rx.transform(keyPos: 45_001, data: &payload)
        #expect(payload == original)

        for kp: UInt64 in [0, 1, 45_000, 45_001, 90_001] {
            var pkt = PSTakionPackets.buildControl(tag: 0x1234, type: .dataAck, flags: 0, payload: PSTakionPackets.buildDataAck(cumulativeSequenceNumber: 7, receiveWindow: 0x19000))
            PSTakionPackets.sign(crypt: tx, datagram: &pkt, keyPos: kp)
            #expect(PSTakionPackets.verify(crypt: rx, datagram: &pkt, keyPos: kp))
        }
    }

    @Test("PSTakionMessage encodes/decodes BIG/BANG proto2 fields")
    func takionProtobufRoundtrip() throws {
        let msg = PSTakionMessage(
            type: .big,
            bigPayload: PSBigPayload(
                clientVersion: 12,
                sessionKey: "abc123session",
                launchSpec: "e30=",
                encryptedKey: Data([0, 0, 0, 0]),
                ecdhPubKey: Data(repeating: 4, count: 65),
                ecdhSig: Data(repeating: 9, count: 32)
            )
        )
        let wire = msg.encode()
        let decoded = try PSTakionMessage.decode(from: wire)
        #expect(decoded.type == PSTakionPayloadType.big.rawValue)
    }

    @Test("PSCauchyFEC recovers missing video source units and PSAudioReceiver deduplicates FEC audio")
    func cauchyFECAndAudioRecovery() {
        let k = 4
        let m = 2
        var units: [[UInt8]] = (0 ..< k).map { row in
            (0 ..< 64).map { col in UInt8((row * 37 + col * 13) & 0xFF) }
        }
        units.append([UInt8](repeating: 0, count: 64))
        units.append([UInt8](repeating: 0, count: 64))
        let original0 = units[0]
        let original2 = units[2]

        PSCauchyFEC.encode(units: &units, sourceCount: k, codingCount: m)
        units[0] = [UInt8](repeating: 0, count: 64)
        units[2] = [UInt8](repeating: 0, count: 64)
        let present = [false, true, false, true, true, true]
        #expect(PSCauchyFEC.decode(units: &units, present: present, sourceCount: k, codingCount: m))
        #expect(units[0] == original0)
        #expect(units[2] == original2)

        // Audio FEC recovery test: packet has codec 5, 2 source + 1 FEC, 4 bytes/unit
        let audioRx = PSAudioReceiver()
        var dgram = [UInt8](repeating: 0, count: 0x14 + 12)
        dgram[0] = PSTakionPacketType.audio.rawValue
        PSTakionPackets.writeU16BE(&dgram, offset: 3, 1) // frameIndex = 1
        let unitWord: UInt32 = (0 << 24) | (2 << 16) | (4 << 8) | (1 << 4) | 2
        PSTakionPackets.writeU32BE(&dgram, offset: 5, unitWord)
        dgram[9] = PSAvPacket.opusCodec
        dgram[0x13] = 0x00 // not haptics
        let av = PSAvPacket.parse(datagram: dgram)!
        var emitted: [UInt16] = []
        let payload = [UInt8](repeating: 0xAA, count: 12)
        audioRx.processPacket(av, payload: payload) { frameIdx, unit in
            emitted.append(frameIdx)
            #expect(unit.count == 4)
        }
        #expect(emitted == [0, 1, 2])
    }

    @Test("PSFeedbackEncoder encodes DualSense state, history diffs, and Takion rumble")
    func feedbackEncoder() {
        let prev = GamepadInputState()
        let curr = GamepadInputState(buttons: [.south, .start], leftTrigger: 0.5, leftStickX: 1.0, leftStickY: 1.0, isSonyController: true)
        let state = PSFeedbackEncoder.encodeState(from: curr)
        #expect(state.count == PSFeedbackEncoder.stateSize)
        #expect(state[0] == 0xA0)
        let diffs = PSFeedbackEncoder.diffHistoryEvents(from: prev, to: curr)
        #expect(diffs.contains(Data([0x80, 0x88, 0xFF]))) // Cross pressed
        #expect(diffs.contains(Data([0x80, 0xAC])))       // Options pressed
        #expect(PSFeedbackEncoder.decodeTakionRumble(Data([0x00, 0xFF, 0x80]))?.leftMotor == 1.0)
    }

    @Test("PSRemoteInputCodec encodes DualSense state and decodes rumble")
    func remoteInputCodec() {
        let payload = PSRemoteInputCodec.encodeControllerState(
            GamepadInputState(controllerIndex: 0, buttons: [.south, .guide], leftTrigger: 0.5, isSonyController: true)
        )
        #expect(payload.count == 11)
        #expect(payload[0] == 0x01)
        #expect(payload[10] == 0x01)

        let haptic = PSRemoteInputCodec.decodeRumbleFeedback(Data([0x52, 255, 0, 128, 64, 0]))
        #expect(haptic?.leftMotor == 1.0)
        #expect(haptic?.leftTrigger ?? 0 > 0.49)
    }

    @Test("PSPlusCloudClient parses cloud titles JSON")
    func parseCloudTitles() {
        let json = """
        {"data":{"cloudTitles":[{"id":"PPSA01342","name":"Demon's Souls","genre":"Action RPG"}]}}
        """
        let items = PSPlusCloudClient.parseCloudCatalog(from: Data(json.utf8))
        #expect(items.count == 1)
        #expect(items[0].title == "Demon's Souls")
        #expect(items[0].providerID == .playStationCloud)
    }

    @Test("PSPlusCloudClient filters streamingSupported catalog feeds and extracts PSN library titles")
    func parseOfficialPlusCatalogAndUserTitles() {
        let plusJSON = """
        [
          {
            "catalogKey": "D",
            "games": [
              {
                "conceptId": 10001,
                "name": "Demon's Souls",
                "imageUrl": "https://image.api.playstation.com/demons.png",
                "genre": ["ACTION", "RPG"],
                "device": ["PS5"],
                "productId": "PPSA01342_00",
                "streamingSupported": true
              },
              {
                "conceptId": 10002,
                "name": "Download Only Title",
                "device": ["PS4"],
                "productId": "CUSA00001_00",
                "streamingSupported": false
              }
            ]
          }
        ]
        """
        let parsed = PSPlusCloudClient.parsePlayStationPlusCatalog(from: Data(plusJSON.utf8), categoryLabel: "PS+ Game Catalog")
        #expect(parsed.count == 1)
        #expect(parsed[0].title == "Demon's Souls")
        #expect(parsed[0].subtitle == "PS+ Game Catalog · PS5")
        #expect(parsed[0].storefront == "Action")
        #expect(parsed[0].supportsHDR == true)
        #expect(parsed[0].metadata["launchId"] == "PPSA01342_00")

        let userTitlesJSON = """
        {"titles":[{"name":"Demon's Souls"},{"name":"Astro Bot"}]}
        """
        let played = PSPlusCloudClient.parseUserPlayedTitles(from: Data(userTitlesJSON.utf8))
        #expect(played.contains("demon's souls"))
        #expect(played.contains("astro bot"))
    }
}
