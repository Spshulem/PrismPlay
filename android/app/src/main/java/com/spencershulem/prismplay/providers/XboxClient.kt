package com.spencershulem.prismplay.providers

import com.spencershulem.prismplay.core.CatalogItem
import com.spencershulem.prismplay.core.ProviderId
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.withContext
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import okhttp3.FormBody
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody

object XboxEndpoints {
    const val MICROSOFT_CLIENT_ID = "1f907974-e22b-4810-a9de-d9647380c97e"
    const val SCOPE = "xboxlive.signin openid profile offline_access"
    const val DEVICE_CODE_URL = "https://login.microsoftonline.com/consumers/oauth2/v2.0/devicecode"
    const val TOKEN_URL = "https://login.microsoftonline.com/consumers/oauth2/v2.0/token"
    const val USER_AUTH_URL = "https://user.auth.xboxlive.com/user/authenticate"
    const val XSTS_AUTH_URL = "https://xsts.auth.xboxlive.com/xsts/authorize"
}

enum class XboxOffering(val slug: String) {
    HOME("xhome"),
    CLOUD("xgpuweb"),
    CLOUD_F2P("xgpuwebf2p");

    fun loginUrl(): String = "https://$slug.gssv-play-prod.xboxlive.com/v2/login/user"
}

@Serializable
data class XboxStoredAccount(
    val xuid: String,
    val gamertag: String,
    val accessToken: String,
    val refreshToken: String? = null,
    val expiresAtEpochSec: Long
)

data class XboxStreamingContext(
    val token: String,
    val baseUrl: String,
    val offering: XboxOffering
)

data class XboxActiveSession(
    val sessionUrl: String,
    val context: XboxStreamingContext,
    val isRemote: Boolean
)

@Serializable
data class XboxDeviceCodePrompt(
    val deviceCode: String,
    val userCode: String,
    val verificationUri: String,
    val expiresIn: Long = 900,
    val interval: Long = 5
)

object XboxClient {
    private val json = Json { ignoreUnknownKeys = true }

    suspend fun startDeviceCode(client: OkHttpClient): XboxDeviceCodePrompt =
        withContext(Dispatchers.IO) {
            val body = FormBody.Builder()
                .add("client_id", XboxEndpoints.MICROSOFT_CLIENT_ID)
                .add("scope", XboxEndpoints.SCOPE)
                .add("response_type", "device_code")
                .build()
            val req = Request.Builder().url(XboxEndpoints.DEVICE_CODE_URL).post(body).build()
            client.newCall(req).execute().use { resp ->
                val raw = resp.body?.string().orEmpty()
                if (!resp.isSuccessful) error("Xbox device code failed (HTTP ${resp.code})")
                val obj = json.parseToJsonElement(raw).jsonObject
                XboxDeviceCodePrompt(
                    deviceCode = obj["device_code"]?.jsonPrimitive?.content.orEmpty(),
                    userCode = obj["user_code"]?.jsonPrimitive?.content.orEmpty(),
                    verificationUri = obj["verification_uri"]?.jsonPrimitive?.content ?: "https://microsoft.com/link",
                    expiresIn = obj["expires_in"]?.jsonPrimitive?.content?.toLongOrNull() ?: 900L,
                    interval = obj["interval"]?.jsonPrimitive?.content?.toLongOrNull() ?: 5L
                )
            }
        }

    suspend fun pollDeviceCode(client: OkHttpClient, deviceCode: String): XboxStoredAccount? =
        withContext(Dispatchers.IO) {
            val body = FormBody.Builder()
                .add("grant_type", "urn:ietf:params:oauth:grant-type:device_code")
                .add("client_id", XboxEndpoints.MICROSOFT_CLIENT_ID)
                .add("device_code", deviceCode)
                .build()
            val req = Request.Builder().url(XboxEndpoints.TOKEN_URL).post(body).build()
            val raw = client.newCall(req).execute().use { it.body?.string().orEmpty() }
            val obj = json.parseToJsonElement(raw).jsonObject
            val err = obj["error"]?.jsonPrimitive?.content
            if (err == "authorization_pending") return@withContext null
            if (err != null) error(obj["error_description"]?.jsonPrimitive?.content ?: err)
            val access = obj["access_token"]?.jsonPrimitive?.content ?: error("Missing access_token")
            val refresh = obj["refresh_token"]?.jsonPrimitive?.content
            val expIn = obj["expires_in"]?.jsonPrimitive?.content?.toLongOrNull() ?: 3600L

            val userTok = fetchUserToken(client, access)
            val (_, gamertag, xuid) = fetchXstsToken(client, userTok, "http://xboxlive.com")
            XboxStoredAccount(
                xuid = xuid ?: "xbox-user",
                gamertag = gamertag ?: "Xbox Player",
                accessToken = access,
                refreshToken = refresh,
                expiresAtEpochSec = System.currentTimeMillis() / 1000 + expIn
            )
        }

    private fun postXboxToken(
        client: OkHttpClient,
        url: String,
        body: JsonObject
    ): Triple<String, String?, String?> {
        val req = Request.Builder()
            .url(url)
            .header("x-xbl-contract-version", "1")
            .header("Accept", "application/json")
            .header("Origin", "https://www.xbox.com")
            .post(body.toString().toRequestBody("application/json; charset=utf-8".toMediaType()))
            .build()
        client.newCall(req).execute().use { resp ->
            val raw = resp.body?.string().orEmpty()
            if (!resp.isSuccessful) error("Xbox token exchange HTTP ${resp.code}")
            val obj = json.parseToJsonElement(raw).jsonObject
            val tok = obj["Token"]?.jsonPrimitive?.content ?: error("Missing Token")
            val xui = (obj["DisplayClaims"]?.jsonObject?.get("xui") as? JsonArray)
                ?.firstOrNull()?.jsonObject
            return Triple(
                tok,
                xui?.get("gtg")?.jsonPrimitive?.content,
                xui?.get("xid")?.jsonPrimitive?.content
            )
        }
    }

    private fun fetchUserToken(client: OkHttpClient, msAccess: String): String {
        val body = JsonObject(
            mapOf(
                "Properties" to JsonObject(
                    mapOf(
                        "AuthMethod" to JsonPrimitive("RPS"),
                        "RpsTicket" to JsonPrimitive("d=$msAccess"),
                        "SiteName" to JsonPrimitive("user.auth.xboxlive.com")
                    )
                ),
                "RelyingParty" to JsonPrimitive("http://auth.xboxlive.com"),
                "TokenType" to JsonPrimitive("JWT")
            )
        )
        return postXboxToken(client, XboxEndpoints.USER_AUTH_URL, body).first
    }

    private fun fetchXstsToken(
        client: OkHttpClient,
        userToken: String,
        relyingParty: String
    ): Triple<String, String?, String?> {
        val body = JsonObject(
            mapOf(
                "Properties" to JsonObject(
                    mapOf(
                        "SandboxId" to JsonPrimitive("RETAIL"),
                        "UserTokens" to JsonArray(listOf(JsonPrimitive(userToken)))
                    )
                ),
                "RelyingParty" to JsonPrimitive(relyingParty),
                "TokenType" to JsonPrimitive("JWT")
            )
        )
        return postXboxToken(client, XboxEndpoints.XSTS_AUTH_URL, body)
    }

    private fun loginGssv(
        client: OkHttpClient,
        gssvXsts: String,
        offering: XboxOffering
    ): XboxStreamingContext {
        val body = JsonObject(
            mapOf(
                "offeringId" to JsonPrimitive(offering.slug),
                "token" to JsonPrimitive(gssvXsts)
            )
        )
        val req = Request.Builder()
            .url(offering.loginUrl())
            .header("X-Gssv-Client", "XboxComBrowser")
            .post(body.toString().toRequestBody("application/json; charset=utf-8".toMediaType()))
            .build()
        client.newCall(req).execute().use { resp ->
            val raw = resp.body?.string().orEmpty()
            if (!resp.isSuccessful) error("GSSV login failed (HTTP ${resp.code})")
            val obj = json.parseToJsonElement(raw).jsonObject
            val gsToken = obj["gsToken"]?.jsonPrimitive?.content ?: error("Missing gsToken")
            val region = (obj["offeringSettings"]?.jsonObject?.get("regions") as? JsonArray)
                ?.firstOrNull()?.jsonObject?.get("baseUri")?.jsonPrimitive?.content
                ?: "https://${offering.slug}.gssv-play-prod.xboxlive.com"
            return XboxStreamingContext(gsToken, region.trimEnd('/'), offering)
        }
    }

    suspend fun acquireContext(
        client: OkHttpClient,
        account: XboxStoredAccount,
        offering: XboxOffering
    ): XboxStreamingContext = withContext(Dispatchers.IO) {
        val userTok = fetchUserToken(client, account.accessToken)
        val gssvXsts = fetchXstsToken(client, userTok, "http://gssv.xboxlive.com/").first
        runCatching { loginGssv(client, gssvXsts, offering) }.getOrElse {
            if (offering == XboxOffering.CLOUD) loginGssv(client, gssvXsts, XboxOffering.CLOUD_F2P)
            else throw it
        }
    }

    suspend fun fetchConsoles(
        client: OkHttpClient,
        ctx: XboxStreamingContext
    ): List<CatalogItem> = withContext(Dispatchers.IO) {
        val req = Request.Builder()
            .url("${ctx.baseUrl}/v6/servers/home")
            .header("Authorization", "Bearer ${ctx.token}")
            .header("X-Gssv-Client", "XboxComBrowser")
            .build()
        client.newCall(req).execute().use { resp ->
            if (!resp.isSuccessful) error("Failed to fetch Xbox consoles (HTTP ${resp.code})")
            val root = json.parseToJsonElement(resp.body?.string().orEmpty()).jsonObject
            (root["results"] as? JsonArray)?.mapNotNull { elem ->
                val obj = elem.jsonObject
                val id = obj["serverId"]?.jsonPrimitive?.content ?: return@mapNotNull null
                val name = obj["deviceName"]?.jsonPrimitive?.content ?: return@mapNotNull null
                val kind = obj["consoleType"]?.jsonPrimitive?.content ?: "Console"
                val power = obj["powerState"]?.jsonPrimitive?.content ?: "Online"
                CatalogItem(
                    id = id,
                    providerId = ProviderId.XBOX_REMOTE,
                    title = name,
                    subtitle = "$kind · $power",
                    storefront = "Xbox Home",
                    isConsoleTarget = true,
                    metadata = mapOf("consoleId" to id)
                )
            }.orEmpty()
        }
    }

    suspend fun fetchCloudCatalog(
        client: OkHttpClient,
        ctx: XboxStreamingContext,
        query: String? = null
    ): List<CatalogItem> = withContext(Dispatchers.IO) {
        val req = Request.Builder()
            .url("${ctx.baseUrl}/v2/titles")
            .header("Authorization", "Bearer ${ctx.token}")
            .header("X-Gssv-Client", "XboxComBrowser")
            .build()
        client.newCall(req).execute().use { resp ->
            if (!resp.isSuccessful) error("Failed to fetch Xbox titles (HTTP ${resp.code})")
            val root = json.parseToJsonElement(resp.body?.string().orEmpty()).jsonObject
            val trimmed = query?.trim().orEmpty()
            (root["results"] as? JsonArray)?.take(120)?.mapNotNull { elem ->
                val obj = elem.jsonObject
                val id = obj["titleId"]?.jsonPrimitive?.content ?: return@mapNotNull null
                val details = obj["details"]?.jsonObject
                val title = details?.get("productTitle")?.jsonPrimitive?.content ?: id
                if (trimmed.isNotEmpty() && !title.contains(trimmed, ignoreCase = true)) return@mapNotNull null
                val pid = details?.get("productId")?.jsonPrimitive?.content.orEmpty()
                CatalogItem(
                    id = id,
                    providerId = ProviderId.XBOX_CLOUD,
                    title = title,
                    subtitle = "Console Cloud Streaming",
                    storefront = "Xbox Cloud",
                    metadata = buildMap {
                        put("titleId", id)
                        if (pid.isNotEmpty()) put("productId", pid)
                    }
                )
            }.orEmpty()
        }
    }

    fun sessionPlayPath(isRemote: Boolean): String =
        if (isRemote) "/v5/sessions/home/play" else "/v5/sessions/cloud/play"

    suspend fun startSession(
        client: OkHttpClient,
        ctx: XboxStreamingContext,
        isRemote: Boolean,
        targetId: String
    ): XboxActiveSession = withContext(Dispatchers.IO) {
        val body = JsonObject(
            mapOf(
                "clientSessionId" to JsonPrimitive(""),
                "titleId" to JsonPrimitive(if (isRemote) "" else targetId),
                "systemUpdateGroup" to JsonPrimitive(""),
                "settings" to JsonObject(
                    mapOf(
                        "nanoVersion" to JsonPrimitive("V3;WebrtcTransport.dll"),
                        "enableTextToSpeech" to JsonPrimitive(false),
                        "highContrast" to JsonPrimitive(0),
                        "locale" to JsonPrimitive("en-US"),
                        "useIceConnection" to JsonPrimitive(false),
                        "timezoneOffsetMinutes" to JsonPrimitive(0),
                        "sdkType" to JsonPrimitive("web"),
                        "osName" to JsonPrimitive("android"),
                        "enableOptionalDataCollection" to JsonPrimitive(false)
                    )
                ),
                "serverId" to JsonPrimitive(if (isRemote) targetId else ""),
                "fallbackRegionNames" to JsonArray(emptyList())
            )
        )
        val url = "${ctx.baseUrl}${sessionPlayPath(isRemote)}"
        val req = Request.Builder()
            .url(url)
            .header("Authorization", "Bearer ${ctx.token}")
            .header("X-Gssv-Client", "XboxComBrowser")
            .post(body.toString().toRequestBody("application/json; charset=utf-8".toMediaType()))
            .build()
        client.newCall(req).execute().use { resp ->
            val raw = resp.body?.string().orEmpty()
            if (!resp.isSuccessful) error("Xbox start session failed (HTTP ${resp.code}): ${raw.take(120)}")
            val path = json.parseToJsonElement(raw).jsonObject["sessionPath"]?.jsonPrimitive?.content
                ?: error("Missing Xbox sessionPath")
            val sessionUrl = if (path.startsWith("http")) path else "${ctx.baseUrl}/${path.trimStart('/')}"
            XboxActiveSession(sessionUrl = sessionUrl.trimEnd('/'), context = ctx, isRemote = isRemote)
        }
    }

    suspend fun pollSessionProvisioned(
        client: OkHttpClient,
        session: XboxActiveSession
    ) = withContext(Dispatchers.IO) {
        val stateUrl = "${session.sessionUrl}/state"
        repeat(90) {
            val req = Request.Builder()
                .url(stateUrl)
                .header("Authorization", "Bearer ${session.context.token}")
                .header("X-Gssv-Client", "XboxComBrowser")
                .build()
            client.newCall(req).execute().use { resp ->
                val raw = resp.body?.string().orEmpty()
                val obj = runCatching { json.parseToJsonElement(raw).jsonObject }.getOrNull()
                when (obj?.get("state")?.jsonPrimitive?.content) {
                    "Provisioned" -> return@withContext
                    "Failed" -> {
                        val msg = obj["errorDetails"]?.jsonObject?.get("message")?.jsonPrimitive?.content
                            ?: "Xbox session provisioning failed"
                        error(msg)
                    }
                }
            }
            delay(1000L)
        }
        error("Timed out waiting for Xbox provisioning")
    }

    fun exchangeSdpBlocking(
        client: OkHttpClient,
        ctx: XboxStreamingContext,
        sessionUrl: String,
        offerSdp: String
    ): String {
        val sdpUrl = "${sessionUrl.trimEnd('/')}/sdp"
        val offerBody = JsonObject(
            mapOf(
                "messageType" to JsonPrimitive("offer"),
                "sdp" to JsonPrimitive(offerSdp),
                "configuration" to JsonObject(
                    mapOf(
                        "chatConfiguration" to JsonObject(
                            mapOf(
                                "bytesPerSample" to JsonPrimitive(2),
                                "expectedClipDurationMs" to JsonPrimitive(20),
                                "format" to JsonObject(
                                    mapOf(
                                        "codec" to JsonPrimitive("opus"),
                                        "container" to JsonPrimitive("webm")
                                    )
                                ),
                                "numChannels" to JsonPrimitive(1),
                                "sampleFrequencyHz" to JsonPrimitive(24000)
                            )
                        ),
                        "chat" to JsonObject(mapOf("minVersion" to JsonPrimitive(1), "maxVersion" to JsonPrimitive(1))),
                        "control" to JsonObject(mapOf("minVersion" to JsonPrimitive(1), "maxVersion" to JsonPrimitive(3))),
                        "input" to JsonObject(mapOf("minVersion" to JsonPrimitive(1), "maxVersion" to JsonPrimitive(8))),
                        "message" to JsonObject(mapOf("minVersion" to JsonPrimitive(1), "maxVersion" to JsonPrimitive(1)))
                    )
                )
            )
        )
        val postReq = Request.Builder()
            .url(sdpUrl)
            .header("Authorization", "Bearer ${ctx.token}")
            .header("X-Gssv-Client", "XboxComBrowser")
            .post(offerBody.toString().toRequestBody("application/json; charset=utf-8".toMediaType()))
            .build()
        client.newCall(postReq).execute().close()

        repeat(30) {
            val getReq = Request.Builder()
                .url(sdpUrl)
                .header("Authorization", "Bearer ${ctx.token}")
                .header("X-Gssv-Client", "XboxComBrowser")
                .build()
            client.newCall(getReq).execute().use { resp ->
                if (resp.code != 204) {
                    val raw = resp.body?.string().orEmpty()
                    val ex = runCatching {
                        json.parseToJsonElement(raw).jsonObject["exchangeResponse"]?.jsonPrimitive?.content
                    }.getOrNull()
                    val sdp = ex?.let {
                        runCatching { json.parseToJsonElement(it).jsonObject["sdp"]?.jsonPrimitive?.content }.getOrNull()
                    }
                    if (!sdp.isNullOrBlank()) return sdp
                }
            }
            Thread.sleep(500L)
        }
        error("Timed out waiting for Xbox SDP answer")
    }

    suspend fun exchangeSdp(
        client: OkHttpClient,
        ctx: XboxStreamingContext,
        sessionUrl: String,
        offerSdp: String
    ): String = withContext(Dispatchers.IO) { exchangeSdpBlocking(client, ctx, sessionUrl, offerSdp) }

    fun exchangeIceBlocking(
        client: OkHttpClient,
        ctx: XboxStreamingContext,
        sessionUrl: String,
        candidatesJson: String
    ): String {
        val iceUrl = "${sessionUrl.trimEnd('/')}/ice"
        val candidateElem = runCatching { json.parseToJsonElement(candidatesJson) }
            .getOrDefault(JsonArray(emptyList()))
        val body = JsonObject(
            mapOf(
                "messageType" to JsonPrimitive("iceCandidate"),
                "candidate" to candidateElem
            )
        )
        val postReq = Request.Builder()
            .url(iceUrl)
            .header("Authorization", "Bearer ${ctx.token}")
            .header("X-Gssv-Client", "XboxComBrowser")
            .post(body.toString().toRequestBody("application/json; charset=utf-8".toMediaType()))
            .build()
        client.newCall(postReq).execute().close()

        repeat(20) {
            val getReq = Request.Builder()
                .url(iceUrl)
                .header("Authorization", "Bearer ${ctx.token}")
                .header("X-Gssv-Client", "XboxComBrowser")
                .build()
            client.newCall(getReq).execute().use { resp ->
                if (resp.code != 204) {
                    val raw = resp.body?.string().orEmpty()
                    val ex = runCatching {
                        json.parseToJsonElement(raw).jsonObject["exchangeResponse"]?.jsonPrimitive?.content
                    }.getOrNull()
                    if (!ex.isNullOrBlank()) return ex
                }
            }
            Thread.sleep(400L)
        }
        return "[]"
    }

    suspend fun exchangeIce(
        client: OkHttpClient,
        ctx: XboxStreamingContext,
        sessionUrl: String,
        candidatesJson: String
    ): String = withContext(Dispatchers.IO) { exchangeIceBlocking(client, ctx, sessionUrl, candidatesJson) }
}
