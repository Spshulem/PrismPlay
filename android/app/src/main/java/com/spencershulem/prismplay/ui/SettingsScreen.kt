package com.spencershulem.prismplay.ui

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Slider
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import com.spencershulem.prismplay.core.FeedbackCategory
import com.spencershulem.prismplay.core.StreamQualityConfig
import com.spencershulem.prismplay.core.StreamResolution
import com.spencershulem.prismplay.core.StreamVideoCodec

@Composable
fun SettingsScreen(
    state: PrismUiState,
    onQualityChange: (StreamQualityConfig) -> Unit,
    onExportSyncBundle: () -> String,
    onImportSyncBundle: (String) -> String,
    onSubmitFeedback: (FeedbackCategory, String, String?, String?, String?, (String) -> Unit) -> Unit
) {
    val q = state.quality
    val caps = state.capabilities
    var showFeedback by remember { mutableStateOf(false) }
    var syncJson by remember { mutableStateOf("") }
    var syncStatus by remember { mutableStateOf<String?>(null) }

    LazyColumn(
        modifier = Modifier.fillMaxSize(),
        contentPadding = PaddingValues(16.dp),
        verticalArrangement = Arrangement.spacedBy(14.dp)
    ) {
        item {
            Card(colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surfaceVariant)) {
                Column(modifier = Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    Text("Android Hardware Decoder & Display", fontWeight = FontWeight.Bold)
                    if (caps != null) {
                        Text(
                            "${caps.displayWidth}×${caps.displayHeight} @ ${caps.maxRefreshRateHz.toInt()}Hz · HDR: ${if (caps.supportsHdr) "Supported" else "SDR"}",
                            style = MaterialTheme.typography.bodySmall
                        )
                        Text(
                            "MediaCodec: HEVC Main10=${caps.supportsHevcMain10}, AV1=${caps.supportsAv1}, H.264=${caps.supportsH264}",
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant
                        )
                        caps.hardwareDecoders.forEach { dec ->
                            Text("• $dec", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        }
                    }
                }
            }
        }

        item {
            Card(colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surfaceVariant)) {
                Column(modifier = Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                    Text("Stream Quality & Codec", fontWeight = FontWeight.Bold)

                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        listOf(StreamResolution.AUTO, StreamResolution.P1080, StreamResolution.P1440, StreamResolution.UHD_4K).forEach { res ->
                            OutlinedButton(
                                onClick = { onQualityChange(q.copy(resolution = res)) },
                                enabled = q.resolution != res
                            ) {
                                Text(res.name)
                            }
                        }
                    }

                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        listOf(60, 90, 120).forEach { fps ->
                            OutlinedButton(
                                onClick = { onQualityChange(q.copy(targetFps = fps)) },
                                enabled = q.targetFps != fps
                            ) {
                                Text("${fps}Hz")
                            }
                        }
                    }

                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        StreamVideoCodec.entries.forEach { codec ->
                            OutlinedButton(
                                onClick = { onQualityChange(q.copy(videoCodec = codec)) },
                                enabled = q.videoCodec != codec
                            ) {
                                Text(codec.name)
                            }
                        }
                    }

                    Text("Max Bitrate: ${q.clampedBitrateMbps()} Mbps")
                    Slider(
                        value = q.clampedBitrateMbps().toFloat(),
                        onValueChange = { onQualityChange(q.copy(bitrateMbps = it.toInt())) },
                        valueRange = 5f..150f
                    )

                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.SpaceBetween,
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        Text("Prefer 10-bit HDR10")
                        Switch(checked = q.preferHdr10, onCheckedChange = { onQualityChange(q.copy(preferHdr10 = it)) })
                    }

                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.SpaceBetween,
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        Text("Controller Haptics")
                        Switch(checked = q.enableHaptics, onCheckedChange = { onQualityChange(q.copy(enableHaptics = it)) })
                    }
                }
            }
        }

        item {
            Card(colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surfaceVariant)) {
                Column(modifier = Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Text("Cross-Device Sync (Backup & Restore)", fontWeight = FontWeight.Bold)
                    Text(
                        "Export or import Favorites, Manual Hosts, Stream Settings, and Per-Game Profiles across Linux, Steam Deck, Windows, Android, and Apple devices.",
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant
                    )
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        OutlinedButton(onClick = {
                            syncJson = onExportSyncBundle()
                            syncStatus = "Exported sync bundle JSON below."
                        }) { Text("Export JSON") }
                        Button(
                            onClick = { syncStatus = onImportSyncBundle(syncJson) },
                            enabled = syncJson.isNotBlank()
                        ) { Text("Import JSON") }
                    }
                    OutlinedTextField(
                        value = syncJson,
                        onValueChange = { syncJson = it },
                        modifier = Modifier.fillMaxWidth(),
                        label = { Text("Sync Bundle JSON") },
                        maxLines = 4
                    )
                    syncStatus?.let { msg ->
                        Text(msg, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.primary)
                    }
                }
            }
        }

        item {
            Card(colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surfaceVariant)) {
                Column(modifier = Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Text("PrismPlay · Spencer Shulem · Context Limit", fontWeight = FontWeight.Bold)
                    Text(
                        "100% MIT Open Source, zero subscriptions, zero ads. Feedback goes straight to Context Limit.",
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant
                    )
                    Button(onClick = { showFeedback = true }) {
                        Text("Send Feedback to Context Limit")
                    }
                }
            }
        }
    }

    if (showFeedback) {
        FeedbackDialog(
            onDismiss = { showFeedback = false },
            onSubmit = onSubmitFeedback
        )
    }
}

@Composable
fun FeedbackDialog(
    onDismiss: () -> Unit,
    onSubmit: (FeedbackCategory, String, String?, String?, String?, (String) -> Unit) -> Unit
) {
    var message by remember { mutableStateOf("") }
    var name by remember { mutableStateOf("") }
    var email by remember { mutableStateOf("") }
    var resultText by remember { mutableStateOf<String?>(null) }

    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("Send Feedback") },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                OutlinedTextField(
                    value = message,
                    onValueChange = { message = it },
                    label = { Text("What worked or what broke?") },
                    minLines = 3
                )
                OutlinedTextField(value = name, onValueChange = { name = it }, label = { Text("Your name (optional)") }, singleLine = true)
                OutlinedTextField(value = email, onValueChange = { email = it }, label = { Text("Email (optional)") }, singleLine = true)
                if (resultText != null) {
                    Text(resultText!!, color = MaterialTheme.colorScheme.primary)
                }
            }
        },
        confirmButton = {
            Button(onClick = {
                onSubmit(FeedbackCategory.GENERAL, message, name.ifBlank { null }, email.ifBlank { null }, "Android") {
                    resultText = it
                }
            }) {
                Text("Send")
            }
        },
        dismissButton = {
            TextButton(onClick = onDismiss) { Text("Close") }
        }
    )
}
