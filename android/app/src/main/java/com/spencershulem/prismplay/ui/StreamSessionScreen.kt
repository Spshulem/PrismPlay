package com.spencershulem.prismplay.ui

import android.annotation.SuppressLint
import android.net.http.SslError
import android.os.Handler
import android.os.Looper
import android.util.Base64
import android.webkit.JavascriptInterface
import android.webkit.SslErrorHandler
import android.webkit.WebChromeClient
import android.webkit.WebSettings
import android.webkit.WebView
import android.webkit.WebViewClient
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.Gamepad
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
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
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import com.spencershulem.prismplay.core.CatalogItem
import com.spencershulem.prismplay.core.StreamQualityConfig
import com.spencershulem.prismplay.providers.GfnInputCodec
import com.spencershulem.prismplay.providers.GfnSdpMunger
import com.spencershulem.prismplay.providers.GfnSessionAllocation
import com.spencershulem.prismplay.streaming.GamepadButtonBits
import com.spencershulem.prismplay.streaming.GamepadInputHub
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import java.net.URL

@SuppressLint("SetJavaScriptEnabled")
@Composable
fun StreamSessionScreen(
    item: CatalogItem?,
    selfTestMode: Boolean,
    quality: StreamQualityConfig,
    inputHub: GamepadInputHub,
    gfnSession: GfnSessionAllocation? = null,
    streamStatus: String? = null,
    showVirtualGamepad: Boolean = false,
    onToggleVirtualGamepad: () -> Unit = {},
    onClose: () -> Unit
) {
    val gamepad by inputHub.state.collectAsState()
    val controllerName by inputHub.controllerName.collectAsState()
    var sweepX by remember { mutableFloatStateOf(0f) }
    var measuredFps by remember { mutableIntStateOf(0) }
    var liveStatsDims by remember { mutableStateOf("") }
    var bridgeStatus by remember(gfnSession?.sessionId) { mutableStateOf<String?>(null) }
    var webViewRef by remember { mutableStateOf<WebView?>(null) }
    val signalingUrl = gfnSession?.signalingUrl?.takeIf { !selfTestMode && it.isNotBlank() }

    if (signalingUrl == null) {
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
    } else {
        LaunchedEffect(gfnSession?.sessionId, webViewRef) {
            val view = webViewRef ?: return@LaunchedEffect
            var seq = 1
            while (isActive) {
                val encoded = GfnInputCodec.encodeGamepad(inputHub.state.value, sequence = seq++)
                val b64 = Base64.encodeToString(encoded, Base64.NO_WRAP)
                view.evaluateJavascript("window.PrismSendGamepadBytes && window.PrismSendGamepadBytes('$b64')", null)
                delay(16L)
            }
        }

        DisposableEffect(gfnSession?.sessionId) {
            onDispose {
                webViewRef?.evaluateJavascript("window.PrismStopStream && window.PrismStopStream()", null)
                webViewRef?.destroy()
                webViewRef = null
            }
        }
    }

    Box(
        modifier = Modifier
            .fillMaxSize()
            .background(Color(0xFF020408))
    ) {
        if (signalingUrl != null && gfnSession != null) {
            val mainHandler = remember { Handler(Looper.getMainLooper()) }
            val (w, h) = quality.effectiveDimensions()
            val configJson = remember(gfnSession.sessionId, signalingUrl, w, h) {
                val iceArr = JsonArray(
                    gfnSession.iceServers.map { srv ->
                        val fields = linkedMapOf<String, kotlinx.serialization.json.JsonElement>(
                            "urls" to JsonArray(srv.urls.map(::JsonPrimitive))
                        )
                        srv.username?.let { fields["username"] = JsonPrimitive(it) }
                        srv.credential?.let { fields["credential"] = JsonPrimitive(it) }
                        JsonObject(fields)
                    }
                )
                JsonObject(
                    mapOf(
                        "signalingUrl" to JsonPrimitive(signalingUrl),
                        "sessionId" to JsonPrimitive(gfnSession.sessionId),
                        "resolution" to JsonPrimitive("${w}x${h}"),
                        "objectFit" to JsonPrimitive("contain"),
                        "iceServers" to iceArr
                    )
                ).toString()
            }

            AndroidView(
                modifier = Modifier.fillMaxSize(),
                factory = { ctx ->
                    WebView(ctx).apply {
                        settings.javaScriptEnabled = true
                        settings.domStorageEnabled = true
                        settings.mediaPlaybackRequiresUserGesture = false
                        settings.mixedContentMode = WebSettings.MIXED_CONTENT_COMPATIBILITY_MODE
                        webChromeClient = WebChromeClient()

                        val bridge = object {
                            @JavascriptInterface
                            fun onStatus(msg: String) {
                                mainHandler.post { bridgeStatus = msg }
                            }

                            @JavascriptInterface
                            fun onVideoStarted() {
                                mainHandler.post { bridgeStatus = "Streaming live WebRTC" }
                            }

                            @JavascriptInterface
                            fun onStats(fps: Int, vw: Int, vh: Int) {
                                mainHandler.post {
                                    measuredFps = fps
                                    if (vw > 0 && vh > 0) liveStatsDims = "${vw}x${vh}"
                                }
                            }

                            @JavascriptInterface
                            fun mungeSdp(sdp: String): String {
                                val normalized = GfnSdpMunger.normalizeRemoteOffer(sdp)
                                return GfnSdpMunger.preferCodec(normalized, quality.videoCodec, quality.preferHdr10)
                            }
                        }
                        addJavascriptInterface(bridge, "PrismAndroidBridge")

                        var startedSession = ""
                        webViewClient = object : WebViewClient() {
                            override fun onPageFinished(view: WebView, url: String?) {
                                if (startedSession != gfnSession.sessionId) {
                                    startedSession = gfnSession.sessionId
                                    val quoted = JsonPrimitive(configJson).toString()
                                    view.evaluateJavascript(
                                        "window.PrismStartGfnStream && window.PrismStartGfnStream($quoted)",
                                        null
                                    )
                                }
                            }

                            override fun onReceivedSslError(
                                view: WebView?,
                                handler: SslErrorHandler,
                                error: SslError
                            ) {
                                val host = runCatching { URL(error.url).host }.getOrNull().orEmpty()
                                val rigAllowed = host.isNotEmpty() && (
                                    host == gfnSession.serverIp ||
                                        host.endsWith(".nvidiagrid.net") ||
                                        host.endsWith(".geforcenow.com")
                                    )
                                if (rigAllowed) handler.proceed() else handler.cancel()
                            }
                        }
                        loadUrl("file:///android_asset/webrtc_player.html")
                        webViewRef = this
                    }
                }
            )
        } else {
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
                    val statusSuffix = bridgeStatus ?: streamStatus
                    Text(
                        if (selfTestMode) "5K / 120Hz Video Lab · $measuredFps FPS"
                        else "${item?.title ?: "Stream"} · $measuredFps FPS" +
                            (if (liveStatsDims.isNotEmpty()) " ($liveStatsDims)" else ""),
                        fontWeight = FontWeight.Bold,
                        color = Color.White
                    )
                    Text(
                        listOfNotNull(
                            "${quality.resolution.label} · ${quality.videoCodec.name} · ${quality.clampedBitrateMbps()} Mbps",
                            statusSuffix
                        ).joinToString(" · "),
                        style = MaterialTheme.typography.bodySmall,
                        color = Color(0xFF94A3B8)
                    )
                }
            }

            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                OutlinedButton(onClick = onToggleVirtualGamepad) {
                    Text(if (showVirtualGamepad) "Hide Pad" else "Pad", color = Color.White)
                }
                Button(onClick = { inputHub.pulseRumble() }) {
                    Icon(Icons.Default.Gamepad, contentDescription = null)
                    Text(" ${controllerName.take(14)}")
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

        if (showVirtualGamepad) {
            VirtualGamepadOverlay(
                inputHub = inputHub,
                modifier = Modifier
                    .fillMaxWidth()
                    .align(Alignment.BottomCenter)
                    .padding(horizontal = 24.dp, vertical = 20.dp)
            )
        }
    }
}

@Composable
private fun VirtualGamepadOverlay(
    inputHub: GamepadInputHub,
    modifier: Modifier = Modifier
) {
    Row(
        modifier = modifier,
        horizontalArrangement = Arrangement.SpaceBetween,
        verticalAlignment = Alignment.Bottom
    ) {
        Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(6.dp)) {
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                VirtualPadButton("L1", GamepadButtonBits.LEFT_SHOULDER, inputHub, isCircle = false)
                VirtualPadButton("Back", GamepadButtonBits.BACK, inputHub, isCircle = false)
            }
            VirtualPadButton("▲", GamepadButtonBits.DPAD_UP, inputHub)
            Row(horizontalArrangement = Arrangement.spacedBy(32.dp)) {
                VirtualPadButton("◀", GamepadButtonBits.DPAD_LEFT, inputHub)
                VirtualPadButton("▶", GamepadButtonBits.DPAD_RIGHT, inputHub)
            }
            VirtualPadButton("▼", GamepadButtonBits.DPAD_DOWN, inputHub)
        }

        Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(6.dp)) {
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                VirtualPadButton("Start", GamepadButtonBits.START, inputHub, isCircle = false)
                VirtualPadButton("R1", GamepadButtonBits.RIGHT_SHOULDER, inputHub, isCircle = false)
            }
            VirtualPadButton("Y", GamepadButtonBits.Y, inputHub)
            Row(horizontalArrangement = Arrangement.spacedBy(32.dp)) {
                VirtualPadButton("X", GamepadButtonBits.X, inputHub)
                VirtualPadButton("B", GamepadButtonBits.B, inputHub)
            }
            VirtualPadButton("A", GamepadButtonBits.A, inputHub)
        }
    }
}

@Composable
private fun VirtualPadButton(
    label: String,
    maskBit: Int,
    inputHub: GamepadInputHub,
    isCircle: Boolean = true
) {
    Surface(
        color = Color(0x991E293B),
        shape = if (isCircle) CircleShape else RoundedCornerShape(10.dp),
        modifier = Modifier
            .size(if (isCircle) 52.dp else 58.dp, if (isCircle) 52.dp else 36.dp)
            .pointerInput(maskBit) {
                detectTapGestures(
                    onPress = {
                        inputHub.setVirtualButton(maskBit, true)
                        try {
                            tryAwaitRelease()
                        } finally {
                            inputHub.setVirtualButton(maskBit, false)
                        }
                    }
                )
            }
    ) {
        Box(contentAlignment = Alignment.Center) {
            Text(label, color = Color.White, fontWeight = FontWeight.Bold)
        }
    }
}
