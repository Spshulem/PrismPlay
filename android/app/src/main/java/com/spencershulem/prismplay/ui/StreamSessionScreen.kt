package com.spencershulem.prismplay.ui

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.Gamepad
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.withFrameNanos
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import com.spencershulem.prismplay.core.CatalogItem
import com.spencershulem.prismplay.core.StreamQualityConfig
import com.spencershulem.prismplay.streaming.GamepadInputHub

@Composable
fun StreamSessionScreen(
    item: CatalogItem?,
    selfTestMode: Boolean,
    quality: StreamQualityConfig,
    inputHub: GamepadInputHub,
    onClose: () -> Unit
) {
    val gamepad by inputHub.state.collectAsState()
    val controllerName by inputHub.controllerName.collectAsState()
    var sweepX by remember { mutableFloatStateOf(0f) }
    var measuredFps by remember { mutableIntStateOf(0) }

    LaunchedEffect(Unit) {
        var frames = 0
        var windowStart = 0L
        while (true) {
            withFrameNanos { frameTime ->
                if (windowStart == 0L) windowStart = frameTime
                frames++
                sweepX = (sweepX + 0.008f) % 1f
                val elapsedNs = frameTime - windowStart
                if (elapsedNs >= 500_000_000L) {
                    measuredFps = ((frames * 1_000_000_000L) / elapsedNs).toInt()
                    frames = 0
                    windowStart = frameTime
                }
            }
        }
    }

    Box(
        modifier = Modifier
            .fillMaxSize()
            .background(Color(0xFF020408))
    ) {
        Canvas(modifier = Modifier.fillMaxSize()) {
            drawRect(
                brush = Brush.linearGradient(
                    listOf(Color(0xFF07111F), Color(0xFF0E223D), Color(0xFF111326))
                )
            )
            // 120Hz frame-pacing sweep bar
            drawRect(
                color = Color(0xFF38BDF8),
                topLeft = Offset(size.width * sweepX, size.height * 0.22f),
                size = Size(14f, size.height * 0.52f)
            )
            // 10-bit gradient bar
            drawRect(
                brush = Brush.horizontalGradient(
                    listOf(Color.Red, Color.Green, Color.Blue, Color.White)
                ),
                topLeft = Offset(size.width * 0.1f, size.height * 0.82f),
                size = Size(size.width * 0.8f, 22f)
            )
            // Live controller stick reticle
            val cx = size.width * 0.5f + gamepad.leftStickX * 200f
            val cy = size.height * 0.5f + gamepad.leftStickY * 200f
            drawCircle(
                color = Color(0xFF34D399),
                radius = 36f,
                center = Offset(cx, cy),
                style = Stroke(width = 5f)
            )
        }

        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(16.dp)
                .align(Alignment.TopCenter),
            horizontalArrangement = Arrangement.SpaceBetween,
            verticalAlignment = Alignment.CenterVertically
        ) {
            Surface(
                color = Color(0xCC0F172A),
                shape = RoundedCornerShape(12.dp)
            ) {
                Column(modifier = Modifier.padding(horizontal = 14.dp, vertical = 8.dp)) {
                    Text(
                        if (selfTestMode) "5K / 120Hz Video Lab · $measuredFps FPS"
                        else "${item?.title ?: "Stream"} · $measuredFps FPS",
                        fontWeight = FontWeight.Bold
                    )
                    Text(
                        "${quality.resolution.label} · ${quality.videoCodec.name} · ${quality.clampedBitrateMbps()} Mbps",
                        style = MaterialTheme.typography.bodySmall,
                        color = Color(0xFF94A3B8)
                    )
                }
            }

            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                Button(onClick = { inputHub.pulseRumble() }) {
                    Icon(Icons.Default.Gamepad, contentDescription = null)
                    Text(" ${controllerName.take(16)}")
                }
                Button(
                    onClick = onClose,
                    colors = ButtonDefaults.buttonColors(containerColor = Color(0xFFDC2626))
                ) {
                    Icon(Icons.Default.Close, contentDescription = null)
                    Text(" Disconnect")
                }
            }
        }
    }
}
