package com.spencershulem.prismplay.ui

import android.net.Uri
import androidx.browser.customtabs.CustomTabsIntent
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.CloudQueue
import androidx.compose.material.icons.filled.Home
import androidx.compose.material.icons.filled.Settings
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.NavigationBar
import androidx.compose.material3.NavigationBarItem
import androidx.compose.material3.NavigationRail
import androidx.compose.material3.NavigationRailItem
import androidx.compose.material3.Scaffold
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import com.spencershulem.prismplay.core.ProviderId

@Composable
fun PrismPlayRoot(viewModel: PrismPlayViewModel) {
    val state by viewModel.uiState.collectAsState()
    val context = LocalContext.current
    val snackbarHostState = remember { SnackbarHostState() }

    LaunchedEffect(state.pendingOAuthUrl) {
        val url = state.pendingOAuthUrl ?: return@LaunchedEffect
        runCatching {
            CustomTabsIntent.Builder().build().launchUrl(context, Uri.parse(url))
        }
        viewModel.clearPendingOAuthUrl()
    }

    LaunchedEffect(state.noticeMessage) {
        val msg = state.noticeMessage ?: return@LaunchedEffect
        snackbarHostState.showSnackbar(msg)
        viewModel.clearNotice()
    }

    if (state.activeStreamItem != null || state.isSelfTestActive) {
        StreamSessionScreen(
            item = state.activeStreamItem,
            selfTestMode = state.isSelfTestActive,
            quality = state.activeEffectiveQuality,
            inputHub = viewModel.inputHub,
            gfnSession = state.activeGfnSession,
            xboxSession = state.activeXboxSession,
            streamStatus = state.streamStatus,
            showVirtualGamepad = state.showVirtualGamepad,
            showTelemetryHud = state.showTelemetryHud,
            onToggleVirtualGamepad = { viewModel.toggleVirtualGamepad() },
            onToggleTelemetryHud = { viewModel.toggleTelemetryHud() },
            onApplySafeProfile = { viewModel.applySafeProfile() },
            onXboxExchangeSdp = { offerSdp -> viewModel.xboxExchangeSdpBlocking(offerSdp) },
            onXboxExchangeIce = { candidatesJson -> viewModel.xboxExchangeIceBlocking(candidatesJson) },
            onClose = { viewModel.closeStream() }
        )
        return
    }

    val selectedProvider = state.providers.firstOrNull { "provider:${it.id.wireValue}" == state.selectedRoute }

    BoxWithConstraints(modifier = Modifier.fillMaxSize()) {
        val useRail = maxWidth >= 680.dp

        Scaffold(
            snackbarHost = { SnackbarHost(snackbarHostState) },
            bottomBar = {
                if (!useRail) {
                    NavigationBar {
                        NavigationBarItem(
                            selected = state.selectedRoute == "home",
                            onClick = { viewModel.selectRoute("home") },
                            icon = { Icons.Default.Home.let { androidx.compose.material3.Icon(it, contentDescription = null) } },
                            label = { Text("Home") }
                        )
                        NavigationBarItem(
                            selected = state.selectedRoute == "provider:geforceNow",
                            onClick = { viewModel.selectRoute("provider:geforceNow") },
                            icon = { androidx.compose.material3.Icon(Icons.Default.CloudQueue, contentDescription = null) },
                            label = { Text("GFN") }
                        )
                        NavigationBarItem(
                            selected = state.selectedRoute == "settings",
                            onClick = { viewModel.selectRoute("settings") },
                            icon = { androidx.compose.material3.Icon(Icons.Default.Settings, contentDescription = null) },
                            label = { Text("Settings") }
                        )
                    }
                }
            }
        ) { innerPadding ->
            Row(
                modifier = Modifier
                    .fillMaxSize()
                    .padding(innerPadding)
            ) {
                if (useRail) {
                    NavigationRail {
                        NavigationRailItem(
                            selected = state.selectedRoute == "home",
                            onClick = { viewModel.selectRoute("home") },
                            icon = { androidx.compose.material3.Icon(Icons.Default.Home, contentDescription = null) },
                            label = { Text("Home") }
                        )
                        state.providers.take(4).forEach { p ->
                            NavigationRailItem(
                                selected = state.selectedRoute == "provider:${p.id.wireValue}",
                                onClick = { viewModel.selectRoute("provider:${p.id.wireValue}") },
                                icon = { androidx.compose.material3.Icon(Icons.Default.CloudQueue, contentDescription = null) },
                                label = { Text(p.shortTag) }
                            )
                        }
                        NavigationRailItem(
                            selected = state.selectedRoute == "settings",
                            onClick = { viewModel.selectRoute("settings") },
                            icon = { androidx.compose.material3.Icon(Icons.Default.Settings, contentDescription = null) },
                            label = { Text("Settings") }
                        )
                    }
                }

                Box(modifier = Modifier.weight(1f).fillMaxSize()) {
                    when {
                        state.selectedRoute == "home" -> HomeHubScreen(
                            state = state,
                            onSelectProvider = { id -> viewModel.selectRoute("provider:${id.wireValue}") },
                            onLaunchItem = { item -> viewModel.launchItem(item) },
                            onClearRecents = { viewModel.clearRecents() },
                            onOpenSelfTest = { viewModel.startSelfTest() }
                        )

                        state.selectedRoute == "settings" -> SettingsScreen(
                            state = state,
                            onQualityChange = { viewModel.updateQuality(it) },
                            onExportSyncBundle = { viewModel.exportSyncBundleJson() },
                            onImportSyncBundle = { raw -> viewModel.importSyncBundleJson(raw) },
                            onSubmitFeedback = { cat, msg, name, email, svc, cb ->
                                viewModel.submitFeedback(cat, msg, name, email, svc, cb)
                            }
                        )

                        selectedProvider != null -> ProviderDetailScreen(
                            provider = selectedProvider,
                            state = state,
                            onSearchChange = { viewModel.updateSearchQuery(selectedProvider.id, it) },
                            onRefresh = { viewModel.discoverLan(selectedProvider.id) },
                            onSignInOAuth = { viewModel.startGfnOAuth() },
                            onStartDeviceCode = { viewModel.startXboxDeviceCode() },
                            onSignOut = {
                                if (selectedProvider.id == ProviderId.XBOX_CLOUD || selectedProvider.id == ProviderId.XBOX_REMOTE) {
                                    viewModel.signOutXbox()
                                } else {
                                    viewModel.signOutGfn()
                                }
                            },
                            onLaunchItem = { viewModel.launchItem(it) },
                            onToggleFavorite = { viewModel.toggleFavorite(it) },
                            onAddHost = { name, addr, port, mac ->
                                viewModel.addHost(selectedProvider.id, name, addr, port, mac)
                            },
                            onWakeHost = { mac -> viewModel.wakeHost(mac) },
                            onAdoptGfnToken = { jwt -> viewModel.adoptGfnPortalToken(jwt) },
                            onSaveGameProfile = { key, profile -> viewModel.saveGameProfile(key, profile) },
                            onDeleteGameProfile = { key -> viewModel.deleteGameProfile(key) }
                        )
                    }
                }
            }
        }
    }

    state.xboxPrompt?.let { prompt ->
        AlertDialog(
            onDismissRequest = { viewModel.dismissXboxPrompt() },
            title = { Text("Microsoft Device Code") },
            text = {
                Column {
                    Text("Visit ${prompt.verificationUri} and enter code:")
                    Text(prompt.userCode, style = MaterialTheme.typography.headlineMedium)
                }
            },
            confirmButton = {
                TextButton(onClick = { viewModel.dismissXboxPrompt() }) { Text("Done") }
            }
        )
    }
}
