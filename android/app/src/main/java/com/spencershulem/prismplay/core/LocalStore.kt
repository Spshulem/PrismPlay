package com.spencershulem.prismplay.core

import android.content.Context
import com.spencershulem.prismplay.providers.GfnSessionTokens
import com.spencershulem.prismplay.providers.XboxStoredAccount
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import java.util.UUID

class LocalStore(context: Context) {
    private val prefs = context.getSharedPreferences("prismplay_store_v1", Context.MODE_PRIVATE)
    private val json = Json { ignoreUnknownKeys = true }

    fun deviceId(): String {
        val existing = prefs.getString("device_id", null)
        if (!existing.isNullOrBlank()) return existing
        val created = UUID.randomUUID().toString()
        prefs.edit().putString("device_id", created).apply()
        return created
    }

    fun loadQuality(): StreamQualityConfig {
        val raw = prefs.getString("quality_config", null) ?: return StreamQualityConfig()
        return runCatching { json.decodeFromString<StreamQualityConfig>(raw) }.getOrDefault(StreamQualityConfig())
    }

    fun saveQuality(config: StreamQualityConfig) {
        prefs.edit().putString("quality_config", json.encodeToString(config)).apply()
    }

    fun loadFavorites(): List<CatalogItem> {
        val raw = prefs.getString("favorites", null) ?: return emptyList()
        return runCatching { json.decodeFromString<List<CatalogItem>>(raw) }.getOrDefault(emptyList())
    }

    fun saveFavorites(items: List<CatalogItem>) {
        prefs.edit().putString("favorites", json.encodeToString(items)).apply()
    }

    fun loadRecents(): List<CatalogItem> {
        val raw = prefs.getString("recents", null) ?: return emptyList()
        return runCatching { json.decodeFromString<List<CatalogItem>>(raw) }.getOrDefault(emptyList())
    }

    fun saveRecents(items: List<CatalogItem>) {
        prefs.edit().putString("recents", json.encodeToString(items)).apply()
    }

    fun loadHosts(): List<ManualHostEntry> {
        val raw = prefs.getString("hosts", null) ?: return emptyList()
        return runCatching { json.decodeFromString<List<ManualHostEntry>>(raw) }.getOrDefault(emptyList())
    }

    fun saveHosts(hosts: List<ManualHostEntry>) {
        prefs.edit().putString("hosts", json.encodeToString(hosts)).apply()
    }

    fun loadGfnTokens(): GfnSessionTokens? {
        val raw = prefs.getString("gfn_tokens", null) ?: return null
        return runCatching { json.decodeFromString<GfnSessionTokens>(raw) }.getOrNull()
    }

    fun saveGfnTokens(tokens: GfnSessionTokens?) {
        if (tokens == null) {
            prefs.edit().remove("gfn_tokens").apply()
        } else {
            prefs.edit().putString("gfn_tokens", json.encodeToString(tokens)).apply()
        }
    }

    fun loadXboxAccount(): XboxStoredAccount? {
        val raw = prefs.getString("xbox_account", null) ?: return null
        return runCatching { json.decodeFromString<XboxStoredAccount>(raw) }.getOrNull()
    }

    fun saveXboxAccount(account: XboxStoredAccount?) {
        if (account == null) {
            prefs.edit().remove("xbox_account").apply()
        } else {
            prefs.edit().putString("xbox_account", json.encodeToString(account)).apply()
        }
    }

    companion object {
        const val MAX_RECENTS = 12

        fun mergeRemoteRecents(
            existing: List<CatalogItem>,
            providerId: ProviderId,
            catalogItems: List<CatalogItem>
        ): List<CatalogItem> {
            val updated = existing.map { entry ->
                if (entry.providerId != providerId) return@map entry
                val match = catalogItems.firstOrNull { c ->
                    c.id == entry.id ||
                        c.metadata["launchAppId"] == entry.id ||
                        entry.metadata["launchAppId"] == c.id
                } ?: return@map entry
                entry.copy(
                    artworkUrl = entry.artworkUrl ?: match.artworkUrl,
                    storefront = entry.storefront ?: match.storefront,
                    subtitle = if (entry.subtitle == "Launched from Web Portal") match.subtitle else entry.subtitle,
                    metadata = match.metadata + entry.metadata
                )
            }.toMutableList()

            val remotePlayed = catalogItems
                .filter { !it.metadata["gfnLastPlayedDate"].isNullOrBlank() }
                .sortedByDescending { it.metadata["gfnLastPlayedDate"] ?: "" }

            for (candidate in remotePlayed) {
                if (updated.size >= MAX_RECENTS) break
                val present = updated.any { entry ->
                    entry.providerId == providerId && (
                        entry.id == candidate.id ||
                            entry.id == candidate.metadata["launchAppId"] ||
                            entry.metadata["launchAppId"] == candidate.id
                        )
                }
                if (!present) {
                    updated.add(candidate)
                }
            }
            return updated.take(MAX_RECENTS)
        }
    }
}
