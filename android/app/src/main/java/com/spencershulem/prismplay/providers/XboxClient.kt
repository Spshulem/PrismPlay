package com.spencershulem.prismplay.providers

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import okhttp3.FormBody
import okhttp3.OkHttpClient
import okhttp3.Request

object XboxEndpoints {
    const val MICROSOFT_CLIENT_ID = "1f907974-e22b-4810-a9de-d9647380c97e"
    const val SCOPE = "xboxlive.signin openid profile offline_access"
    const val DEVICE_CODE_URL = "https://login.microsoftonline.com/consumers/oauth2/v2.0/devicecode"
    const val TOKEN_URL = "https://login.microsoftonline.com/consumers/oauth2/v2.0/token"
}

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
}
