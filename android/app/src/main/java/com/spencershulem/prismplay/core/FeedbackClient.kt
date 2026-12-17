package com.spencershulem.prismplay.core

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody

object FeedbackClient {
    const val DEFAULT_ENDPOINT = "https://www.contextlimit.llc/api/prismplay/feedback"

    fun validate(submission: FeedbackSubmission): String? {
        if (submission.message.trim().length < 3) {
            return "Please enter at least 3 characters of feedback."
        }
        val email = submission.contactEmail?.trim().orEmpty()
        if (email.isNotEmpty() && (!email.contains('@') || !email.contains('.'))) {
            return "Please enter a valid contact email or leave it blank."
        }
        return null
    }

    fun encodePayloadJson(submission: FeedbackSubmission): String {
        val fields = linkedMapOf(
            "category" to JsonPrimitive(submission.category.wireValue),
            "priority" to JsonPrimitive("medium"),
            "message" to JsonPrimitive(submission.message.trim()),
            "subject" to JsonPrimitive("[PrismPlay Feedback] ${submission.category.title}")
        )
        submission.reporterName?.trim()?.takeIf { it.isNotEmpty() }?.let {
            fields["name"] = JsonPrimitive(it)
        }
        submission.contactEmail?.trim()?.takeIf { it.isNotEmpty() }?.let {
            fields["email"] = JsonPrimitive(it)
        }
        submission.relatedService?.trim()?.takeIf { it.isNotEmpty() }?.let {
            fields["relatedService"] = JsonPrimitive(it)
        }
        submission.platform.trim().takeIf { it.isNotEmpty() }?.let {
            fields["platform"] = JsonPrimitive(it)
        }
        submission.appVersion.trim().takeIf { it.isNotEmpty() }?.let {
            fields["appVersion"] = JsonPrimitive(it)
        }
        submission.osVersion.trim().takeIf { it.isNotEmpty() }?.let {
            fields["osVersion"] = JsonPrimitive(it)
        }
        submission.qualitySummary.trim().takeIf { it.isNotEmpty() }?.let {
            fields["qualitySummary"] = JsonPrimitive(it)
        }
        return JsonObject(fields).toString()
    }

    suspend fun submit(
        client: OkHttpClient,
        submission: FeedbackSubmission,
        endpoint: String = DEFAULT_ENDPOINT
    ): Result<String> {
        validate(submission)?.let { return Result.failure(IllegalArgumentException(it)) }
        val bodyStr = encodePayloadJson(submission)
        return withContext(Dispatchers.IO) {
            runCatching {
                val req = Request.Builder()
                    .url(endpoint)
                    .post(bodyStr.toRequestBody("application/json; charset=utf-8".toMediaType()))
                    .build()
                client.newCall(req).execute().use { resp ->
                    val respText = resp.body?.string().orEmpty()
                    if (!resp.isSuccessful) {
                        throw IllegalStateException("HTTP ${resp.code}: ${respText.take(120)}")
                    }
                    "Sent to Spencer Shulem · Context Limit workspace."
                }
            }
        }
    }
}
