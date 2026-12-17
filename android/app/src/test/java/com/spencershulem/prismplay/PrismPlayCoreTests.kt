package com.spencershulem.prismplay

import com.spencershulem.prismplay.core.FeedbackCategory
import com.spencershulem.prismplay.core.FeedbackClient
import com.spencershulem.prismplay.core.FeedbackSubmission
import com.spencershulem.prismplay.core.GameProfileOverride
import com.spencershulem.prismplay.core.GamepadInputState
import com.spencershulem.prismplay.core.LocalStore
import com.spencershulem.prismplay.core.PrismSyncBundle
import com.spencershulem.prismplay.core.ProviderId
import com.spencershulem.prismplay.core.StreamQualityConfig
import com.spencershulem.prismplay.core.StreamResolution
import com.spencershulem.prismplay.core.StreamVideoCodec
import com.spencershulem.prismplay.core.WolAndDiscovery
import com.spencershulem.prismplay.providers.GfnClient
import com.spencershulem.prismplay.providers.GfnInputCodec
import com.spencershulem.prismplay.providers.GfnSdpMunger
import com.spencershulem.prismplay.providers.XboxClient
import com.spencershulem.prismplay.providers.XboxInputCodec
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.nio.ByteBuffer
import java.nio.ByteOrder

class PrismPlayCoreTests {
    @Test
    fun gfnLibraryQueryAndLastPlayedParsingWorkCleanly() {
        val gql = GfnClient.buildLibraryGraphQlPayload("NP-SJC-01", 50)
        assertTrue(gql.contains("lastPlayedDate"))
        assertTrue(gql.contains("NOT_OWNED"))

        val sample = """
        {
          "data": {
            "apps": {
              "items": [
                {
                  "id": "game-played",
                  "title": "Cyberpunk 2077",
                  "images": { "GAME_BOX_ART": "https://img.nvidiagrid.net/cp2077.jpg" },
                  "variants": [
                    { "id": "v-epic", "appStore": "EPIC", "gfn": { "status": "AVAILABLE", "library": { "status": "NOT_OWNED", "selected": false } } },
                    { "id": "v-steam", "appStore": "STEAM", "gfn": { "status": "AVAILABLE", "library": { "status": "IN_LIBRARY", "selected": false, "lastPlayedDate": "2026-12-10T18:30:00Z" } } },
                    { "id": "v-gog", "appStore": "GOG", "gfn": { "status": "AVAILABLE", "library": { "status": "IN_LIBRARY", "selected": true } } }
                  ]
                },
                {
                  "id": "game-sync",
                  "title": "Hades II",
                  "variants": [
                    { "id": "v-hades", "appStore": "STEAM", "gfn": { "status": "AVAILABLE", "library": { "status": "PLATFORM_SYNC", "selected": false } } }
                  ]
                }
              ]
            }
          }
        }
        """.trimIndent()

        val items = GfnClient.parseGraphQlCatalog(sample)
        assertEquals(2, items.size)
        assertEquals("v-steam", items[0].metadata["launchAppId"])
        assertEquals("true", items[0].metadata["gfnInLibrary"])
        assertEquals("2026-12-10T18:30:00Z", items[0].metadata["gfnLastPlayedDate"])
        assertEquals("https://img.nvidiagrid.net/cp2077.jpg;f=webp;w=360", items[0].artworkUrl)
        assertEquals("true", items[1].metadata["gfnInLibrary"])
        assertNull(items[1].metadata["gfnLastPlayedDate"])

        val mergedRecents = LocalStore.mergeRemoteRecents(emptyList(), ProviderId.GEFORCE_NOW, items)
        assertEquals(listOf("game-played"), mergedRecents.map { it.id })
    }

    @Test
    fun sdpNormalizationAndCodecPriorityPreferMain10() {
        val sdp = listOf(
            "v=0",
            "m=video 9 UDP/TLS/RTP/SAVPF 96 98 100",
            "c=IN IP4 0.0.0.0",
            "a=rtpmap:96 H264/90000",
            "a=fmtp:96 profile-level-id=42e03c",
            "a=rtpmap:98 H265/90000",
            "a=fmtp:98 profile-id=1;tier-flag=1;level-id=180",
            "a=rtpmap:100 H265/90000",
            "a=fmtp:100 profile-id=2;tier-flag=1;level-id=180"
        ).joinToString("\r\n")

        val norm = GfnSdpMunger.normalizeRemoteOffer(sdp)
        assertTrue(norm.contains("profile-level-id=42e034"))
        assertTrue(norm.contains("tier-flag=0"))
        assertTrue(norm.contains("level-id=153"))

        val preferred = GfnSdpMunger.preferCodec(norm, StreamVideoCodec.HEVC_MAIN10, preferTenBit = true)
        assertTrue(preferred.contains("m=video 9 UDP/TLS/RTP/SAVPF 100 98"))
    }

    @Test
    fun nvstGamepadEncodingProducesExact38And54BytePackets() {
        val state = GamepadInputState(
            controllerIndex = 0,
            buttons = 0x1000,
            leftTrigger = 1.0f,
            rightTrigger = 0.5f,
            leftStickX = 0.5f,
            leftStickY = -0.5f
        )
        val v2 = GfnInputCodec.encodeGamepad(state, sequence = 1, protocolVersion = 2, timestampUs = 1234L)
        assertEquals(38, v2.size)
        val v2Magic = ByteBuffer.wrap(v2, 0, 4).order(ByteOrder.LITTLE_ENDIAN).int
        assertEquals(12, v2Magic)
        assertEquals(0x55.toByte(), v2[26])

        val v3 = GfnInputCodec.encodeGamepad(state, sequence = 7, protocolVersion = 3, timestampUs = 5678L)
        assertEquals(54, v3.size)
        assertEquals(0x23.toByte(), v3[0])
        assertEquals(0x26.toByte(), v3[9])
        assertEquals(0x21.toByte(), v3[13])
    }

    @Test
    fun wolMagicPacketAndQualityAndFeedbackEncodingWork() {
        val pkt = WolAndDiscovery.buildMagicPacket("AA:BB:CC:DD:EE:FF")
        assertEquals(102, pkt.size)
        assertEquals(0xFF.toByte(), pkt[0])
        assertEquals(0xAA.toByte(), pkt[6])
        assertEquals(0xFF.toByte(), pkt[101])

        assertEquals(2560 to 1440, StreamResolution.recommendedAutoDimensions(2560, 1440))
        assertEquals(150, StreamQualityConfig(bitrateMbps = 999).clampedBitrateMbps())

        val invalid = FeedbackSubmission(FeedbackCategory.BUG_REPORT, "hi")
        assertNotNull(FeedbackClient.validate(invalid))

        val valid = FeedbackSubmission(FeedbackCategory.STREAMING_ISSUE, "Android 120Hz works cleanly")
        assertNull(FeedbackClient.validate(valid))
        val encoded = FeedbackClient.encodePayloadJson(valid)
        assertTrue(encoded.contains("\"category\":\"streaming_issue\""))
        assertFalse(encoded.contains("\"email\""))
    }

    @Test
    fun gfnCloudMatchAndIceParsingWorkCleanly() {
        assertEquals(
            "wss://198.51.100.12:443/nvst/",
            GfnClient.resolveSignalingUrl("198.51.100.12", "")
        )
        assertEquals(
            "wss://rig-01.nvidiagrid.net/nvst/",
            GfnClient.resolveSignalingUrl("198.51.100.12", "rtsps://rig-01.nvidiagrid.net:48322")
        )

        val raw = """
        {
          "session": {
            "sessionId": "sess-xyz",
            "status": 1,
            "seatSetupInfo": { "queuePosition": 4 },
            "connectionInfo": [
              { "ip": "198.51.100.12", "resourcePath": "/nvst" }
            ],
            "monitorSettings": [
              { "sdrHdrMode": 2 }
            ],
            "iceServerConfiguration": {
              "iceServers": [
                { "urls": ["stun:stun.l.google.com:19302"] }
              ]
            }
          }
        }
        """.trimIndent()
        val parsed = GfnClient.parseSessionAllocation(raw, "https://prod.cloudmatchbeta.nvidiagrid.net")
        assertEquals("sess-xyz", parsed.sessionId)
        assertTrue(parsed.isInQueue)
        assertEquals(4, parsed.queuePosition)
        assertEquals(2, parsed.acceptedSdrHdrMode)
        assertEquals("wss://198.51.100.12:443/nvst", parsed.signalingUrl)
        assertEquals(1, parsed.iceServers.size)
        assertEquals("stun:stun.l.google.com:19302", parsed.iceServers.first().urls.first())
    }

    @Test
    fun psDiscoveryAndMoonlightXmlParseCleanly() {
        val probe = WolAndDiscovery.buildPsDiscoveryProbe(isPs5 = true)
        assertTrue(String(probe).startsWith("SRCH * HTTP/1.1"))
        val wakeup = WolAndDiscovery.buildPsWakeupPacket("123456", isPs5 = true)
        assertTrue(String(wakeup).contains("user-credential:123456"))

        val fakeResponse = """
            HTTP/1.1 200 OK
            host-id:PS5-AABBCC
            host-name:Living Room PS5
            host-type:PS5
            host-request-port:9302
            system-version:10000000
        """.trimIndent().replace("\n", "\r\n").toByteArray()
        val ps = WolAndDiscovery.parsePsDiscoveryResponse(fakeResponse, "192.168.1.50")
        assertNotNull(ps)
        assertEquals("Living Room PS5", ps?.name)
        assertEquals("PS5", ps?.model)
        assertEquals("192.168.1.50", ps?.address)
        assertEquals(9302, ps?.port)

        val serverXml = """
            <root status_code="200">
              <hostname>GamingRig</hostname>
              <uniqueid>rig-01</uniqueid>
              <HttpsPort>47984</HttpsPort>
              <PairStatus>1</PairStatus>
            </root>
        """.trimIndent()
        val server = WolAndDiscovery.parseMoonlightServerInfo(serverXml)
        assertNotNull(server)
        assertEquals("GamingRig", server?.hostname)
        assertTrue(server?.isPaired == true)

        val appsXml = """
            <root status_code="200">
              <App><ID>101</ID><AppTitle>Desktop</AppTitle></App>
              <App><ID>202</ID><AppTitle>Elden Ring</AppTitle></App>
            </root>
        """.trimIndent()
        val apps = WolAndDiscovery.parseMoonlightAppList(appsXml, "rig-01", "GamingRig")
        assertEquals(2, apps.size)
        assertEquals("Elden Ring", apps[1].title)
        assertEquals(ProviderId.MOONLIGHT, apps[1].providerId)
    }

    @Test
    fun gameProfileSyncBundleAndXboxSessionPathsWorkCleanly() {
        val base = StreamQualityConfig(targetFps = 120, bitrateMbps = 75, preferHdr10 = true)
        val updated = base.applying(
            GameProfileOverride(resolution = StreamResolution.P1440, targetFps = 90, bitrateMbps = 220, preferHdr10 = false)
        )
        assertEquals(StreamResolution.P1440, updated.resolution)
        assertEquals(90, updated.targetFps)
        assertEquals(150, updated.bitrateMbps)
        assertFalse(updated.preferHdr10)

        val bundle = PrismSyncBundle(
            version = 1,
            exportedAt = "2026-12-16T20:00:00Z",
            quality = updated,
            gameProfiles = mapOf("geforceNow:123" to GameProfileOverride(targetFps = 60))
        )
        val codec = Json { ignoreUnknownKeys = true }
        val encoded = codec.encodeToString(bundle)
        val decoded = codec.decodeFromString<PrismSyncBundle>(encoded)
        assertEquals(1, decoded.version)
        assertEquals(60, decoded.gameProfiles["geforceNow:123"]?.targetFps)

        assertEquals("/v5/sessions/cloud/play", XboxClient.sessionPlayPath(isRemote = false))
        assertEquals("/v5/sessions/home/play", XboxClient.sessionPlayPath(isRemote = true))

        val xboxReport = XboxInputCodec.encodeGamepadReport(
            GamepadInputState(buttons = 0x1010, leftTrigger = 1f, rightTrigger = 0.5f),
            sequence = 42,
            timestampMs = 1234.0
        )
        assertEquals(38, xboxReport.size)
        val decodedVib = XboxInputCodec.decodeVibrationPacket(
            byteArrayOf(128.toByte(), 0, 1, 0, 75, 35, 0, 0, 200.toByte(), 0)
        )
        assertNotNull(decodedVib)
        assertEquals(0.75f, decodedVib!!.leftMotor, 0.01f)

        val seq = GfnInputCodec.encodeTextSequence("/p hi", pressEnterBefore = true, pressEnterAfter = true)
        assertEquals(14, seq.size)
        val mousePkt = GfnInputCodec.encodeMouseMove(10, -5, protocolVersion = 3)
        assertEquals(34, mousePkt.size)
    }
}
