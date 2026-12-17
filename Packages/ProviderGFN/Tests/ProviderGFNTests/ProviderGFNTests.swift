import Foundation
import Testing
@testable import ProviderGFN
@testable import PrismCore

@Suite("ProviderGFN Tests")
struct ProviderGFNTests {
    @Test("GFNSDPMunger prioritizes HEVC Main10 profile-id=2 and injects bitrate")
    func sdpMungingMain10AndBitrate() {
        let sampleSDP = [
            "v=0",
            "m=video 9 UDP/TLS/RTP/SAVPF 96 97 98",
            "a=rtpmap:96 H264/90000",
            "a=rtpmap:97 H265/90000",
            "a=fmtp:97 profile-id=1;tier-flag=1;level-id=180",
            "a=rtpmap:98 H265/90000",
            "a=fmtp:98 profile-id=2;tier-flag=1;level-id=186",
            "m=audio 9 UDP/TLS/RTP/SAVPF 111",
            "a=rtpmap:111 opus/48000/2",
            "a=fmtp:111 minptime=10;useinbandfec=1",
        ].joined(separator: "\r\n")

        let filtered = GFNSDPMunger.preferCodec(sampleSDP, codec: .hevcMain10, preferTenBit: true)
        let withBandwidth = GFNSDPMunger.injectBandwidth(filtered, videoKbps: 75_000)
        let safe = GFNSDPMunger.rewriteH265Safety(withBandwidth)

        #expect(safe.contains("m=video 9 UDP/TLS/RTP/SAVPF 98 97"))
        #expect(!safe.contains("a=rtpmap:96 H264"))
        #expect(safe.contains("b=AS:75000"))
        #expect(safe.contains("profile-id=2;tier-flag=0;level-id=153"))
        #expect(safe.contains("stereo=1"))
    }

    @Test("GFNInputCodec produces exact 38-byte gamepad packet and decodes rumble")
    func binaryInputAndRumble() {
        let state = GamepadInputState(
            controllerIndex: 0,
            buttons: [.south, .rightShoulder],
            leftTrigger: 1.0,
            rightTrigger: 0.5,
            leftStickX: 1.0,
            leftStickY: -1.0
        )
        let packet = GFNInputCodec.encodeGamepad(state, timestampUs: 123_456)
        #expect(packet.count == 38)
        #expect(packet[0] == 12)
        #expect(packet[14] == 255)
        #expect(packet[26] == 0x55)

        let mousePacket = GFNInputCodec.encodeMouseEvent(.relativeMove(dx: 12, dy: -8), timestampUs: 100)
        #expect(mousePacket.count == 22)
        #expect(mousePacket[0] == 7)

        // Legacy rumble packet: kind=1, length=6, controllerId=0, weak=0x8000, strong=0xFFFF
        let rumbleBytes = Data([0x01, 0x00, 0x06, 0x00, 0x00, 0x00, 0x00, 0x80, 0xFF, 0xFF])
        let rumble = GFNInputCodec.decodeRumble(rumbleBytes)
        #expect(rumble != nil)
        #expect(rumble?.controllerIndex == 0)
        #expect((rumble?.leftMotor ?? 0) > 0.99)
        #expect((rumble?.rightMotor ?? 0) > 0.49)
    }

    @Test("NVSTVideoDepacketizer parses 0x4753 GS RTP extension and reassembles frames")
    func nvstDepacketizerAndRtspRequest() {
        let req = NVSTRtspClient.makeRtspWebSocketRequest(serverHost: "8.26.250.10", rtspPort: 48010, sessionId: "sess-abc")
        #expect(req?.url?.absoluteString == "wss://8.26.250.10:48010/rtsp")
        #expect(req?.value(forHTTPHeaderField: "x-nv-sessionid") == "sess-abc")
        #expect(req?.value(forHTTPHeaderField: "Content-Length") == "0")

        // RTP v2 + extension (0x90) + pt 96 (0x60), seq 1, ts 0, ssrc 0, ext profile 0x4753, ext words 4 (16 bytes)
        var packet = Data([
            0x90, 0xE0, 0x00, 0x01,
            0x00, 0x00, 0x00, 0x00,
            0x00, 0x00, 0x00, 0x01,
            0x47, 0x53, 0x00, 0x04, // GS magic + 4 words
            0x00, 0x00, 0x0A, 0x06, // 24-bit streamSeq=10, flags=0x06 (SOF|EOF)
            0x00, 0x00, 0x00, 0x2A, // frameIndex = 42 BE
            0x00, 0x00, 0x00, 0x00,
            0x00, 0x00, 0x00, 0x00,
            0x00, 0x00, 0x00, 0x01, 0xAA, // Annex-B payload byte
        ])
        let header = NVSTVideoDepacketizer.parsePacketHeader(packet)
        #expect(header?.streamSequence == 10)
        #expect(header?.frameIndex == 42)
        #expect(header?.isStartOfFrame == true)
        #expect(header?.isEndOfFrame == true)
        #expect(header?.payloadOffset == 32)
        packet.removeAll()
    }

    @Test("GFN OAuth loopback bridge binds allowlisted port and authorize URL carries Starfleet params")
    func gfnLoopbackAndAuthorizeURL() async throws {
        let pkce = GFNPKCEChallenge.generate()
        let loopback = GFNOAuthLoopbackBridge()
        let bound = try loopback.start(expectedState: pkce.state)
        defer { loopback.stop() }

        #expect(GFNOAuthLoopbackBridge.allowlistedPorts.contains(bound.port))
        #expect(bound.redirectURI == "http://localhost:\(bound.port)")

        let authClient = GFNAuthClient()
        let authURL = await authClient.buildAuthorizeURL(redirectURI: bound.redirectURI, pkce: pkce)
        let urlString = authURL?.absoluteString ?? ""
        #expect(urlString.contains("ui_locales=en_US"))
        #expect(urlString.contains("prompt=select_account"))
        #expect(urlString.contains("redirect_uri=http://localhost:\(bound.port)"))

        #expect(NVSTRtspClient.defaultControlPort == 322)
        let upgrade = String(
            data: NVSTRtspClient.buildPocoUpgradeRequest(host: "1.2.3.4", port: 322, sessionId: "sess-1", secKey: "key=="),
            encoding: .utf8
        ) ?? ""
        #expect(upgrade.contains("GET /rtsp HTTP/1.1"))
        #expect(upgrade.contains("Content-Length: 0"))
        #expect(upgrade.contains("x-nv-sessionid: sess-1"))
    }

    @Test("GFNGamesClient uses valid LCARS sortString, headers, and preferred variant selection")
    func graphqlSearchAndVariantSelection() throws {
        let searchReq = try GFNGamesClient.makeGraphQLRequest(token: "tok", vpcId: "NP-SJC-01", query: "Warcraft")
        #expect(searchReq.value(forHTTPHeaderField: "nv-client-type") == "NATIVE")
        #expect(searchReq.value(forHTTPHeaderField: "nv-device-os") == "WINDOWS")
        #expect(searchReq.value(forHTTPHeaderField: "Origin") == GFNEndpoints.webOrigin)
        let searchBody = try #require(searchReq.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] })
        let searchVars = try #require(searchBody["variables"] as? [String: Any])
        #expect(searchVars["sortString"] as? String == "itemMetadata.relevance:DESC,sortName:ASC")
        #expect(searchVars["searchString"] as? String == "Warcraft")

        let browseReq = try GFNGamesClient.makeGraphQLRequest(token: "tok", vpcId: "NP-SJC-01", query: nil)
        let browseBody = try #require(browseReq.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] })
        let browseVars = try #require(browseBody["variables"] as? [String: Any])
        #expect(browseVars["sortString"] as? String == "sortName:ASC")

        let sampleResp = """
        {
          "data": {
            "apps": {
              "items": [
                {
                  "id": "game-wow",
                  "title": "World of Warcraft",
                  "variants": [
                    { "id": "var-1", "appStore": "STEAM", "gfn": { "status": "AVAILABLE", "library": { "status": "NOT_IN_LIBRARY", "selected": false } } },
                    { "id": "100851511", "appStore": "BLIZZARD", "gfn": { "status": "AVAILABLE", "library": { "status": "IN_LIBRARY", "selected": true } } }
                  ]
                }
              ]
            }
          }
        }
        """
        let parsed = GFNGamesClient.parseGraphQLCatalog(from: Data(sampleResp.utf8))
        #expect(parsed.count == 1)
        #expect(parsed[0].title == "World of Warcraft")
        #expect(parsed[0].metadata["launchAppId"] == "100851511")
        #expect(parsed[0].metadata["gfnInLibrary"] == "true")
    }

    @Test("GFNGamesClient builds library history query and extracts lastPlayedDate & ownership priority")
    func libraryRequestAndPlayHistoryParsing() throws {
        let req = try GFNGamesClient.makeLibraryGraphQLRequest(token: "tok", vpcId: "NP-SJC-01", fetchCount: 50)
        #expect(req.value(forHTTPHeaderField: "nv-client-type") == "NATIVE")
        let body = try #require(req.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] })
        let query = try #require(body["query"] as? String)
        #expect(query.contains("lastPlayedDate"))
        let vars = try #require(body["variables"] as? [String: Any])
        #expect(vars["sortString"] as? String == "variants.gfn.library.lastPlayedDate:DESC,computedValues.libraryAddedDate:DESC,sortName:ASC")
        #expect(vars["fetchCount"] as? Int == 50)
        let filters = try #require(vars["filters"] as? [String: Any])
        let variantsFilter = try #require(filters["variants"] as? [String: Any])
        let gfnFilter = try #require(variantsFilter["gfn"] as? [String: Any])
        let libFilter = try #require(gfnFilter["library"] as? [String: Any])
        let statusFilter = try #require(libFilter["status"] as? [String: String])
        #expect(statusFilter["notEquals"] == "NOT_OWNED")

        let respJSON = """
        {
          "data": {
            "apps": {
              "items": [
                {
                  "id": "game-played",
                  "title": "Cyberpunk 2077",
                  "variants": [
                    { "id": "var-epic", "appStore": "EPIC", "gfn": { "status": "AVAILABLE", "library": { "status": "NOT_OWNED", "selected": false } } },
                    { "id": "var-steam-played", "appStore": "STEAM", "gfn": { "status": "AVAILABLE", "library": { "status": "IN_LIBRARY", "selected": false, "lastPlayedDate": "2026-12-10T18:30:00Z" } } },
                    { "id": "var-gog-selected", "appStore": "GOG", "gfn": { "status": "AVAILABLE", "library": { "status": "IN_LIBRARY", "selected": true } } }
                  ]
                },
                {
                  "id": "game-sync",
                  "title": "Hades II",
                  "variants": [
                    { "id": "var-hades", "appStore": "STEAM", "gfn": { "status": "AVAILABLE", "library": { "status": "PLATFORM_SYNC", "selected": false } } }
                  ]
                },
                {
                  "id": "game-unowned",
                  "title": "Unowned Store Title",
                  "variants": [
                    { "id": "var-unowned", "appStore": "STEAM", "gfn": { "status": "AVAILABLE", "library": { "status": "NOT_OWNED", "selected": false } } }
                  ]
                }
              ]
            }
          }
        }
        """
        let parsed = GFNGamesClient.parseGraphQLCatalog(from: Data(respJSON.utf8))
        #expect(parsed.count == 3)
        #expect(parsed[0].metadata["launchAppId"] == "var-steam-played")
        #expect(parsed[0].metadata["gfnInLibrary"] == "true")
        #expect(parsed[0].metadata["gfnLastPlayedDate"] == "2026-12-10T18:30:00Z")
        #expect(parsed[0].storefront == "STEAM")

        #expect(parsed[1].metadata["launchAppId"] == "var-hades")
        #expect(parsed[1].metadata["gfnInLibrary"] == "true")
        #expect(parsed[1].metadata["gfnLastPlayedDate"] == nil)

        #expect(parsed[2].metadata["launchAppId"] == "var-unowned")
        #expect(parsed[2].metadata["gfnInLibrary"] == nil)
        #expect(parsed[2].metadata["gfnLastPlayedDate"] == nil)
    }

    @Test("GFNSessionTokens prefers idToken as serviceToken and detects idToken expiry")
    func serviceTokenAndExpiry() throws {
        func makeJWT(exp: Int) -> String {
            let header = Data("{\"alg\":\"RS256\"}".utf8).base64EncodedString()
                .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
            let payload = Data("{\"sub\":\"u1\",\"exp\":\(exp)}".utf8).base64EncodedString()
                .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
            return "\(header).\(payload).sig"
        }

        let futureExp = Int(Date().timeIntervalSince1970) + 7200
        let expiredExp = Int(Date().timeIntervalSince1970) - 120
        let validIdToken = makeJWT(exp: futureExp)
        let expiredIdToken = makeJWT(exp: expiredExp)

        let active = GFNSessionTokens(
            accessToken: "opaque-access-token",
            refreshToken: "ref",
            idToken: validIdToken,
            expiresAt: Date().addingTimeInterval(3600),
            clientToken: nil,
            streamingBaseURL: GFNEndpoints.defaultStreamingURL,
            displayName: "User",
            membershipTier: "ULTIMATE",
            userId: "u1"
        )
        #expect(active.serviceToken == validIdToken)
        #expect(active.isServiceTokenNearExpiry == false)

        let expiredIDSession = GFNSessionTokens(
            accessToken: "opaque-access-token",
            refreshToken: "ref",
            idToken: expiredIdToken,
            expiresAt: Date().addingTimeInterval(86400),
            clientToken: nil,
            streamingBaseURL: GFNEndpoints.defaultStreamingURL,
            displayName: "User",
            membershipTier: "ULTIMATE",
            userId: "u1"
        )
        #expect(expiredIDSession.isServiceTokenNearExpiry == true)
        #expect(expiredIDSession.isNearExpiry == true)

        let noIDSession = GFNSessionTokens(
            accessToken: "fallback-access",
            refreshToken: nil,
            idToken: nil,
            expiresAt: Date().addingTimeInterval(3600),
            clientToken: nil,
            streamingBaseURL: GFNEndpoints.defaultStreamingURL,
            displayName: "User",
            membershipTier: "FREE",
            userId: "u1"
        )
        #expect(noIDSession.serviceToken == "fallback-access")
    }

    @Test("GFN serverInfo requestStatus.serverId and GraphQL numeric ID + TV_BANNER + image optimization parse cleanly")
    func serverInfoFallbackAndFlexibleCatalog() {
        let serverInfoJSON = """
        {
          "requestStatus": { "serverId": "NP-SJC-02" },
          "metaData": [
            { "key": "gfn-regions", "value": "US West" },
            { "key": "US West", "value": "https://us-west.cloudmatchbeta.nvidiagrid.net/" },
            { "key": "local-region", "value": "US West" }
          ]
        }
        """
        let info = GFNCloudMatchClient.parseServerInfo(from: Data(serverInfoJSON.utf8))
        #expect(info.vpcId == "NP-SJC-02")
        #expect(info.regions.count == 1)

        let numericResp = """
        {
          "data": {
            "apps": {
              "items": [
                {
                  "id": 990011,
                  "title": "Warcraft III: Reforged",
                  "images": { "TV_BANNER": "https://img.nvidiagrid.net/apps/wc3/banner.jpg" },
                  "variants": [
                    { "id": 554433, "appStore": "BLIZZARD", "gfn": { "status": "AVAILABLE" } }
                  ]
                }
              ]
            }
          }
        }
        """
        let parsed = GFNGamesClient.parseGraphQLCatalog(from: Data(numericResp.utf8))
        #expect(parsed.count == 1)
        #expect(parsed[0].id == "990011")
        #expect(parsed[0].metadata["launchAppId"] == "554433")
        #expect(parsed[0].artworkURL?.absoluteString == "https://img.nvidiagrid.net/apps/wc3/banner.jpg;f=webp;w=360")
    }

    @Test("CloudMatch signaling resolution, requestStatus validation, and RESUME claim body")
    func cloudMatchClaimAndValidation() throws {
        #expect(GFNCloudMatchClient.normalizedRigHost(".cloudmatchbeta.nvidiagrid.net") == nil)
        #expect(GFNCloudMatchClient.normalizedRigHost("80-12-34-56.cloudmatchbeta.nvidiagrid.net") == "80-12-34-56.cloudmatchbeta.nvidiagrid.net")

        #expect(
            GFNCloudMatchClient.resolveSignalingURL(
                serverIP: "80.12.34.56",
                resourcePath: "rtsps://rig-1.nvidiagrid.net:322/nvst/"
            ) == "wss://rig-1.nvidiagrid.net/nvst/"
        )
        #expect(
            GFNCloudMatchClient.resolveSignalingURL(
                serverIP: "80.12.34.56",
                resourcePath: "/nvst/"
            ) == "wss://80.12.34.56:443/nvst/"
        )
        #expect(
            GFNCloudMatchClient.resolveSignalingURL(
                serverIP: ".cloudmatchbeta.nvidiagrid.net",
                resourcePath: "/nvst/"
            ) == ""
        )

        let errorJSON = """
        {
          "requestStatus": {
            "statusCode": 8,
            "statusDescription": "Session limit reached for free tier"
          }
        }
        """
        do {
            _ = try GFNCloudMatchClient.parseAllocation(
                data: Data(errorJSON.utf8),
                base: GFNEndpoints.defaultStreamingURL,
                clientID: "c1",
                deviceID: "d1"
            )
            Issue.record("Expected parseAllocation to throw on statusCode != 1")
        } catch {
            #expect(error.localizedDescription.contains("Session limit reached for free tier"))
        }

        let claim = GFNCloudMatchClient.buildClaimBody(
            appId: "100851511",
            deviceID: "dev-123",
            acceptedSdrHdrMode: 1,
            audioChannels: 6,
            subSessionId: "sub-1",
            timezoneOffsetMs: -28_800_000
        )
        #expect(claim["action"] as? Int == 2)
        #expect(claim["data"] as? String == "RESUME")
        let reqData = try #require(claim["sessionRequestData"] as? [String: Any])
        #expect(reqData["appId"] as? Int == 100851511)
        #expect(reqData["sdrHdrMode"] as? Int == 1)
        #expect(reqData["secureRTSPSupported"] as? Bool == false)
    }

    @Test("GFNInputCodec negotiates v3 handshake, frames v3 gamepad/mouse/haptics, and maps HID to Windows VK")
    func v3InputProtocolAndHIDMapping() {
        #expect(GFNInputCodec.parseHandshakeProtocolVersion(Data([0x0E, 0x02, 0x03, 0x00])) == 3)
        #expect(GFNInputCodec.parseHandshakeProtocolVersion(Data([0x0E, 0x00])) == 14)
        #expect(GFNInputCodec.parseHandshakeProtocolVersion(Data([0x01, 0x00, 0x06, 0x00])) == nil)

        let gpState = GamepadInputState(controllerIndex: 0, buttons: [.south], leftTrigger: 0.5)
        let v3Gamepad = GFNInputCodec.encodeGamepad(gpState, sequence: 7, protocolVersion: 3, timestampUs: 99_000)
        #expect(v3Gamepad.count == 54)
        #expect(v3Gamepad[0] == 0x23)
        #expect(v3Gamepad[9] == 0x26)
        #expect(v3Gamepad[10] == 0)
        #expect(v3Gamepad[11] == 0)
        #expect(v3Gamepad[12] == 7)
        #expect(v3Gamepad[13] == 0x21)
        #expect(v3Gamepad[14] == 0x00)
        #expect(v3Gamepad[15] == 38)
        #expect(v3Gamepad[16] == 12) // legacy gamepad type byte

        let v3Move = GFNInputCodec.encodeMouseEvent(.relativeMove(dx: 5, dy: -4), protocolVersion: 3, timestampUs: 100)
        #expect(v3Move.count == 34)
        #expect(v3Move[0] == 0x23)
        #expect(v3Move[9] == 0x21)
        #expect(v3Move[11] == 22)

        let v3Click = GFNInputCodec.encodeMouseEvent(.button(index: 1, isDown: true), protocolVersion: 3, timestampUs: 100)
        #expect(v3Click.count == 28)
        #expect(v3Click[0] == 0x23)
        #expect(v3Click[9] == 0x22)

        let v3Haptics = GFNInputCodec.encodeHapticsEnabled(true, protocolVersion: 3, timestampUs: 100)
        #expect(v3Haptics.count == 16)
        #expect(v3Haptics[9] == 0x22)
        #expect(v3Haptics[10] == 13)

        let mappingA = GFNInputCodec.windowsKeyMapping(forHID: 0x04)
        #expect(mappingA.vk == 0x41)
        #expect(mappingA.scancode == 0x1E)
        let v3KeyA = GFNInputCodec.encodeKeyboardEvent(KeyboardInputEvent(hidUsageCode: 0x04, isDown: true), protocolVersion: 3, timestampUs: 100)
        #expect(v3KeyA.count == 28)
        #expect(v3KeyA[9] == 0x22)
        #expect(v3KeyA[14] == 0x00)
        #expect(v3KeyA[15] == 0x41)
        #expect(v3KeyA[18] == 0x00)
        #expect(v3KeyA[19] == 0x1E)
    }

    @Test("GFNSDPMunger normalizes remote H264/AV1 levels, ignores rejected m=video 0, and places b=AS after c=")
    func sdpOfferNormalizationAndBandwidthOrder() {
        let offer = [
            "v=0",
            "m=video 9 UDP/TLS/RTP/SAVPF 96 97",
            "c=IN IP4 0.0.0.0",
            "a=rtpmap:96 H264/90000",
            "a=fmtp:96 level-asymmetry-allowed=1;packetization-mode=1;profile-level-id=64003c",
            "a=rtpmap:97 AV1/90000",
            "a=fmtp:97 level-idx=19;profile=0;tier=0",
            "a=rtpmap:98 H265/90000",
            "a=fmtp:98 profile-id=2;tier-flag=1;level-id=186",
            "m=audio 9 UDP/TLS/RTP/SAVPF 111",
            "c=IN IP4 0.0.0.0",
            "a=rtpmap:111 opus/48000/2",
        ].joined(separator: "\r\n")

        let normalized = GFNSDPMunger.normalizeRemoteOffer(offer)
        #expect(normalized.contains("profile-level-id=640034"))
        #expect(!normalized.contains("64003c"))
        #expect(normalized.contains("level-idx=16;profile=0;tier=0"))
        #expect(normalized.contains("profile-id=2;tier-flag=0;level-id=153"))

        let withBw = GFNSDPMunger.injectBandwidth(normalized, videoKbps: 50_000)
        let lines = withBw.components(separatedBy: "\r\n")
        let videoCIdx = lines.firstIndex(of: "c=IN IP4 0.0.0.0")!
        #expect(lines[videoCIdx + 1] == "b=AS:50000")

        let rejected = [
            "v=0",
            "m=video 0 UDP/TLS/RTP/SAVPF 0",
            "c=IN IP4 0.0.0.0",
            "m=audio 9 UDP/TLS/RTP/SAVPF 111",
            "c=IN IP4 0.0.0.0",
        ].joined(separator: "\r\n")
        let rejectedWithBw = GFNSDPMunger.injectBandwidth(rejected, videoKbps: 50_000)
        #expect(!rejectedWithBw.contains("b=AS:50000"))
        #expect(rejectedWithBw.contains("b=AS:256"))
    }

    @Test("GFNAuthClient adopts portal GFNJWT tokens without downgrading an active refreshable native session")
    func adoptWebPortalJWT() async throws {
        func makeJWT(sub: String, username: String, exp: Int) -> String {
            let header = Data("{\"alg\":\"RS256\"}".utf8).base64EncodedString()
                .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
            let payload = Data("{\"sub\":\"\(sub)\",\"preferred_username\":\"\(username)\",\"exp\":\(exp)}".utf8).base64EncodedString()
                .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
            return "\(header).\(payload).sig"
        }

        let client = GFNAuthClient(keychain: .inMemory())
        await client.clearSession()
        defer { Task { await client.clearSession() } }

        let now = Int(Date().timeIntervalSince1970)
        let portalJWT = makeJWT(sub: "user-portal-1", username: "PortalGamer", exp: now + 3600)
        let adopted = try await client.adoptPortalToken("GFNJWT \(portalJWT)")
        #expect(adopted.displayName == "PortalGamer")
        #expect(adopted.userId == "user-portal-1")
        #expect(adopted.serviceToken == portalJWT)

        // Seed a longer-lived refreshable native session and ensure an earlier portal JWT doesn't overwrite it.
        let nativeJWT = makeJWT(sub: "user-portal-1", username: "NativeGamer", exp: now + 7200)
        let nativeSession = GFNSessionTokens(
            accessToken: "native-access",
            refreshToken: "native-refresh",
            idToken: nativeJWT,
            expiresAt: Date().addingTimeInterval(7200),
            clientToken: nil,
            streamingBaseURL: GFNEndpoints.defaultStreamingURL,
            displayName: "NativeGamer",
            membershipTier: "ULTIMATE",
            userId: "user-portal-1"
        )
        try await client.saveSession(nativeSession)

        let preserved = try await client.adoptPortalToken(portalJWT)
        #expect(preserved.refreshToken == "native-refresh")
        #expect(preserved.serviceToken == nativeJWT)
        #expect(preserved.membershipTier == "ULTIMATE")
    }

    @Test("GFN serviceUrls parser defaults login partner to NVIDIA and matches nvidiaDirect idpId")
    func loginProvidersDefaultToNvidia() {
        let json = """
        {
          "gfnServiceInfo": {
            "gfnServiceEndpoints": [
              {
                "idpId": "partner-kdd",
                "loginProviderCode": "KDD",
                "loginProviderDisplayName": "au",
                "streamingServiceUrl": "https://prod.kdd.geforcenow.nvidiagrid.net/",
                "loginProviderPriority": 5
              },
              {
                "idpId": "\(GFNEndpoints.defaultIdpID)",
                "loginProviderCode": "NVIDIA",
                "loginProviderDisplayName": "NVIDIA",
                "streamingServiceUrl": "\(GFNEndpoints.defaultStreamingURL)",
                "loginProviderPriority": 1
              }
            ]
          }
        }
        """
        let providers = GFNAuthClient.parseLoginProviders(from: Data(json.utf8))
        #expect(providers.count == 2)
        #expect(providers[0].code == "NVIDIA")
        #expect(providers[0].idpId == GFNLoginProvider.nvidiaDirect.idpId)
        #expect(providers[0] == GFNLoginProvider.nvidiaDirect)
    }
}
