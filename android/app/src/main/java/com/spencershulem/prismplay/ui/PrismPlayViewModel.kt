package com.spencershulem.prismplay.ui

import android.app.Application
import android.os.Build
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import com.spencershulem.prismplay.core.CatalogItem
import com.spencershulem.prismplay.core.FeedbackCategory
import com.spencershulem.prismplay.core.FeedbackClient
import com.spencershulem.prismplay.core.FeedbackSubmission
import com.spencershulem.prismplay.core.LocalStore
import com.spencershulem.prismplay.core.ManualHostEntry
import com.spencershulem.prismplay.core.ProviderDescriptor
import com.spencershulem.prismplay.core.ProviderId
import com.spencershulem.prismplay.core.StreamQualityConfig
import com.spencershulem.prismplay.core.WolAndDiscovery
import com.spencershulem.prismplay.providers.GfnClient
import com.spencershulem.prismplay.providers.XboxClient
import com.spencershulem.prismplay.providers.XboxDeviceCodePrompt
import com.spencershulem.prismplay.streaming.AndroidMediaCapabilities
import com.spencershulem.prismplay.streaming.GamepadInputHub
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import okhttp3.OkHttpClient

data class PrismUiState(
    val providers: List<ProviderDescriptor> = ProviderDescriptor.all(),
    val selectedRoute: String = "home",
    val recents: List<CatalogItem> = emptyList(),
    val favorites: List<CatalogItem> = emptyList(),
    val hosts: List<ManualHostEntry> = emptyList(),
    val catalogs: Map<ProviderId, List<CatalogItem>> = emptyMap(),
    val searchQueries: Map<ProviderId, String> = emptyMap(),
    val loadingProvider: ProviderId? = null,
    val gfnSignedIn: Boolean = false,
    val quality: StreamQualityConfig = StreamQualityConfig(),
    val capabilities: AndroidMediaCapabilities? = null,
    val activeStreamItem: CatalogItem? = null,
    val isSelfTestActive: Boolean = false,
    val noticeMessage: String? = null,
    val xboxPrompt: XboxDeviceCodePrompt? = null,
    val pendingOAuthUrl: String? = null
)

class PrismPlayViewModel(application: Application) : AndroidViewModel(application) {
    private val store = LocalStore(application)
    private val httpClient = OkHttpClient()
    val inputHub = GamepadInputHub(application)

    private val _uiState = MutableStateFlow(PrismUiState())
    val uiState: StateFlow<PrismUiState> = _uiState.asStateFlow()

    init {
        val caps = AndroidMediaCapabilities.detect(application)
        val initialQuality = store.loadQuality().copy(
            displayNativeWidth = caps.displayWidth,
            displayNativeHeight = caps.displayHeight
        )
        val gfnTokens = store.loadGfnTokens()
        _uiState.value = PrismUiState(
            providers = ProviderDescriptor.all(),
            recents = store.loadRecents(),
            favorites = store.loadFavorites(),
            hosts = store.loadHosts(),
            gfnSignedIn = gfnTokens != null,
            quality = initialQuality,
            capabilities = caps
        )
        inputHub.refreshConnectedName()
        if (gfnTokens != null) {
            refreshGfnCatalog("")
        }
    }

    fun selectRoute(route: String) {
        _uiState.update { it.copy(selectedRoute = route) }
    }

    fun clearNotice() {
        _uiState.update { it.copy(noticeMessage = null) }
    }

    fun clearPendingOAuthUrl() {
        _uiState.update { it.copy(pendingOAuthUrl = null) }
    }

    fun dismissXboxPrompt() {
        _uiState.update { it.copy(xboxPrompt = null) }
    }

    fun refreshGfnCatalog(query: String? = null) {
        val tokens = store.loadGfnTokens() ?: return
        val q = query ?: _uiState.value.searchQueries[ProviderId.GEFORCE_NOW].orEmpty()
        viewModelScope.launch {
            _uiState.update { it.copy(loadingProvider = ProviderId.GEFORCE_NOW, noticeMessage = null) }
            runCatching {
                GfnClient.fetchCatalog(httpClient, tokens.serviceToken(), store.deviceId(), q)
            }.onSuccess { items ->
                _uiState.update { cur ->
                    val nextRecents = if (q.isBlank()) {
                        LocalStore.mergeRemoteRecents(cur.recents, ProviderId.GEFORCE_NOW, items).also {
                            store.saveRecents(it)
                        }
                    } else {
                        cur.recents
                    }
                    cur.copy(
                        loadingProvider = null,
                        catalogs = cur.catalogs + (ProviderId.GEFORCE_NOW to items),
                        recents = nextRecents
                    )
                }
            }.onFailure { err ->
                _uiState.update { it.copy(loadingProvider = null, noticeMessage = err.message) }
            }
        }
    }

    fun updateSearchQuery(providerId: ProviderId, query: String) {
        _uiState.update { it.copy(searchQueries = it.searchQueries + (providerId to query)) }
        if (providerId == ProviderId.GEFORCE_NOW && _uiState.value.gfnSignedIn) {
            refreshGfnCatalog(query)
        }
    }

    fun startGfnOAuth() {
        viewModelScope.launch(Dispatchers.IO) {
            runCatching {
                val pkce = GfnClient.generatePkce()
                val (server, port) = GfnClient.bindLoopbackSocket()
                val redirectUri = "http://localhost:$port"
                val state = "prism-android-${System.currentTimeMillis()}"
                val nonce = "nonce-${System.currentTimeMillis()}"
                val authUrl = GfnClient.buildAuthorizeUrl(redirectUri, pkce, state, nonce)
                _uiState.update { it.copy(pendingOAuthUrl = authUrl) }
                val code = GfnClient.awaitLoopbackCode(server, state)
                val tokens = GfnClient.exchangeCodeForTokens(httpClient, code, redirectUri, pkce.verifier)
                store.saveGfnTokens(tokens)
                _uiState.update { it.copy(gfnSignedIn = true, pendingOAuthUrl = null) }
                refreshGfnCatalog("")
            }.onFailure { err ->
                _uiState.update { it.copy(noticeMessage = err.message ?: "NVIDIA Sign-In failed") }
            }
        }
    }

    fun adoptGfnPortalToken(jwt: String) {
        val adopted = GfnClient.adoptPortalToken(jwt, store.loadGfnTokens()) ?: return
        store.saveGfnTokens(adopted)
        _uiState.update {
            it.copy(gfnSignedIn = true, noticeMessage = "Synced GeForce NOW portal session to Native Library.")
        }
        refreshGfnCatalog("")
    }

    fun signOutGfn() {
        store.saveGfnTokens(null)
        _uiState.update {
            it.copy(
                gfnSignedIn = false,
                catalogs = it.catalogs - ProviderId.GEFORCE_NOW
            )
        }
    }

    fun startXboxDeviceCode() {
        viewModelScope.launch {
            runCatching { XboxClient.startDeviceCode(httpClient) }
                .onSuccess { prompt -> _uiState.update { it.copy(xboxPrompt = prompt) } }
                .onFailure { err -> _uiState.update { it.copy(noticeMessage = err.message) } }
        }
    }

    fun toggleFavorite(item: CatalogItem) {
        _uiState.update { cur ->
            val exists = cur.favorites.any { it.providerId == item.providerId && it.id == item.id }
            val next = if (exists) {
                cur.favorites.filterNot { it.providerId == item.providerId && it.id == item.id }
            } else {
                listOf(item) + cur.favorites
            }
            store.saveFavorites(next)
            cur.copy(favorites = next)
        }
    }

    fun clearRecents() {
        store.saveRecents(emptyList())
        _uiState.update { it.copy(recents = emptyList()) }
    }

    fun launchItem(item: CatalogItem) {
        _uiState.update { cur ->
            val nextRecents = (listOf(item) + cur.recents.filterNot {
                it.providerId == item.providerId && it.id == item.id
            }).take(LocalStore.MAX_RECENTS)
            store.saveRecents(nextRecents)
            cur.copy(recents = nextRecents, activeStreamItem = item, isSelfTestActive = false)
        }
    }

    fun startSelfTest() {
        _uiState.update { it.copy(activeStreamItem = null, isSelfTestActive = true) }
    }

    fun closeStream() {
        _uiState.update { it.copy(activeStreamItem = null, isSelfTestActive = false) }
    }

    fun updateQuality(next: StreamQualityConfig) {
        store.saveQuality(next)
        _uiState.update { it.copy(quality = next) }
    }

    fun addHost(providerId: ProviderId, name: String, address: String, port: Int, mac: String?) {
        val entry = ManualHostEntry(
            id = "host-${System.currentTimeMillis()}",
            providerId = providerId,
            displayName = name.ifBlank { address },
            address = address.trim(),
            port = port,
            macAddress = mac?.trim()?.takeIf { it.isNotEmpty() },
            isPaired = true
        )
        _uiState.update { cur ->
            val next = listOf(entry) + cur.hosts
            store.saveHosts(next)
            cur.copy(hosts = next)
        }
    }

    fun wakeHost(mac: String) {
        viewModelScope.launch {
            WolAndDiscovery.sendWakeOnLan(mac)
                .onSuccess { _uiState.update { it.copy(noticeMessage = "Wake-on-LAN packet sent to $mac") } }
                .onFailure { err -> _uiState.update { it.copy(noticeMessage = err.message) } }
        }
    }

    fun submitFeedback(
        category: FeedbackCategory,
        message: String,
        name: String?,
        email: String?,
        relatedService: String?,
        onResult: (String) -> Unit
    ) {
        val q = _uiState.value.quality
        val sub = FeedbackSubmission(
            category = category,
            message = message,
            reporterName = name,
            contactEmail = email,
            relatedService = relatedService,
            appVersion = "1.0.0",
            platform = "Android",
            osVersion = "Android ${Build.VERSION.RELEASE}",
            qualitySummary = "${q.resolution.name} @ ${q.targetFps}Hz ${q.videoCodec.name}"
        )
        viewModelScope.launch {
            FeedbackClient.submit(httpClient, sub)
                .onSuccess(onResult)
                .onFailure { onResult(it.message ?: "Feedback submission failed") }
        }
    }
}
