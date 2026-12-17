package com.spencershulem.prismplay.ui

import android.app.Application
import android.os.Build
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import com.spencershulem.prismplay.core.CatalogItem
import com.spencershulem.prismplay.core.FeedbackCategory
import com.spencershulem.prismplay.core.FeedbackClient
import com.spencershulem.prismplay.core.FeedbackSubmission
import com.spencershulem.prismplay.core.GameProfileOverride
import com.spencershulem.prismplay.core.LocalStore
import com.spencershulem.prismplay.core.ManualHostEntry
import com.spencershulem.prismplay.core.ProviderDescriptor
import com.spencershulem.prismplay.core.ProviderId
import com.spencershulem.prismplay.core.StreamQualityConfig
import com.spencershulem.prismplay.core.WolAndDiscovery
import com.spencershulem.prismplay.providers.GfnClient
import com.spencershulem.prismplay.providers.GfnEndpoints
import com.spencershulem.prismplay.providers.GfnSessionAllocation
import com.spencershulem.prismplay.providers.XboxActiveSession
import com.spencershulem.prismplay.providers.XboxClient
import com.spencershulem.prismplay.providers.XboxDeviceCodePrompt
import com.spencershulem.prismplay.providers.XboxOffering
import com.spencershulem.prismplay.streaming.AndroidMediaCapabilities
import com.spencershulem.prismplay.streaming.GamepadInputHub
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.isActive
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
    val xboxSignedIn: Boolean = false,
    val quality: StreamQualityConfig = StreamQualityConfig(),
    val gameProfiles: Map<String, GameProfileOverride> = emptyMap(),
    val capabilities: AndroidMediaCapabilities? = null,
    val activeStreamItem: CatalogItem? = null,
    val activeEffectiveQuality: StreamQualityConfig = StreamQualityConfig(),
    val activeGfnSession: GfnSessionAllocation? = null,
    val activeXboxSession: XboxActiveSession? = null,
    val streamStatus: String? = null,
    val showVirtualGamepad: Boolean = false,
    val showTelemetryHud: Boolean = true,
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

    private var xboxPollJob: Job? = null
    private var streamPollJob: Job? = null

    init {
        val caps = AndroidMediaCapabilities.detect(application)
        val initialQuality = store.loadQuality().copy(
            displayNativeWidth = caps.displayWidth,
            displayNativeHeight = caps.displayHeight
        )
        val gfnTokens = store.loadGfnTokens()
        val xboxAcc = store.loadXboxAccount()
        _uiState.value = PrismUiState(
            providers = ProviderDescriptor.all(),
            recents = store.loadRecents(),
            favorites = store.loadFavorites(),
            hosts = store.loadHosts(),
            gfnSignedIn = gfnTokens != null,
            xboxSignedIn = xboxAcc != null,
            quality = initialQuality,
            activeEffectiveQuality = initialQuality,
            gameProfiles = store.loadGameProfiles(),
            capabilities = caps
        )
        inputHub.refreshConnectedName()
        if (gfnTokens != null) {
            refreshGfnCatalog("")
        }
        if (xboxAcc != null) {
            refreshXboxCatalogs()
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
        xboxPollJob?.cancel()
        xboxPollJob = null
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
                .onSuccess { prompt ->
                    _uiState.update { it.copy(xboxPrompt = prompt) }
                    xboxPollJob?.cancel()
                    xboxPollJob = viewModelScope.launch {
                        val stepMs = prompt.interval.coerceAtLeast(3L) * 1000L
                        repeat(60) {
                            delay(stepMs)
                            if (_uiState.value.xboxPrompt == null) return@launch
                            val acc = runCatching { XboxClient.pollDeviceCode(httpClient, prompt.deviceCode) }.getOrNull()
                            if (acc != null) {
                                store.saveXboxAccount(acc)
                                _uiState.update {
                                    it.copy(
                                        xboxSignedIn = true,
                                        xboxPrompt = null,
                                        noticeMessage = "Signed in to Xbox as ${acc.gamertag}"
                                    )
                                }
                                refreshXboxCatalogs()
                                return@launch
                            }
                        }
                    }
                }
                .onFailure { err -> _uiState.update { it.copy(noticeMessage = err.message) } }
        }
    }

    fun refreshXboxCatalogs() {
        val account = store.loadXboxAccount() ?: return
        viewModelScope.launch {
            _uiState.update { it.copy(loadingProvider = ProviderId.XBOX_CLOUD, noticeMessage = null) }
            val query = _uiState.value.searchQueries[ProviderId.XBOX_CLOUD]
            runCatching {
                val cloudCtx = XboxClient.acquireContext(httpClient, account, XboxOffering.CLOUD)
                val cloudItems = XboxClient.fetchCloudCatalog(httpClient, cloudCtx, query)
                val homeItems = runCatching {
                    val homeCtx = XboxClient.acquireContext(httpClient, account, XboxOffering.HOME)
                    XboxClient.fetchConsoles(httpClient, homeCtx)
                }.getOrDefault(emptyList())
                cloudItems to homeItems
            }.onSuccess { (cloudItems, homeItems) ->
                _uiState.update { cur ->
                    cur.copy(
                        loadingProvider = null,
                        catalogs = cur.catalogs +
                            (ProviderId.XBOX_CLOUD to cloudItems) +
                            (ProviderId.XBOX_REMOTE to homeItems)
                    )
                }
            }.onFailure { err ->
                _uiState.update { it.copy(loadingProvider = null, noticeMessage = err.message) }
            }
        }
    }

    fun signOutXbox() {
        store.saveXboxAccount(null)
        _uiState.update {
            it.copy(
                xboxSignedIn = false,
                catalogs = it.catalogs - ProviderId.XBOX_CLOUD - ProviderId.XBOX_REMOTE
            )
        }
    }

    fun discoverLan(providerId: ProviderId) {
        when (providerId) {
            ProviderId.GEFORCE_NOW -> refreshGfnCatalog()
            ProviderId.XBOX_CLOUD, ProviderId.XBOX_REMOTE -> refreshXboxCatalogs()
            ProviderId.PLAYSTATION_REMOTE -> viewModelScope.launch {
                _uiState.update { it.copy(loadingProvider = ProviderId.PLAYSTATION_REMOTE) }
                runCatching { WolAndDiscovery.discoverPsConsoles() }
                    .onSuccess { found ->
                        _uiState.update { cur ->
                            val existingAddrs = cur.hosts.filter { it.providerId == ProviderId.PLAYSTATION_REMOTE }
                                .map { it.address }.toSet()
                            val additions = found.filter { it.address !in existingAddrs }.map { ps ->
                                ManualHostEntry(
                                    id = "ps-${ps.hostId}",
                                    providerId = ProviderId.PLAYSTATION_REMOTE,
                                    displayName = "${ps.name} (${ps.model})",
                                    address = ps.address,
                                    port = ps.port,
                                    isPaired = false
                                )
                            }
                            val nextHosts = additions + cur.hosts
                            store.saveHosts(nextHosts)
                            cur.copy(
                                loadingProvider = null,
                                hosts = nextHosts,
                                noticeMessage = "Discovered ${found.size} PlayStation console(s) on LAN."
                            )
                        }
                    }
                    .onFailure { err ->
                        _uiState.update { it.copy(loadingProvider = null, noticeMessage = err.message) }
                    }
            }
            ProviderId.MOONLIGHT -> viewModelScope.launch {
                _uiState.update { it.copy(loadingProvider = ProviderId.MOONLIGHT) }
                val mlHosts = _uiState.value.hosts.filter { it.providerId == ProviderId.MOONLIGHT }
                if (mlHosts.isEmpty()) {
                    _uiState.update {
                        it.copy(
                            loadingProvider = null,
                            noticeMessage = "Add a Sunshine/Apollo host IP first, then tap Discover/Sync."
                        )
                    }
                    return@launch
                }
                val collected = mutableListOf<CatalogItem>()
                for (host in mlHosts) {
                    runCatching { WolAndDiscovery.queryMoonlightHost(httpClient, host.address, host.port) }
                        .onSuccess { (_, apps) -> collected += apps }
                }
                _uiState.update { cur ->
                    cur.copy(
                        loadingProvider = null,
                        catalogs = cur.catalogs + (ProviderId.MOONLIGHT to collected),
                        noticeMessage = "Synced ${collected.size} Moonlight/Sunshine app(s)."
                    )
                }
            }
            else -> _uiState.update { it.copy(noticeMessage = "Use Web Portal or sign in to browse ${providerId.wireValue}.") }
        }
    }

    fun toggleVirtualGamepad() {
        _uiState.update { it.copy(showVirtualGamepad = !it.showVirtualGamepad) }
    }

    fun toggleTelemetryHud() {
        _uiState.update { it.copy(showTelemetryHud = !it.showTelemetryHud) }
    }

    fun saveGameProfile(key: String, profile: GameProfileOverride) {
        _uiState.update { cur ->
            val next = cur.gameProfiles + (key to profile)
            store.saveGameProfiles(next)
            cur.copy(gameProfiles = next)
        }
    }

    fun deleteGameProfile(key: String) {
        _uiState.update { cur ->
            val next = cur.gameProfiles - key
            store.saveGameProfiles(next)
            cur.copy(gameProfiles = next)
        }
    }

    fun exportSyncBundleJson(): String = store.exportSyncBundleJson()

    fun importSyncBundleJson(raw: String): String = runCatching {
        val added = store.importSyncBundleJson(raw)
        val caps = _uiState.value.capabilities
        val q = store.loadQuality().let { loaded ->
            if (caps != null) loaded.copy(displayNativeWidth = caps.displayWidth, displayNativeHeight = caps.displayHeight)
            else loaded
        }
        _uiState.update {
            it.copy(
                quality = q,
                favorites = store.loadFavorites(),
                hosts = store.loadHosts(),
                gameProfiles = store.loadGameProfiles(),
                noticeMessage = "Imported sync bundle ($added new favorite/host entries)."
            )
        }
        "Imported bundle ($added new entries merged)."
    }.getOrElse { err ->
        "Import failed: ${err.message}"
    }

    fun xboxExchangeSdpBlocking(offerSdp: String): String {
        val session = _uiState.value.activeXboxSession ?: error("No active Xbox session")
        return XboxClient.exchangeSdpBlocking(httpClient, session.context, session.sessionUrl, offerSdp)
    }

    fun xboxExchangeIceBlocking(candidatesJson: String): String {
        val session = _uiState.value.activeXboxSession ?: return "[]"
        return XboxClient.exchangeIceBlocking(httpClient, session.context, session.sessionUrl, candidatesJson)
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
        streamPollJob?.cancel()
        val effectiveQuality = _uiState.value.quality.applying(
            _uiState.value.gameProfiles["${item.providerId.wireValue}:${item.id}"]
        )
        _uiState.update { cur ->
            val nextRecents = (listOf(item) + cur.recents.filterNot {
                it.providerId == item.providerId && it.id == item.id
            }).take(LocalStore.MAX_RECENTS)
            store.saveRecents(nextRecents)
            cur.copy(
                recents = nextRecents,
                activeStreamItem = item,
                activeEffectiveQuality = effectiveQuality,
                activeGfnSession = null,
                activeXboxSession = null,
                streamStatus = null,
                isSelfTestActive = false
            )
        }
        if (item.providerId == ProviderId.GEFORCE_NOW) {
            val tokens = store.loadGfnTokens()
            if (tokens == null) {
                _uiState.update {
                    it.copy(streamStatus = "Sign in to GeForce NOW or use Web Portal for live CloudMatch streaming.")
                }
                return
            }
            val appId = item.metadata["launchAppId"] ?: item.id
            streamPollJob = viewModelScope.launch {
                _uiState.update { it.copy(streamStatus = "Allocating GeForce NOW rig...") }
                runCatching {
                    var alloc = GfnClient.allocateSession(
                        client = httpClient,
                        baseUrl = GfnEndpoints.DEFAULT_STREAMING_URL,
                        token = tokens.serviceToken(),
                        appId = appId,
                        quality = effectiveQuality,
                        deviceId = store.deviceId()
                    )
                    while (isActive && alloc.signalingUrl.isNullOrBlank() && (alloc.status == 0 || alloc.status == 1)) {
                        val queueMsg = alloc.queuePosition?.let { "Queue position #$it..." } ?: "Provisioning rig..."
                        _uiState.update { it.copy(streamStatus = queueMsg) }
                        delay(2000)
                        alloc = GfnClient.pollSession(httpClient, alloc, tokens.serviceToken(), store.deviceId())
                    }
                    if (alloc.status == 3) {
                        alloc = GfnClient.claimSession(httpClient, alloc, appId, tokens.serviceToken(), store.deviceId())
                    }
                    alloc
                }.onSuccess { alloc ->
                    if (!alloc.signalingUrl.isNullOrBlank()) {
                        _uiState.update {
                            it.copy(
                                activeGfnSession = alloc,
                                streamStatus = "Signaling ready — connecting WebRTC..."
                            )
                        }
                    } else {
                        _uiState.update { it.copy(streamStatus = "Session status ${alloc.status} without signaling URL.") }
                    }
                }.onFailure { err ->
                    _uiState.update { it.copy(streamStatus = "CloudMatch error: ${err.message}") }
                }
            }
        } else if (item.providerId == ProviderId.XBOX_CLOUD || item.providerId == ProviderId.XBOX_REMOTE) {
            val account = store.loadXboxAccount()
            if (account == null) {
                _uiState.update {
                    it.copy(streamStatus = "Sign in via Xbox Code first or use Xbox Web Portal.")
                }
                return
            }
            val isRemote = item.providerId == ProviderId.XBOX_REMOTE
            val targetId = if (isRemote) (item.metadata["consoleId"] ?: item.id) else (item.metadata["titleId"] ?: item.id)
            streamPollJob = viewModelScope.launch {
                _uiState.update { it.copy(streamStatus = "Provisioning Xbox WebRTC session...") }
                runCatching {
                    val ctx = XboxClient.acquireContext(
                        httpClient,
                        account,
                        if (isRemote) XboxOffering.HOME else XboxOffering.CLOUD
                    )
                    val sess = XboxClient.startSession(httpClient, ctx, isRemote, targetId)
                    XboxClient.pollSessionProvisioned(httpClient, sess)
                    sess
                }.onSuccess { sess ->
                    _uiState.update {
                        it.copy(
                            activeXboxSession = sess,
                            streamStatus = "Xbox provisioned — connecting WebRTC..."
                        )
                    }
                }.onFailure { err ->
                    _uiState.update { it.copy(streamStatus = "Xbox stream error: ${err.message}") }
                }
            }
        }
    }

    fun startSelfTest() {
        streamPollJob?.cancel()
        _uiState.update {
            it.copy(
                activeStreamItem = null,
                activeEffectiveQuality = it.quality,
                activeGfnSession = null,
                activeXboxSession = null,
                streamStatus = null,
                isSelfTestActive = true
            )
        }
    }

    fun closeStream() {
        streamPollJob?.cancel()
        streamPollJob = null
        val sessionToStop = _uiState.value.activeGfnSession
        val tokens = store.loadGfnTokens()
        if (sessionToStop != null && tokens != null) {
            viewModelScope.launch {
                GfnClient.stopSession(httpClient, sessionToStop, tokens.serviceToken(), store.deviceId())
            }
        }
        _uiState.update {
            it.copy(
                activeStreamItem = null,
                activeGfnSession = null,
                activeXboxSession = null,
                streamStatus = null,
                isSelfTestActive = false
            )
        }
    }

    fun updateQuality(next: StreamQualityConfig) {
        store.saveQuality(next)
        _uiState.update { it.copy(quality = next, activeEffectiveQuality = next) }
    }

    fun applySafeProfile() {
        val safe = _uiState.value.quality.copy(
            resolution = com.spencershulem.prismplay.core.StreamResolution.P1080,
            targetFps = 60,
            videoCodec = com.spencershulem.prismplay.core.StreamVideoCodec.H264,
            preferHdr10 = false,
            bitrateMbps = 25
        )
        updateQuality(safe)
        _uiState.update { it.copy(noticeMessage = "Switched to 1080p 60Hz SDR safe profile.") }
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
