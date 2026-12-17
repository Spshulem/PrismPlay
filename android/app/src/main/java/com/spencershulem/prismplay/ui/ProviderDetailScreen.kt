package com.spencershulem.prismplay.ui

import android.annotation.SuppressLint
import android.webkit.CookieManager
import android.webkit.WebChromeClient
import android.webkit.WebResourceRequest
import android.webkit.WebSettings
import android.webkit.WebView
import android.webkit.WebViewClient
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.Login
import androidx.compose.material.icons.automirrored.filled.Logout
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.material.icons.filled.PowerSettingsNew
import androidx.compose.material.icons.filled.Refresh
import androidx.compose.material.icons.filled.Star
import androidx.compose.material.icons.filled.StarBorder
import androidx.compose.material.icons.filled.Tune
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.AssistChip
import androidx.compose.material3.Button
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.SegmentedButton
import androidx.compose.material3.SegmentedButtonDefaults
import androidx.compose.material3.SingleChoiceSegmentedButtonRow
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import coil.compose.AsyncImage
import com.spencershulem.prismplay.core.CatalogItem
import com.spencershulem.prismplay.core.GameProfileOverride
import com.spencershulem.prismplay.core.ManualHostEntry
import com.spencershulem.prismplay.core.ProviderDescriptor
import com.spencershulem.prismplay.core.ProviderId
import com.spencershulem.prismplay.core.StreamResolution
import com.spencershulem.prismplay.providers.GfnEndpoints

private enum class ProviderTabMode(val label: String) {
    LIBRARY("Native Library"),
    PORTAL("Web Portal"),
    FAVORITES("Favorites")
}

@Composable
fun ProviderDetailScreen(
    provider: ProviderDescriptor,
    state: PrismUiState,
    onSearchChange: (String) -> Unit,
    onRefresh: () -> Unit,
    onSignInOAuth: () -> Unit,
    onStartDeviceCode: () -> Unit,
    onSignOut: () -> Unit,
    onLaunchItem: (CatalogItem) -> Unit,
    onToggleFavorite: (CatalogItem) -> Unit,
    onAddHost: (String, String, Int, String?) -> Unit,
    onWakeHost: (String) -> Unit,
    onAdoptGfnToken: (String) -> Unit,
    onSaveGameProfile: (String, GameProfileOverride) -> Unit = { _, _ -> },
    onDeleteGameProfile: (String) -> Unit = {}
) {
    val defaultTab = if (provider.supportsCatalog) ProviderTabMode.LIBRARY else ProviderTabMode.PORTAL
    var selectedTab by remember(provider.id) { mutableStateOf(defaultTab) }
    var showAddHost by remember { mutableStateOf(false) }
    var editingProfileItem by remember { mutableStateOf<CatalogItem?>(null) }

    val availableTabs = buildList {
        if (provider.supportsCatalog) add(ProviderTabMode.LIBRARY)
        if (provider.portalUrl != null) add(ProviderTabMode.PORTAL)
        add(ProviderTabMode.FAVORITES)
    }

    val rawCatalog = state.catalogs[provider.id].orEmpty()
    val favorites = state.favorites.filter { it.providerId == provider.id }
    val hosts = state.hosts.filter { it.providerId == provider.id }
    val searchQuery = state.searchQueries[provider.id].orEmpty()
    val catalog = if (provider.id != ProviderId.GEFORCE_NOW && searchQuery.isNotBlank()) {
        rawCatalog.filter {
            it.title.contains(searchQuery, ignoreCase = true) ||
                it.subtitle.contains(searchQuery, ignoreCase = true)
        }
    } else {
        rawCatalog
    }
    val isSignedIn = when (provider.id) {
        ProviderId.GEFORCE_NOW -> state.gfnSignedIn
        ProviderId.XBOX_CLOUD, ProviderId.XBOX_REMOTE -> state.xboxSignedIn
        else -> false
    }

    Column(modifier = Modifier.fillMaxSize()) {
        Card(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 16.dp, vertical = 10.dp),
            colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surfaceVariant)
        ) {
            Column(modifier = Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.SpaceBetween,
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    Column(modifier = Modifier.weight(1f)) {
                        Text(provider.displayName, style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.Bold)
                        Text(provider.subtitle, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    }
                    Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                        if (provider.supportsConsoleTargets) {
                            OutlinedButton(onClick = onRefresh) {
                                Text(if (provider.id == ProviderId.MOONLIGHT) "Sync" else "Discover")
                            }
                            OutlinedButton(onClick = { showAddHost = true }) {
                                Icon(Icons.Default.Add, contentDescription = null)
                                Spacer(Modifier.width(4.dp))
                                Text("Host")
                            }
                        }
                        if (provider.supportsWebOAuth && !isSignedIn) {
                            Button(onClick = onSignInOAuth) {
                                Icon(Icons.AutoMirrored.Filled.Login, contentDescription = null)
                                Spacer(Modifier.width(6.dp))
                                Text("Sign In")
                            }
                        }
                        if (provider.supportsDeviceCodeAuth && !isSignedIn) {
                            FilledTonalButton(onClick = onStartDeviceCode) {
                                Text("Code")
                            }
                        }
                        if (isSignedIn) {
                            OutlinedButton(onClick = onSignOut) {
                                Icon(Icons.AutoMirrored.Filled.Logout, contentDescription = null)
                            }
                        }
                    }
                }

                SingleChoiceSegmentedButtonRow(modifier = Modifier.fillMaxWidth()) {
                    availableTabs.forEachIndexed { idx, mode ->
                        SegmentedButton(
                            selected = selectedTab == mode,
                            onClick = { selectedTab = mode },
                            shape = SegmentedButtonDefaults.itemShape(idx, availableTabs.size)
                        ) {
                            Text(
                                if (mode == ProviderTabMode.FAVORITES) "Favorites (${favorites.size})" else mode.label,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis
                            )
                        }
                    }
                }
            }
        }

        when (selectedTab) {
            ProviderTabMode.LIBRARY -> {
                val isUnfiltered = searchQuery.isBlank()
                val gfnPlayed = if (provider.id == ProviderId.GEFORCE_NOW && isUnfiltered) {
                    catalog.filter { !it.metadata["gfnLastPlayedDate"].isNullOrBlank() }
                        .sortedByDescending { it.metadata["gfnLastPlayedDate"] ?: "" }
                } else emptyList()
                val gfnLibrary = if (provider.id == ProviderId.GEFORCE_NOW && isUnfiltered) {
                    catalog.filter { it.metadata["gfnLastPlayedDate"].isNullOrBlank() && it.metadata["gfnInLibrary"] == "true" }
                } else emptyList()
                val gfnBrowse = if (provider.id == ProviderId.GEFORCE_NOW && isUnfiltered && (gfnPlayed.isNotEmpty() || gfnLibrary.isNotEmpty())) {
                    catalog.filter { it.metadata["gfnLastPlayedDate"].isNullOrBlank() && it.metadata["gfnInLibrary"] != "true" }
                } else catalog

                LazyColumn(
                    modifier = Modifier.fillMaxSize(),
                    contentPadding = PaddingValues(horizontal = 16.dp, vertical = 8.dp),
                    verticalArrangement = Arrangement.spacedBy(10.dp)
                ) {
                    if (provider.supportsConsoleTargets && hosts.isNotEmpty()) {
                        item { Text("Configured Hosts & Consoles", fontWeight = FontWeight.Bold) }
                        items(hosts, key = { it.id }) { host ->
                            HostRowCard(host, provider, onLaunchItem, onWakeHost)
                        }
                    }

                    item {
                        Row(
                            modifier = Modifier.fillMaxWidth(),
                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                            verticalAlignment = Alignment.CenterVertically
                        ) {
                            OutlinedTextField(
                                value = searchQuery,
                                onValueChange = onSearchChange,
                                modifier = Modifier.weight(1f),
                                singleLine = true,
                                placeholder = { Text("Search ${provider.shortTag} titles...") }
                            )
                            IconButton(onClick = onRefresh) {
                                Icon(Icons.Default.Refresh, contentDescription = "Refresh Catalog")
                            }
                        }
                    }

                    if (gfnPlayed.isNotEmpty()) {
                        item { Text("Recently Played on GeForce NOW", fontWeight = FontWeight.Bold) }
                        items(gfnPlayed, key = { "played-${it.id}" }) { item ->
                            val key = "${item.providerId.wireValue}:${item.id}"
                            CatalogRowCard(
                                item = item,
                                isFavorite = state.favorites.any { it.id == item.id && it.providerId == item.providerId },
                                hasProfile = state.gameProfiles.containsKey(key),
                                onEditProfile = { editingProfileItem = item },
                                onLaunchItem = onLaunchItem,
                                onToggleFavorite = onToggleFavorite
                            )
                        }
                    }

                    if (gfnLibrary.isNotEmpty()) {
                        item { Text("Your GeForce NOW Library", fontWeight = FontWeight.Bold) }
                        items(gfnLibrary, key = { "lib-${it.id}" }) { item ->
                            val key = "${item.providerId.wireValue}:${item.id}"
                            CatalogRowCard(
                                item = item,
                                isFavorite = state.favorites.any { it.id == item.id && it.providerId == item.providerId },
                                hasProfile = state.gameProfiles.containsKey(key),
                                onEditProfile = { editingProfileItem = item },
                                onLaunchItem = onLaunchItem,
                                onToggleFavorite = onToggleFavorite
                            )
                        }
                    }

                    if (gfnBrowse.isNotEmpty()) {
                        if (gfnPlayed.isNotEmpty() || gfnLibrary.isNotEmpty()) {
                            item { Text("Browse Catalog", fontWeight = FontWeight.Bold) }
                        }
                        items(gfnBrowse, key = { "browse-${it.id}" }) { item ->
                            val key = "${item.providerId.wireValue}:${item.id}"
                            CatalogRowCard(
                                item = item,
                                isFavorite = state.favorites.any { it.id == item.id && it.providerId == item.providerId },
                                hasProfile = state.gameProfiles.containsKey(key),
                                onEditProfile = { editingProfileItem = item },
                                onLaunchItem = onLaunchItem,
                                onToggleFavorite = onToggleFavorite
                            )
                        }
                    } else if (catalog.isEmpty() && hosts.isEmpty()) {
                        item {
                            Text(
                                if (isSignedIn) "No matching titles found." else "Sign in or switch to Web Portal above.",
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                                modifier = Modifier.padding(18.dp)
                            )
                        }
                    }
                }
            }

            ProviderTabMode.FAVORITES -> {
                LazyColumn(
                    modifier = Modifier.fillMaxSize(),
                    contentPadding = PaddingValues(16.dp),
                    verticalArrangement = Arrangement.spacedBy(10.dp)
                ) {
                    if (favorites.isEmpty()) {
                        item {
                            Text("Star any title to pin it here and on Home.", color = MaterialTheme.colorScheme.onSurfaceVariant)
                        }
                    } else {
                        items(favorites, key = { "fav-${it.id}" }) { item ->
                            val key = "${item.providerId.wireValue}:${item.id}"
                            CatalogRowCard(
                                item = item,
                                isFavorite = true,
                                hasProfile = state.gameProfiles.containsKey(key),
                                onEditProfile = { editingProfileItem = item },
                                onLaunchItem = onLaunchItem,
                                onToggleFavorite = onToggleFavorite
                            )
                        }
                    }
                }
            }

            ProviderTabMode.PORTAL -> {
                val url = provider.portalUrl
                if (url != null) {
                    PortalWebViewContainer(
                        portalUrl = url,
                        isGfn = provider.id == ProviderId.GEFORCE_NOW,
                        onAdoptGfnToken = onAdoptGfnToken
                    )
                }
            }
        }
    }

    if (showAddHost) {
        AddHostDialog(
            onDismiss = { showAddHost = false },
            onSave = { name, addr, port, mac ->
                onAddHost(name, addr, port, mac)
                showAddHost = false
            }
        )
    }

    editingProfileItem?.let { item ->
        val key = "${item.providerId.wireValue}:${item.id}"
        val existing = state.gameProfiles[key]
        var res by remember(key) { mutableStateOf(existing?.resolution) }
        var fps by remember(key) { mutableStateOf(existing?.targetFps) }
        var hdr by remember(key) { mutableStateOf(existing?.preferHdr10) }

        AlertDialog(
            onDismissRequest = { editingProfileItem = null },
            title = { Text("Per-Game Profile: ${item.title}") },
            text = {
                Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                    Text("Resolution", style = MaterialTheme.typography.labelLarge)
                    Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                        listOf(null to "Global", StreamResolution.P1080 to "1080p", StreamResolution.P1440 to "1440p", StreamResolution.UHD_4K to "4K").forEach { (r, lbl) ->
                            OutlinedButton(onClick = { res = r }, enabled = res != r) { Text(lbl) }
                        }
                    }
                    Text("Frame Rate", style = MaterialTheme.typography.labelLarge)
                    Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                        listOf(null to "Global", 60 to "60", 90 to "90", 120 to "120").forEach { (f, lbl) ->
                            OutlinedButton(onClick = { fps = f }, enabled = fps != f) { Text(lbl) }
                        }
                    }
                    Text("HDR10", style = MaterialTheme.typography.labelLarge)
                    Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                        listOf(null to "Global", true to "HDR", false to "SDR").forEach { (h, lbl) ->
                            OutlinedButton(onClick = { hdr = h }, enabled = hdr != h) { Text(lbl) }
                        }
                    }
                }
            },
            dismissButton = {
                TextButton(onClick = {
                    onDeleteGameProfile(key)
                    editingProfileItem = null
                }) { Text("Reset") }
            },
            confirmButton = {
                Button(onClick = {
                    onSaveGameProfile(key, GameProfileOverride(resolution = res, targetFps = fps, preferHdr10 = hdr))
                    editingProfileItem = null
                }) { Text("Save") }
            }
        )
    }
}

@Composable
private fun HostRowCard(
    host: ManualHostEntry,
    provider: ProviderDescriptor,
    onLaunchItem: (CatalogItem) -> Unit,
    onWakeHost: (String) -> Unit
) {
    Card(colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surfaceVariant)) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(12.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(10.dp)
        ) {
            Column(modifier = Modifier.weight(1f)) {
                Text(host.displayName, fontWeight = FontWeight.SemiBold)
                Text("${host.address}:${host.port}", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
            if (!host.macAddress.isNullOrBlank()) {
                IconButton(onClick = { onWakeHost(host.macAddress) }) {
                    Icon(Icons.Default.PowerSettingsNew, contentDescription = "Wake-on-LAN")
                }
            }
            Button(onClick = {
                onLaunchItem(
                    CatalogItem(
                        id = host.id,
                        providerId = provider.id,
                        title = host.displayName,
                        subtitle = "${host.address}:${host.port}",
                        isConsoleTarget = true,
                        supportsHdr = provider.supportsHdr10Bit,
                        supports120Hz = provider.supports120Hz,
                        metadata = mapOf("address" to host.address, "port" to host.port.toString())
                    )
                )
            }) {
                Text("Connect")
            }
        }
    }
}

@Composable
private fun CatalogRowCard(
    item: CatalogItem,
    isFavorite: Boolean,
    hasProfile: Boolean = false,
    onEditProfile: () -> Unit = {},
    onLaunchItem: (CatalogItem) -> Unit,
    onToggleFavorite: (CatalogItem) -> Unit
) {
    Card(colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surfaceVariant)) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(12.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(12.dp)
        ) {
            if (!item.artworkUrl.isNullOrBlank()) {
                AsyncImage(
                    model = item.artworkUrl,
                    contentDescription = item.title,
                    contentScale = ContentScale.Crop,
                    modifier = Modifier
                        .width(72.dp)
                        .height(44.dp)
                        .clip(RoundedCornerShape(8.dp))
                )
            }
            Column(modifier = Modifier.weight(1f)) {
                Text(item.title, fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis)
                Row(horizontalArrangement = Arrangement.spacedBy(6.dp), verticalAlignment = Alignment.CenterVertically) {
                    Text(item.subtitle, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    if (!item.metadata["gfnLastPlayedDate"].isNullOrBlank()) {
                        AssistChip(onClick = {}, label = { Text("Played") })
                    } else if (item.metadata["gfnInLibrary"] == "true") {
                        AssistChip(onClick = {}, label = { Text("In Library") })
                    }
                }
            }
            IconButton(onClick = onEditProfile) {
                Icon(
                    imageVector = Icons.Default.Tune,
                    contentDescription = "Per-Game Profile",
                    tint = if (hasProfile) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurfaceVariant
                )
            }
            IconButton(onClick = { onToggleFavorite(item) }) {
                Icon(
                    imageVector = if (isFavorite) Icons.Default.Star else Icons.Default.StarBorder,
                    contentDescription = "Toggle Favorite",
                    tint = if (isFavorite) Color(0xFFFBBF24) else MaterialTheme.colorScheme.onSurfaceVariant
                )
            }
            Button(onClick = { onLaunchItem(item) }) {
                Icon(Icons.Default.PlayArrow, contentDescription = null)
                Spacer(Modifier.width(4.dp))
                Text("Stream")
            }
        }
    }
}

@SuppressLint("SetJavaScriptEnabled")
@Composable
private fun PortalWebViewContainer(
    portalUrl: String,
    isGfn: Boolean,
    onAdoptGfnToken: (String) -> Unit
) {
    var webViewRef by remember { mutableStateOf<WebView?>(null) }

    Column(modifier = Modifier.fillMaxSize()) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 16.dp, vertical = 6.dp),
            horizontalArrangement = Arrangement.SpaceBetween,
            verticalAlignment = Alignment.CenterVertically
        ) {
            Text(
                "Persistent Portal WebView",
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant
            )
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                if (isGfn) {
                    FilledTonalButton(onClick = {
                        webViewRef?.evaluateJavascript(
                            """
                            (function() {
                              for (var i = 0; i < localStorage.length; i++) {
                                var v = localStorage.getItem(localStorage.key(i)) || '';
                                if (v.indexOf('eyJ') === 0 && v.split('.').length === 3) return v;
                              }
                              return '';
                            })();
                            """.trimIndent()
                        ) { raw ->
                            val clean = raw?.trim('"').orEmpty()
                            if (clean.startsWith("eyJ")) onAdoptGfnToken(clean)
                        }
                    }) {
                        Text("Sync Login")
                    }
                }
                OutlinedButton(onClick = { webViewRef?.reload() }) {
                    Text("Reload")
                }
            }
        }

        Box(modifier = Modifier.weight(1f).fillMaxWidth()) {
            AndroidView(
                modifier = Modifier.fillMaxSize(),
                factory = { ctx ->
                    WebView(ctx).apply {
                        CookieManager.getInstance().setAcceptCookie(true)
                        CookieManager.getInstance().setAcceptThirdPartyCookies(this, true)
                        settings.javaScriptEnabled = true
                        settings.domStorageEnabled = true
                        settings.mediaPlaybackRequiresUserGesture = false
                        settings.cacheMode = WebSettings.LOAD_DEFAULT
                        if (isGfn) {
                            settings.userAgentString = GfnEndpoints.USER_AGENT
                        }
                        webChromeClient = WebChromeClient()
                        webViewClient = object : WebViewClient() {
                            override fun shouldOverrideUrlLoading(
                                view: WebView?,
                                request: WebResourceRequest?
                            ): Boolean = false
                        }
                        loadUrl(portalUrl)
                        webViewRef = this
                    }
                }
            )
        }
    }
}

@Composable
private fun AddHostDialog(
    onDismiss: () -> Unit,
    onSave: (String, String, Int, String?) -> Unit
) {
    var name by remember { mutableStateOf("") }
    var addr by remember { mutableStateOf("") }
    var port by remember { mutableStateOf("47989") }
    var mac by remember { mutableStateOf("") }

    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("Add Streaming Host / Console") },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                OutlinedTextField(value = name, onValueChange = { name = it }, label = { Text("Display Name") }, singleLine = true)
                OutlinedTextField(value = addr, onValueChange = { addr = it }, label = { Text("IP Address / Hostname") }, singleLine = true)
                OutlinedTextField(value = port, onValueChange = { port = it }, label = { Text("Port") }, singleLine = true)
                OutlinedTextField(value = mac, onValueChange = { mac = it }, label = { Text("MAC Address for WOL (Optional)") }, singleLine = true)
            }
        },
        confirmButton = {
            Button(onClick = {
                if (addr.isNotBlank()) onSave(name, addr, port.toIntOrNull() ?: 47989, mac)
            }) {
                Text("Save")
            }
        },
        dismissButton = {
            TextButton(onClick = onDismiss) { Text("Cancel") }
        }
    )
}
