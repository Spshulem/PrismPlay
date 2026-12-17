package com.spencershulem.prismplay.providers

import com.spencershulem.prismplay.core.CatalogItem
import com.spencershulem.prismplay.core.GamepadInputState
import com.spencershulem.prismplay.core.ProviderId
import com.spencershulem.prismplay.core.StreamQualityConfig
import com.spencershulem.prismplay.core.StreamVideoCodec
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlinx.serialization.Serializable
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.intOrNull
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import okhttp3.FormBody
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import java.io.BufferedReader
import java.io.InputStreamReader
import java.net.InetAddress
import java.net.ServerSocket
import java.net.URL
import java.net.URLEncoder
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.security.MessageDigest
import java.security.SecureRandom
import java.util.Base64
import java.util.UUID

object GfnEndpoints {
    const val AUTH_ENDPOINT = "https://login.nvidia.com/authorize"
    const val TOKEN_ENDPOINT = "https://login.nvidia.com/token"
    const val GRAPHQL_ENDPOINT = "https://games.geforce.com/graphql"
    const val PUBLIC_CATALOG_ENDPOINT =
        "https://static.nvidiagrid.net/supported-public-game-list/locales/gfnpc-en-US.json"
    const val DEFAULT_STREAMING_URL = "https://prod.cloudmatchbeta.nvidiagrid.net/"
    const val CLIENT_ID = "ZU7sPN-miLujMD95LfOQ453IB0AtjM8sMyvgJ9wCXEQ"
    const val SCOPES = "openid consent email tk_client age"
    const val DEFAULT_IDP_ID = "PDiAhv2kJTFeQ7WOPqiQ2tRZ7lGhR2X11dXvM4TZSxg"
    const val GFN_CLIENT_ID = "ec7e38d4-03af-4b58-b131-cfb0495903ab"
    const val GFN_CLIENT_VERSION = "2.0.87.131"
    const val WEB_ORIGIN = "https://play.geforcenow.com"
    const val WEB_REFERER = "https://play.geforcenow.com/"
    val LOOPBACK_PORTS = intArrayOf(2259, 6460, 7119, 8870, 9096)
    const val USER_AGENT =
        "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/128.0.0.0 Safari/537.36 NVIDIACEFClient/HEAD/debb5919f6 GFN-PC/$GFN_CLIENT_VERSION"
}

@Serializable
data class GfnSessionTokens(
    val accessToken: String,
    val refreshToken: String? = null,
    val idToken: String? = null,
    val expiresAtEpochSec: Long,
    val idTokenExpiresAtEpochSec: Long? = null,
    val streamingBaseUrl: String = GfnEndpoints.DEFAULT_STREAMING_URL,
    val displayName: String = "NVIDIA Member"
) {
    fun serviceToken(): String = idToken?.takeIf { it.isNotBlank() } ?: accessToken

    fun isExpired(nowEpochSec: Long = System.currentTimeMillis() / 1000): Boolean {
        val exp = idTokenExpiresAtEpochSec ?: expiresAtEpochSec
        return nowEpochSec >= exp - 60
    }
}

@Serializable
data class GfnIceServerConfig(
    val urls: List<String>,
    val username: String? = null,
    val credential: String? = null
)

@Serializable
data class GfnSessionAllocation(
    val sessionId: String,
    val status: Int,
    val streamingBaseUrl: String,
    val serverIp: String,
    val signalingUrl: String,
    val queuePosition: Int? = null,
    val acceptedSdrHdrMode: Int = 0,
    val isInQueue: Boolean = false,
    val iceServers: List<GfnIceServerConfig> = emptyList()
)

data class GfnPkcePair(val verifier: String, val challenge: String)

object GfnClient {
    private val json = Json { ignoreUnknownKeys = true }

    private const val BROWSE_QUERY = """
    query GetFilterBrowseResults(${'$'}vpcId: String!, ${'$'}locale: String!, ${'$'}sortString: String!, ${'$'}fetchCount: Int!, ${'$'}cursor: String!, ${'$'}filters: AppFilterFields!) {
        apps(vpcId: ${'$'}vpcId, language: ${'$'}locale, orderBy: ${'$'}sortString, first: ${'$'}fetchCount, after: ${'$'}cursor, filters: ${'$'}filters) {
            items {
                id title
                images { GAME_BOX_ART TV_BANNER HERO_IMAGE }
                variants { id appStore gfn { status library { status selected lastPlayedDate } } }
            }
        }
    }
    """

    private const val SEARCH_QUERY = """
    query GetSearchFilterResults(${'$'}vpcId: String!, ${'$'}locale: String!, ${'$'}sortString: String!, ${'$'}fetchCount: Int!, ${'$'}cursor: String!, ${'$'}searchString: String!, ${'$'}filters: AppFilterFields!) {
        apps(vpcId: ${'$'}vpcId, language: ${'$'}locale, orderBy: ${'$'}sortString, first: ${'$'}fetchCount, after: ${'$'}cursor, searchQuery: ${'$'}searchString, filters: ${'$'}filters) {
            items {
                id title
                images { GAME_BOX_ART TV_BANNER HERO_IMAGE }
                variants { id appStore gfn { status library { status selected lastPlayedDate } } }
            }
        }
    }
    """

    fun resolveSignalingUrl(serverIp: String, resourcePath: String): String {
        if (resourcePath.startsWith("rtsps://") || resourcePath.startsWith("rtsp://")) {
            val withoutScheme = resourcePath.removePrefix("rtsps://").removePrefix("rtsp://")
            val host = withoutScheme.substringBefore(':').substringBefore('/').trim()
            if (host.isNotEmpty() && !host.startsWith(".")) {
                return "wss://$host/nvst/"
            }
        }
        if (resourcePath.startsWith("wss://")) return resourcePath
        val cleanIp = serverIp.trim()
        if (cleanIp.isEmpty() || cleanIp.startsWith(".")) return ""
        return if (resourcePath.startsWith("/")) {
            "wss://$cleanIp:443$resourcePath"
        } else {
            "wss://$cleanIp:443/nvst/"
        }
    }

    fun generatePkce(): GfnPkcePair {
        val bytes = ByteArray(32)
        SecureRandom().nextBytes(bytes)
        val encoder = Base64.getUrlEncoder().withoutPadding()
        val verifier = encoder.encodeToString(bytes)
        val digest = MessageDigest.getInstance("SHA-256").digest(verifier.toByteArray(Charsets.UTF_8))
        val challenge = encoder.encodeToString(digest)
        return GfnPkcePair(verifier, challenge)
    }

    fun buildAuthorizeUrl(
        redirectUri: String,
        pkce: GfnPkcePair,
        state: String,
        nonce: String
    ): String {
        fun enc(v: String) = URLEncoder.encode(v, "UTF-8")
        return buildString {
            append(GfnEndpoints.AUTH_ENDPOINT)
            append("?response_type=code")
            append("&client_id=").append(enc(GfnEndpoints.CLIENT_ID))
            append("&redirect_uri=").append(enc(redirectUri))
            append("&scope=").append(enc(GfnEndpoints.SCOPES))
            append("&state=").append(enc(state))
            append("&nonce=").append(enc(nonce))
            append("&code_challenge=").append(enc(pkce.challenge))
            append("&code_challenge_method=S256")
            append("&idp_id=").append(enc(GfnEndpoints.DEFAULT_IDP_ID))
            append("&prompt=select_account")
        }
    }

    fun bindLoopbackSocket(): Pair<ServerSocket, Int> {
        for (port in GfnEndpoints.LOOPBACK_PORTS) {
            val res = runCatching { ServerSocket(port, 4, InetAddress.getByName("127.0.0.1")) }
            if (res.isSuccess) return res.getOrThrow() to port
        }
        error("Could not bind any GFN loopback OAuth port")
    }

    suspend fun awaitLoopbackCode(server: ServerSocket, expectedState: String): String =
        withContext(Dispatchers.IO) {
            server.soTimeout = 300_000
            server.use { srv ->
                srv.accept().use { sock ->
                    val reader = BufferedReader(InputStreamReader(sock.getInputStream()))
                    val reqLine = reader.readLine().orEmpty()
                    val path = reqLine.split(" ").getOrNull(1) ?: "/"
                    val query = path.substringAfter("?", "")
                    val params = query.split("&").mapNotNull { kv ->
                        val parts = kv.split("=", limit = 2)
                        if (parts.size == 2) parts[0] to java.net.URLDecoder.decode(parts[1], "UTF-8") else null
                    }.toMap()

                    val html = "<html><body style='background:#0b111b;color:#f5f7fa;font-family:sans-serif;text-align:center;padding:40px'><h2>PrismPlay Connected</h2><p>Return to PrismPlay on your Android device.</p></body></html>"
                    val response = "HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: ${html.length}\r\nConnection: close\r\n\r\n$html"
                    sock.getOutputStream().write(response.toByteArray())

                    if (params["state"] != expectedState) {
                        error("OAuth state mismatch")
                    }
                    params["code"] ?: error("Missing OAuth code")
                }
            }
        }

    suspend fun exchangeCodeForTokens(
        client: OkHttpClient,
        code: String,
        redirectUri: String,
        verifier: String
    ): GfnSessionTokens = withContext(Dispatchers.IO) {
        val body = FormBody.Builder()
            .add("grant_type", "authorization_code")
            .add("code", code)
            .add("redirect_uri", redirectUri)
            .add("client_id", GfnEndpoints.CLIENT_ID)
            .add("code_verifier", verifier)
            .build()
        val req = Request.Builder().url(GfnEndpoints.TOKEN_ENDPOINT).post(body).build()
        client.newCall(req).execute().use { resp ->
            val raw = resp.body?.string().orEmpty()
            if (!resp.isSuccessful) error("Token exchange HTTP ${resp.code}: $raw")
            val obj = json.parseToJsonElement(raw).jsonObject
            val accessToken = obj["access_token"]?.jsonPrimitive?.content ?: error("Missing access_token")
            val refreshToken = obj["refresh_token"]?.jsonPrimitive?.content
            val idToken = obj["id_token"]?.jsonPrimitive?.content
            val expiresIn = obj["expires_in"]?.jsonPrimitive?.content?.toLongOrNull() ?: 3600L
            GfnSessionTokens(
                accessToken = accessToken,
                refreshToken = refreshToken,
                idToken = idToken,
                expiresAtEpochSec = System.currentTimeMillis() / 1000 + expiresIn,
                idTokenExpiresAtEpochSec = idToken?.let(::parseJwtExpiry)
            )
        }
    }

    fun adoptPortalToken(jwt: String, existing: GfnSessionTokens?): GfnSessionTokens? {
        val trimmed = jwt.trim()
        if (trimmed.isEmpty()) return existing
        if (existing != null && existing.refreshToken != null && !existing.isExpired()) {
            return existing
        }
        val exp = parseJwtExpiry(trimmed) ?: (System.currentTimeMillis() / 1000 + 3600L)
        return GfnSessionTokens(
            accessToken = trimmed,
            refreshToken = null,
            idToken = trimmed,
            expiresAtEpochSec = exp,
            idTokenExpiresAtEpochSec = exp,
            displayName = "Portal Session"
        )
    }

    fun parseJwtExpiry(jwt: String): Long? = runCatching {
        val parts = jwt.split('.')
        if (parts.size < 2) return null
        val payload = Base64.getUrlDecoder().decode(parts[1]).toString(Charsets.UTF_8)
        json.parseToJsonElement(payload).jsonObject["exp"]?.jsonPrimitive?.content?.toLongOrNull()
    }.getOrNull()

    fun buildLibraryGraphQlPayload(vpcId: String, fetchCount: Int = 120): String {
        val body = JsonObject(
            mapOf(
                "query" to JsonPrimitive(BROWSE_QUERY),
                "variables" to JsonObject(
                    mapOf(
                        "vpcId" to JsonPrimitive(vpcId),
                        "locale" to JsonPrimitive("en_US"),
                        "sortString" to JsonPrimitive("variants.gfn.library.lastPlayedDate:DESC,computedValues.libraryAddedDate:DESC,sortName:ASC"),
                        "fetchCount" to JsonPrimitive(fetchCount),
                        "cursor" to JsonPrimitive(""),
                        "filters" to JsonObject(
                            mapOf(
                                "variants" to JsonObject(
                                    mapOf(
                                        "gfn" to JsonObject(
                                            mapOf(
                                                "library" to JsonObject(
                                                    mapOf("status" to JsonObject(mapOf("notEquals" to JsonPrimitive("NOT_OWNED"))))
                                                )
                                            )
                                        )
                                    )
                                )
                            )
                        )
                    )
                )
            )
        )
        return body.toString()
    }

    fun buildBrowseOrSearchGraphQlPayload(vpcId: String, query: String?, fetchCount: Int = 120): String {
        val trimmed = query?.trim().orEmpty()
        val isSearch = trimmed.isNotEmpty()
        val vars = linkedMapOf(
            "vpcId" to JsonPrimitive(vpcId),
            "locale" to JsonPrimitive("en_US"),
            "sortString" to JsonPrimitive(if (isSearch) "itemMetadata.relevance:DESC,sortName:ASC" else "sortName:ASC"),
            "fetchCount" to JsonPrimitive(fetchCount),
            "cursor" to JsonPrimitive(""),
            "filters" to JsonObject(emptyMap())
        )
        if (isSearch) {
            vars["searchString"] = JsonPrimitive(trimmed)
        }
        return JsonObject(
            mapOf(
                "query" to JsonPrimitive(if (isSearch) SEARCH_QUERY else BROWSE_QUERY),
                "variables" to JsonObject(vars)
            )
        ).toString()
    }

    fun parseGraphQlCatalog(jsonText: String): List<CatalogItem> = runCatching {
        val root = json.parseToJsonElement(jsonText).jsonObject
        val items = root["data"]?.jsonObject?.get("apps")?.jsonObject?.get("items")?.jsonArray
            ?: return emptyList()
        val inLibStatuses = setOf("IN_LIBRARY", "MANUAL", "PLATFORM_SYNC")

        items.mapNotNull { elem ->
            val obj = elem.jsonObject
            val id = obj["id"]?.jsonPrimitive?.content?.takeIf { it.isNotEmpty() } ?: return@mapNotNull null
            val title = obj["title"]?.jsonPrimitive?.content ?: return@mapNotNull null
            val variants = (obj["variants"] as? JsonArray)?.map { it.jsonObject }.orEmpty()

            fun isLib(v: JsonObject): Boolean {
                val lib = v["gfn"]?.jsonObject?.get("library")?.jsonObject ?: return false
                if (lib["selected"]?.jsonPrimitive?.booleanOrNull == true) return true
                return lib["status"]?.jsonPrimitive?.content in inLibStatuses
            }

            val primary = variants.firstOrNull {
                !it["gfn"]?.jsonObject?.get("library")?.jsonObject?.get("lastPlayedDate")?.jsonPrimitive?.content.isNullOrBlank()
            } ?: variants.firstOrNull {
                it["gfn"]?.jsonObject?.get("library")?.jsonObject?.get("selected")?.jsonPrimitive?.booleanOrNull == true
            } ?: variants.firstOrNull(::isLib)
                ?: variants.firstOrNull()

            val store = primary?.get("appStore")?.jsonPrimitive?.content
            val launchId = primary?.get("id")?.jsonPrimitive?.content ?: id
            val inLibrary = variants.any(::isLib)
            val lastPlayed = variants.mapNotNull {
                it["gfn"]?.jsonObject?.get("library")?.jsonObject?.get("lastPlayedDate")?.jsonPrimitive?.content?.takeIf { s -> s.isNotEmpty() }
            }.maxOrNull()

            val meta = linkedMapOf("launchAppId" to launchId)
            if (inLibrary) meta["gfnInLibrary"] = "true"
            if (lastPlayed != null) meta["gfnLastPlayedDate"] = lastPlayed

            val images = obj["images"]?.jsonObject
            val rawArt = listOf("GAME_BOX_ART", "TV_BANNER", "HERO_IMAGE").firstNotNullOfOrNull { key ->
                images?.get(key)?.jsonPrimitive?.content?.takeIf { it.isNotBlank() }
            }
            val artworkUrl = rawArt?.let { raw ->
                if (raw.contains("img.nvidiagrid.net") && !raw.contains(";w=")) "$raw;f=webp;w=360" else raw
            }

            CatalogItem(
                id = id,
                providerId = ProviderId.GEFORCE_NOW,
                title = title,
                subtitle = store ?: "Cloud PC",
                artworkUrl = artworkUrl,
                storefront = store,
                isConsoleTarget = false,
                supportsHdr = true,
                supports120Hz = true,
                metadata = meta
            )
        }
    }.getOrDefault(emptyList())

    suspend fun fetchCatalog(
        client: OkHttpClient,
        token: String,
        deviceId: String,
        query: String? = null,
        vpcId: String = "GFN-PC"
    ): List<CatalogItem> = withContext(Dispatchers.IO) {
        val trimmed = query?.trim().orEmpty()

        fun postGql(payload: String): List<CatalogItem> {
            val req = Request.Builder()
                .url(GfnEndpoints.GRAPHQL_ENDPOINT)
                .header("User-Agent", GfnEndpoints.USER_AGENT)
                .header("Authorization", "GFNJWT $token")
                .header("nv-client-id", GfnEndpoints.GFN_CLIENT_ID)
                .header("nv-client-streamer", "NVIDIA-CLASSIC")
                .header("nv-client-type", "NATIVE")
                .header("nv-device-os", "WINDOWS")
                .header("x-device-id", deviceId)
                .header("Origin", GfnEndpoints.WEB_ORIGIN)
                .header("Referer", GfnEndpoints.WEB_REFERER)
                .post(payload.toRequestBody("application/json; charset=utf-8".toMediaType()))
                .build()
            client.newCall(req).execute().use { resp ->
                if (resp.code == 401) error("NVIDIA session expired (HTTP 401)")
                if (!resp.isSuccessful) return emptyList()
                return parseGraphQlCatalog(resp.body?.string().orEmpty())
            }
        }

        val libraryItems = if (trimmed.isEmpty()) {
            postGql(buildLibraryGraphQlPayload(vpcId))
        } else {
            emptyList()
        }

        val browseItems = postGql(buildBrowseOrSearchGraphQlPayload(vpcId, trimmed))
        if (trimmed.isNotEmpty()) {
            return@withContext browseItems.sortedByDescending { item ->
                val played = item.metadata["gfnLastPlayedDate"].orEmpty()
                val inLib = if (item.metadata["gfnInLibrary"] == "true") "1" else "0"
                if (played.isNotEmpty()) "2$played" else inLib
            }
        }

        if (libraryItems.isEmpty()) return@withContext browseItems
        val seen = HashSet<String>()
        val combined = ArrayList<CatalogItem>(libraryItems.size + browseItems.size)
        for (item in libraryItems) if (seen.add(item.id)) combined.add(item)
        for (item in browseItems) if (seen.add(item.id)) combined.add(item)
        combined
    }

    private fun standardCloudMatchHeaders(
        builder: Request.Builder,
        token: String,
        deviceId: String
    ): Request.Builder = builder
        .header("User-Agent", GfnEndpoints.USER_AGENT)
        .header("Authorization", "GFNJWT $token")
        .header("Accept", "application/json")
        .header("nv-browser-type", "CHROME")
        .header("nv-client-id", GfnEndpoints.GFN_CLIENT_ID)
        .header("nv-client-streamer", "WEBRTC")
        .header("nv-client-type", "NATIVE")
        .header("nv-client-version", GfnEndpoints.GFN_CLIENT_VERSION)
        .header("nv-device-os", "WINDOWS")
        .header("nv-device-type", "DESKTOP")
        .header("x-device-id", deviceId)
        .header("Origin", GfnEndpoints.WEB_ORIGIN)
        .header("Referer", GfnEndpoints.WEB_REFERER)

    fun parseSessionAllocation(rawJson: String, baseUrl: String): GfnSessionAllocation {
        val root = json.parseToJsonElement(rawJson).jsonObject
        val session = root["session"]?.jsonObject ?: root
        val sessionId = session["sessionId"]?.jsonPrimitive?.content.orEmpty()
        val status = session["status"]?.jsonPrimitive?.intOrNull ?: 0
        val queuePos = session["seatSetupInfo"]?.jsonObject?.get("queuePosition")?.jsonPrimitive?.intOrNull
        val conn0 = (session["connectionInfo"] as? JsonArray)?.firstOrNull()?.jsonObject
        val resourcePath = conn0?.get("resourcePath")?.jsonPrimitive?.content.orEmpty()
        val rawIp = conn0?.get("ip")?.jsonPrimitive?.content?.takeIf { it.isNotBlank() }
            ?: runCatching { URL(resourcePath).host }.getOrNull().orEmpty()
        val sigUrl = resolveSignalingUrl(rawIp, resourcePath)
        val hdrMode = ((session["monitorSettings"] as? JsonArray)?.firstOrNull()?.jsonObject)
            ?.get("sdrHdrMode")?.jsonPrimitive?.intOrNull ?: 0

        val iceArr = session["iceServerConfiguration"]?.jsonObject?.get("iceServers") as? JsonArray
            ?: session["iceServers"] as? JsonArray
            ?: conn0?.get("iceServers") as? JsonArray
        val iceServers = iceArr?.mapNotNull { entry ->
            val obj = entry.jsonObject
            val urls = buildList {
                obj["url"]?.jsonPrimitive?.content?.let(::add)
                (obj["urls"] as? JsonArray)?.mapNotNull { it.jsonPrimitive.content }?.forEach(::add)
            }
            if (urls.isEmpty()) null else GfnIceServerConfig(
                urls = urls,
                username = obj["username"]?.jsonPrimitive?.content,
                credential = obj["credential"]?.jsonPrimitive?.content
            )
        }.orEmpty()

        return GfnSessionAllocation(
            sessionId = sessionId,
            status = status,
            streamingBaseUrl = baseUrl.trimEnd('/'),
            serverIp = rawIp,
            signalingUrl = sigUrl,
            queuePosition = queuePos,
            acceptedSdrHdrMode = hdrMode,
            isInQueue = status == 1 && (queuePos ?: 0) > 0,
            iceServers = iceServers
        )
    }

    suspend fun allocateSession(
        client: OkHttpClient,
        baseUrl: String,
        token: String,
        appId: String,
        quality: StreamQualityConfig,
        deviceId: String
    ): GfnSessionAllocation = withContext(Dispatchers.IO) {
        val (w, h) = quality.effectiveDimensions()
        val sdrHdr = if (quality.preferHdr10) 2 else 0
        val sessionId = UUID.randomUUID().toString()
        val payload = JsonObject(
            mapOf(
                "sessionRequestData" to JsonObject(
                    mapOf(
                        "appId" to JsonPrimitive(appId),
                        "clientIdentification" to JsonPrimitive("NVIDIA-PC"),
                        "deviceHashId" to JsonPrimitive(deviceId),
                        "clientVersion" to JsonPrimitive(GfnEndpoints.GFN_CLIENT_VERSION),
                        "sdkVersion" to JsonPrimitive("1.0"),
                        "streamerVersion" to JsonPrimitive(1),
                        "clientPlatformName" to JsonPrimitive("windows"),
                        "clientRequestMonitorSettings" to JsonArray(
                            listOf(
                                JsonObject(
                                    mapOf(
                                        "widthInPixels" to JsonPrimitive(w),
                                        "heightInPixels" to JsonPrimitive(h),
                                        "framesPerSecond" to JsonPrimitive(quality.targetFps),
                                        "sdrHdrMode" to JsonPrimitive(sdrHdr)
                                    )
                                )
                            )
                        ),
                        "useOps" to JsonPrimitive(true),
                        "audioMode" to JsonPrimitive(2),
                        "sdrHdrMode" to JsonPrimitive(sdrHdr),
                        "accountLinked" to JsonPrimitive(true),
                        "appLaunchMode" to JsonPrimitive(1),
                        "metaData" to JsonArray(
                            listOf(
                                JsonObject(mapOf("key" to JsonPrimitive("SubSessionId"), "value" to JsonPrimitive(sessionId))),
                                JsonObject(mapOf("key" to JsonPrimitive("streamerProbingMode"), "value" to JsonPrimitive("0")))
                            )
                        )
                    )
                )
            )
        )
        val url = "${baseUrl.trimEnd('/')}/v2/session"
        val req = standardCloudMatchHeaders(Request.Builder().url(url), token, deviceId)
            .post(payload.toString().toRequestBody("application/json; charset=utf-8".toMediaType()))
            .build()
        client.newCall(req).execute().use { resp ->
            val raw = resp.body?.string().orEmpty()
            if (resp.code == 401) error("NVIDIA session expired (HTTP 401)")
            if (!resp.isSuccessful) error("CloudMatch allocation failed (HTTP ${resp.code}): ${raw.take(140)}")
            parseSessionAllocation(raw, baseUrl)
        }
    }

    suspend fun pollSession(
        client: OkHttpClient,
        current: GfnSessionAllocation,
        token: String,
        deviceId: String
    ): GfnSessionAllocation = withContext(Dispatchers.IO) {
        val base = if (current.serverIp.isNotBlank()) "https://${current.serverIp}" else current.streamingBaseUrl
        val req = standardCloudMatchHeaders(Request.Builder().url("$base/v2/session/${current.sessionId}"), token, deviceId)
            .get()
            .build()
        client.newCall(req).execute().use { resp ->
            val raw = resp.body?.string().orEmpty()
            if (!resp.isSuccessful) error("CloudMatch poll failed (HTTP ${resp.code})")
            parseSessionAllocation(raw, current.streamingBaseUrl)
        }
    }

    suspend fun claimSession(
        client: OkHttpClient,
        current: GfnSessionAllocation,
        appId: String,
        token: String,
        deviceId: String
    ): GfnSessionAllocation = withContext(Dispatchers.IO) {
        val base = if (current.serverIp.isNotBlank()) "https://${current.serverIp}" else current.streamingBaseUrl
        val reqData = linkedMapOf(
            "audioMode" to JsonPrimitive(2),
            "sdrHdrMode" to JsonPrimitive(current.acceptedSdrHdrMode),
            "clientVersion" to JsonPrimitive("30.0"),
            "deviceHashId" to JsonPrimitive(deviceId),
            "clientPlatformName" to JsonPrimitive("windows"),
            "clientIdentification" to JsonPrimitive("GFN-PC"),
            "streamerVersion" to JsonPrimitive(1),
            "appLaunchMode" to JsonPrimitive(1),
            "useOps" to JsonPrimitive(true),
            "accountLinked" to JsonPrimitive(true)
        )
        appId.toLongOrNull()?.let { reqData["appId"] = JsonPrimitive(it) }
        val payload = JsonObject(
            mapOf(
                "action" to JsonPrimitive(2),
                "data" to JsonPrimitive("RESUME"),
                "sessionRequestData" to JsonObject(reqData),
                "metaData" to JsonArray(emptyList())
            )
        )
        val url = "$base/v2/session/${current.sessionId}?keyboardLayout=en-US&languageCode=en_US"
        val req = standardCloudMatchHeaders(Request.Builder().url(url), token, deviceId)
            .put(payload.toString().toRequestBody("application/json; charset=utf-8".toMediaType()))
            .build()
        client.newCall(req).execute().use { resp ->
            val raw = resp.body?.string().orEmpty()
            if (!resp.isSuccessful) error("CloudMatch claim failed (HTTP ${resp.code})")
            parseSessionAllocation(raw, current.streamingBaseUrl)
        }
    }

    suspend fun stopSession(
        client: OkHttpClient,
        current: GfnSessionAllocation,
        token: String,
        deviceId: String
    ) = withContext(Dispatchers.IO) {
        runCatching {
            val base = if (current.serverIp.isNotBlank()) "https://${current.serverIp}" else current.streamingBaseUrl
            val req = standardCloudMatchHeaders(Request.Builder().url("$base/v2/session/${current.sessionId}"), token, deviceId)
                .delete()
                .build()
            client.newCall(req).execute().close()
        }
    }
}

object GfnSdpMunger {
    fun normalizeRemoteOffer(sdp: String): String {
        val sep = if (sdp.contains("\r\n")) "\r\n" else "\n"
        val h264Re = Regex("profile-level-id=([0-9a-fA-F]{4})([0-9a-fA-F]{2})")
        val av1Re = Regex("level-idx=(\\d+)")
        val h265Re = Regex("level-id=(\\d+)")

        return sdp.split(sep).joinToString(sep) { line ->
            if (!line.startsWith("a=fmtp:")) return@joinToString line
            var out = line.replace("tier-flag=1", "tier-flag=0", ignoreCase = true)
            out = h264Re.replace(out) { m ->
                val lvl = m.groupValues[2].toIntOrNull(16) ?: 0
                if (lvl > 0x34) "profile-level-id=${m.groupValues[1]}34" else m.value
            }
            out = av1Re.replace(out) { m ->
                val lvl = m.groupValues[1].toIntOrNull() ?: 0
                if (lvl > 16) "level-idx=16" else m.value
            }
            if (out.contains("profile-id=2")) {
                out = h265Re.replace(out) { m ->
                    val lvl = m.groupValues[1].toIntOrNull() ?: 0
                    if (lvl > 153) "level-id=153" else m.value
                }
            }
            out
        }
    }

    fun preferCodec(sdp: String, codec: StreamVideoCodec, preferTenBit: Boolean): String {
        val target = when (codec) {
            StreamVideoCodec.H264 -> "h264"
            StreamVideoCodec.AUTO, StreamVideoCodec.HEVC_MAIN10 -> "h265"
            StreamVideoCodec.AV1 -> "av1"
        }
        val sep = if (sdp.contains("\r\n")) "\r\n" else "\n"
        val lines = sdp.split(sep)
        val allowed = mutableSetOf<String>()
        var inVideo = false

        for (line in lines) {
            if (line.startsWith("m=video")) { inVideo = true; continue }
            if (line.startsWith("m=")) { inVideo = false; continue }
            if (inVideo && line.startsWith("a=rtpmap:")) {
                val parts = line.removePrefix("a=rtpmap:").split(" ")
                if (parts.size >= 2) {
                    val name = parts[1].substringBefore("/").lowercase()
                    if (name == target || (target == "h265" && name == "hevc")) allowed.add(parts[0])
                }
            }
        }
        if (allowed.isEmpty()) return sdp

        val preferred = if (preferTenBit) "profile-id=2" else "profile-id=1"
        val h265Preferred = allowed.filterTo(mutableSetOf()) { pt ->
            lines.any { it.startsWith("a=fmtp:$pt ") && it.contains(preferred) }
        }

        inVideo = false
        return lines.mapNotNull { line ->
            if (line.startsWith("m=video")) {
                inVideo = true
                val parts = line.split(" ")
                if (parts.size > 3 && parts[1] != "0") {
                    val header = parts.take(3)
                    val pts = parts.drop(3)
                    val ordered = if (target == "h265") {
                        pts.filter { it in h265Preferred } + pts.filter { it in allowed && it !in h265Preferred }
                    } else {
                        pts.filter { it in allowed }
                    }
                    if (ordered.isNotEmpty()) return@mapNotNull (header + ordered).joinToString(" ")
                }
                return@mapNotNull line
            }
            if (line.startsWith("m=")) inVideo = false
            if (inVideo && (line.startsWith("a=rtpmap:") || line.startsWith("a=fmtp:") || line.startsWith("a=rtcp-fb:"))) {
                val pt = line.substringAfter(":").substringBefore(" ")
                if (pt !in allowed) return@mapNotNull null
            }
            line
        }.joinToString(sep)
    }
}

object GfnInputCodec {
    fun encodeGamepad(
        state: GamepadInputState,
        sequence: Int = 1,
        protocolVersion: Int = 3,
        timestampUs: Long = System.nanoTime() / 1000L
    ): ByteArray {
        val payloadSize = 38
        val offset = if (protocolVersion >= 3) 16 else 0
        val buf = ByteBuffer.allocate(offset + payloadSize)

        if (protocolVersion >= 3) {
            buf.order(ByteOrder.BIG_ENDIAN)
            buf.put(0x23)
            buf.putLong(timestampUs)
            buf.put(0x26)
            buf.put(state.controllerIndex.toByte())
            buf.putShort(sequence.toShort())
            buf.put(0x21)
            buf.putShort(payloadSize.toShort())
        }

        buf.order(ByteOrder.LITTLE_ENDIAN)
        buf.position(offset)
        buf.putInt(12)
        buf.putShort(26)
        val idx = state.controllerIndex and 3
        buf.putShort(idx.toShort())
        val bitmap = (1 shl idx) or (1 shl (idx + 8))
        buf.putShort(bitmap.toShort())
        buf.putShort(20)
        buf.putShort(state.buttons.toShort())
        buf.put((state.leftTrigger.coerceIn(0f, 1f) * 255f).toInt().toByte())
        buf.put((state.rightTrigger.coerceIn(0f, 1f) * 255f).toInt().toByte())
        buf.putShort((state.leftStickX.coerceIn(-1f, 1f) * 32767f).toInt().toShort())
        buf.putShort((state.leftStickY.coerceIn(-1f, 1f) * 32767f).toInt().toShort())
        buf.putShort((state.rightStickX.coerceIn(-1f, 1f) * 32767f).toInt().toShort())
        buf.putShort((state.rightStickY.coerceIn(-1f, 1f) * 32767f).toInt().toShort())
        buf.put(offset + 26, 0x55)
        buf.putLong(offset + 30, timestampUs)
        return buf.array()
    }

    fun windowsKeyMapping(hid: Int): Pair<Int, Int> {
        if (hid in 0x04..0x1D) {
            val scans = intArrayOf(
                0x1E, 0x30, 0x2E, 0x20, 0x12, 0x21, 0x22, 0x23, 0x17, 0x24, 0x25, 0x26, 0x32,
                0x31, 0x18, 0x19, 0x10, 0x13, 0x1F, 0x14, 0x16, 0x2F, 0x11, 0x2D, 0x15, 0x2C
            )
            return (0x41 + (hid - 0x04)) to scans[hid - 0x04]
        }
        if (hid in 0x1E..0x26) return (0x31 + (hid - 0x1E)) to (0x02 + (hid - 0x1E))
        return when (hid) {
            0x27 -> 0x30 to 0x0B
            0x28 -> 0x0D to 0x1C
            0x29 -> 0x1B to 0x01
            0x2A -> 0x08 to 0x0E
            0x2B -> 0x09 to 0x0F
            0x2C -> 0x20 to 0x39
            0x2D -> 0xBD to 0x0C
            0x2E -> 0xBB to 0x0D
            0x2F -> 0xDB to 0x1A
            0x30 -> 0xDD to 0x1B
            0x31 -> 0xDC to 0x2B
            0x33 -> 0xBA to 0x27
            0x34 -> 0xDE to 0x28
            0x35 -> 0xC0 to 0x29
            0x36 -> 0xBC to 0x33
            0x37 -> 0xBE to 0x34
            0x38 -> 0xBF to 0x35
            0x4F -> 0x27 to 0x4D
            0x50 -> 0x25 to 0x4B
            0x51 -> 0x28 to 0x50
            0x52 -> 0x26 to 0x48
            0xE0 -> 0xA2 to 0x1D
            0xE1 -> 0xA0 to 0x2A
            0xE2 -> 0xA4 to 0x38
            else -> hid to hid
        }
    }

    fun encodeMouseMove(dx: Short, dy: Short, protocolVersion: Int = 3, timestampUs: Long = System.nanoTime() / 1000L): ByteArray {
        val payloadSize = 22
        val offset = if (protocolVersion >= 3) 12 else 0
        val buf = ByteBuffer.allocate(offset + payloadSize)
        if (protocolVersion >= 3) {
            buf.order(ByteOrder.BIG_ENDIAN)
            buf.put(0x23)
            buf.putLong(timestampUs)
            buf.put(0x21)
            buf.putShort(payloadSize.toShort())
        }
        buf.order(ByteOrder.LITTLE_ENDIAN)
        buf.putInt(offset, 7)
        buf.order(ByteOrder.BIG_ENDIAN)
        buf.putShort(offset + 4, dx)
        buf.putShort(offset + 6, dy)
        buf.putLong(offset + 14, timestampUs)
        return buf.array()
    }

    fun encodeKeyboard(hid: Int, isDown: Boolean, modifiers: Int = 0, protocolVersion: Int = 3, timestampUs: Long = System.nanoTime() / 1000L): ByteArray {
        val offset = if (protocolVersion >= 3) 10 else 0
        val buf = ByteBuffer.allocate(offset + 18)
        if (protocolVersion >= 3) {
            buf.order(ByteOrder.BIG_ENDIAN)
            buf.put(0x23)
            buf.putLong(timestampUs)
            buf.put(0x22)
        }
        val (vk, scancode) = windowsKeyMapping(hid)
        buf.order(ByteOrder.LITTLE_ENDIAN)
        buf.putInt(offset, if (isDown) 3 else 4)
        buf.order(ByteOrder.BIG_ENDIAN)
        buf.putShort(offset + 4, vk.toShort())
        buf.putShort(offset + 6, modifiers.toShort())
        buf.putShort(offset + 8, scancode.toShort())
        buf.putLong(offset + 10, timestampUs)
        return buf.array()
    }

    fun hidForChar(ch: Char): Pair<Int, Int>? = when (ch) {
        in 'a'..'z' -> (4 + (ch.code - 'a'.code)) to 0
        in 'A'..'Z' -> (4 + (ch.code - 'A'.code)) to 1
        in '1'..'9' -> (30 + (ch.code - '1'.code)) to 0
        '0' -> 39 to 0
        '\n', '\r' -> 40 to 0
        '\t' -> 43 to 0
        ' ' -> 44 to 0
        '-' -> 45 to 0
        '_' -> 45 to 1
        '=' -> 46 to 0
        '+' -> 46 to 1
        '[' -> 47 to 0
        ']' -> 48 to 0
        '\\' -> 49 to 0
        ';' -> 51 to 0
        ':' -> 51 to 1
        '\'' -> 52 to 0
        '"' -> 52 to 1
        ',' -> 54 to 0
        '.' -> 55 to 0
        '/' -> 56 to 0
        '?' -> 56 to 1
        '!' -> 30 to 1
        '@' -> 31 to 1
        else -> null
    }

    fun encodeTextSequence(
        text: String,
        pressEnterBefore: Boolean = true,
        pressEnterAfter: Boolean = true,
        protocolVersion: Int = 3,
        startTimestampUs: Long = System.nanoTime() / 1000L
    ): List<ByteArray> {
        val keys = mutableListOf<Pair<Int, Int>>()
        if (pressEnterBefore) keys += 0x28 to 0
        for (ch in text) hidForChar(ch)?.let { keys += it }
        if (pressEnterAfter) keys += 0x28 to 0
        val out = ArrayList<ByteArray>(keys.size * 2)
        keys.forEachIndexed { idx, (hid, mods) ->
            val tDown = startTimestampUs + idx * 32_000L
            out += encodeKeyboard(hid, isDown = true, modifiers = mods, protocolVersion = protocolVersion, timestampUs = tDown)
            out += encodeKeyboard(hid, isDown = false, modifiers = mods, protocolVersion = protocolVersion, timestampUs = tDown + 16_000L)
        }
        return out
    }
}
