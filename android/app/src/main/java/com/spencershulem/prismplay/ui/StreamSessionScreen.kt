package com.spencershulem.prismplay.ui

import android.Manifest
import android.annotation.SuppressLint
import android.content.pm.PackageManager
import android.net.http.SslError
import android.os.Handler
import android.os.Looper
import android.util.Base64
import android.view.SurfaceHolder
import android.view.SurfaceView
import android.webkit.JavascriptInterface
import android.webkit.SslErrorHandler
import android.webkit.WebChromeClient
import android.webkit.WebSettings
import android.webkit.WebView
import android.webkit.WebViewClient
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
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
import androidx.compose.material.icons.automirrored.filled.Send
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.Gamepad
import androidx.compose.material.icons.filled.Mic
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.Switch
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
import androidx.compose.runtime.rememberCoroutineScope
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
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.core.content.ContextCompat
import com.spencershulem.prismplay.core.CatalogItem
import com.spencershulem.prismplay.core.ProviderId
import com.spencershulem.prismplay.core.StreamQualityConfig
import com.spencershulem.prismplay.core.StreamResolution
import com.spencershulem.prismplay.core.StreamVideoCodec
import com.spencershulem.prismplay.providers.GfnInputCodec
import com.spencershulem.prismplay.providers.GfnSdpMunger
import com.spencershulem.prismplay.providers.GfnSessionAllocation
import com.spencershulem.prismplay.providers.XboxActiveSession
import com.spencershulem.prismplay.providers.XboxInputCodec
import com.spencershulem.prismplay.streaming.DirectVideoDecoder
import com.spencershulem.prismplay.streaming.GamepadButtonBits
import com.spencershulem.prismplay.streaming.GamepadInputHub
import com.spencershulem.prismplay.streaming.VoiceDictationHelper
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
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
    xboxSession: XboxActiveSession? = null,
    streamStatus: String? = null,
    showVirtualGamepad: Boolean = false,
    showTelemetryHud: Boolean = true,
    onToggleVirtualGamepad: () -> Unit = {},
    onToggleTelemetryHud: () -> Unit = {},
    onApplySafeProfile: () -> Unit = {},
    onXboxExchangeSdp: (String) -> String = { error("Xbox SDP bridge unavailable") },
    onXboxExchangeIce: (String) -> String = { "[]" },
    onClose: () -> Unit
) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val controllerName by inputHub.controllerName.collectAsState()
    var sweepX by remember { mutableFloatStateOf(0f) }
    var measuredFps by remember { mutableIntStateOf(0) }
    var liveStatsDims by remember { mutableStateOf("") }
    var networkRttMs by remember { mutableIntStateOf(0) }
    var networkLossPct by remember { mutableFloatStateOf(0f) }
    var bridgeStatus by remember(gfnSession?.sessionId, xboxSession?.sessionUrl) { mutableStateOf<String?>(null) }
    var webViewRef by remember { mutableStateOf<WebView?>(null) }
    var showQuickMenu by remember { mutableStateOf(false) }
    var showDictationBar by remember { mutableStateOf(false) }
    var dictationText by remember { mutableStateOf("") }
    var chatPrefix by remember { mutableStateOf("") }
    var mmoChatMode by remember { mutableStateOf(true) }
    var isDictating by remember { mutableStateOf(false) }
    var lastChordMs by remember { mutableStateOf(0L) }

    val signalingUrl = gfnSession?.signalingUrl?.takeIf { !selfTestMode && it.isNotBlank() }
    val hasWebRtcPlayer = !selfTestMode && (signalingUrl != null || xboxSession != null)
    val isDirectNativeVideo = !selfTestMode && (item?.providerId == ProviderId.MOONLIGHT || item?.providerId == ProviderId.PLAYSTATION_REMOTE)
    val sessionKey = gfnSession?.sessionId ?: xboxSession?.sessionUrl ?: ""

    fun sendDictatedChat(raw: String) {
        val cleaned = raw.trim()
        val view = webViewRef ?: return
        if (cleaned.isEmpty()) return
        val full = "$chatPrefix$cleaned"
        val pkts = GfnInputCodec.encodeTextSequence(full, pressEnterBefore = mmoChatMode, pressEnterAfter = true)
        scope.launch {
            for (pkt in pkts) {
                val b64 = Base64.encodeToString(pkt, Base64.NO_WRAP)
                view.evaluateJavascript("window.PrismSendInputBytes && window.PrismSendInputBytes('$b64')", null)
                delay(14L)
            }
        }
        dictationText = ""
    }

    val dictationHelper = remember(context) {
        VoiceDictationHelper(
            context = context,
            onListeningChanged = { isDictating = it },
            onPartialText = { dictationText = it },
            onFinalText = {
                dictationText = it
                sendDictatedChat(it)
            },
            onErrorText = { err -> bridgeStatus = err }
        )
    }
    DisposableEffect(Unit) {
        onDispose { dictationHelper.destroy() }
    }
    val audioPermLauncher = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
        if (granted) dictationHelper.startListening() else bridgeStatus = "Microphone permission needed for dictation."
    }

    val menuChordMask1 = GamepadButtonBits.LEFT_SHOULDER or GamepadButtonBits.RIGHT_SHOULDER or GamepadButtonBits.START
    val menuChordMask2 = GamepadButtonBits.BACK or GamepadButtonBits.START
    LaunchedEffect(inputHub) {
        inputHub.state.collect { st ->
            val hit = (st.buttons and menuChordMask1) == menuChordMask1 ||
                (st.buttons and menuChordMask2) == menuChordMask2
            if (hit) {
                val now = System.currentTimeMillis()
                if (now - lastChordMs > 600L) {
                    lastChordMs = now
                    showQuickMenu = !showQuickMenu
                }
            }
        }
    }

    if (!hasWebRtcPlayer && !isDirectNativeVideo) {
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
    } else if (hasWebRtcPlayer) {
        LaunchedEffect(sessionKey, webViewRef) {
            val view = webViewRef ?: return@LaunchedEffect
            var seq = 1
            var lastSent: com.spencershulem.prismplay.core.GamepadInputState? = null
            var lastSentMs = 0L
            while (isActive) {
                val st = inputHub.state.value
                val now = System.currentTimeMillis()
                if (st != lastSent || (now - lastSentMs) >= 100L) {
                    lastSent = st
                    lastSentMs = now
                    if (xboxSession != null) {
                        val pkt = XboxInputCodec.encodeGamepadReport(st, sequence = seq++)
                        val b64 = Base64.encodeToString(pkt, Base64.NO_WRAP)
                        view.evaluateJavascript(
                            "window.PrismSendXboxBinary && window.PrismSendXboxBinary('$b64')",
                            null
                        )
                    } else {
                        val encoded = GfnInputCodec.encodeGamepad(st, sequence = seq++)
                        val b64 = Base64.encodeToString(encoded, Base64.NO_WRAP)
                        view.evaluateJavascript("window.PrismSendInputBytes && window.PrismSendInputBytes('$b64')", null)
                    }
                }
                delay(16L)
            }
        }

        DisposableEffect(sessionKey) {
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
        if (hasWebRtcPlayer) {
            val mainHandler = remember { Handler(Looper.getMainLooper()) }
            val (w, h) = quality.effectiveDimensions()
            val configJson = remember(sessionKey, signalingUrl, xboxSession?.sessionUrl, w, h) {
                if (gfnSession != null && signalingUrl != null) {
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
                } else {
                    JsonObject(
                        mapOf(
                            "objectFit" to JsonPrimitive("contain"),
                            "authJson" to JsonPrimitive(XboxInputCodec.controlAuthorizationJson()),
                            "gamepadAddedJson" to JsonPrimitive(XboxInputCodec.gamepadChangedJson(0, true))
                        )
                    ).toString()
                }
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
                            fun onStats(fps: Int, vw: Int, vh: Int, rttMs: Int, lossPct: Float) {
                                mainHandler.post {
                                    measuredFps = fps
                                    if (vw > 0 && vh > 0) liveStatsDims = "${vw}x${vh}"
                                    networkRttMs = rttMs
                                    networkLossPct = lossPct
                                }
                            }

                            @JavascriptInterface
                            fun onXboxVibration(b64: String) {
                                val bytes = runCatching { Base64.decode(b64, Base64.DEFAULT) }.getOrNull() ?: return
                                val cmd = XboxInputCodec.decodeVibrationPacket(bytes)
                                if (cmd != null && quality.enableHaptics && (cmd.leftMotor > 0.05f || cmd.rightMotor > 0.05f)) {
                                    mainHandler.post { inputHub.pulseRumble(cmd.durationMs) }
                                }
                            }

                            @JavascriptInterface
                            fun mungeSdp(sdp: String): String {
                                val normalized = GfnSdpMunger.normalizeRemoteOffer(sdp)
                                return GfnSdpMunger.preferCodec(normalized, quality.videoCodec, quality.preferHdr10)
                            }

                            @JavascriptInterface
                            fun xboxExchangeSdp(offerSdp: String): String = onXboxExchangeSdp(offerSdp)

                            @JavascriptInterface
                            fun xboxExchangeIce(candidatesJson: String): String = onXboxExchangeIce(candidatesJson)
                        }
                        addJavascriptInterface(bridge, "PrismAndroidBridge")

                        var startedKey = ""
                        webViewClient = object : WebViewClient() {
                            override fun onPageFinished(view: WebView, url: String?) {
                                if (startedKey != sessionKey) {
                                    startedKey = sessionKey
                                    val quoted = JsonPrimitive(configJson).toString()
                                    if (xboxSession != null) {
                                        view.evaluateJavascript(
                                            "window.PrismStartXboxStream && window.PrismStartXboxStream($quoted)",
                                            null
                                        )
                                    } else {
                                        view.evaluateJavascript(
                                            "window.PrismStartGfnStream && window.PrismStartGfnStream($quoted)",
                                            null
                                        )
                                    }
                                }
                            }

                            override fun onReceivedSslError(
                                view: WebView?,
                                handler: SslErrorHandler,
                                error: SslError
                            ) {
                                val host = runCatching { URL(error.url).host }.getOrNull().orEmpty()
                                val rigAllowed = host.isNotEmpty() && (
                                    host == (gfnSession?.serverIp ?: "") ||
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
        } else if (isDirectNativeVideo) {
            val (w, h) = quality.effectiveDimensions()
            val mime = if (quality.videoCodec == StreamVideoCodec.H264) "video/avc" else "video/hevc"
            val udpPort = if (item.providerId == ProviderId.MOONLIGHT) 47998 else 9296
            val decoder = remember(item.id, mime) {
                DirectVideoDecoder(
                    mimeType = mime,
                    width = w,
                    height = h,
                    udpPort = udpPort,
                    onStatus = { bridgeStatus = it },
                    onFrameDecoded = { measuredFps = it }
                )
            }
            DisposableEffect(decoder) {
                onDispose { decoder.stop() }
            }
            AndroidView(
                modifier = Modifier.fillMaxSize(),
                factory = { ctx ->
                    SurfaceView(ctx).apply {
                        holder.addCallback(object : SurfaceHolder.Callback {
                            override fun surfaceCreated(holder: SurfaceHolder) {
                                decoder.start(holder.surface, scope)
                            }
                            override fun surfaceChanged(holder: SurfaceHolder, format: Int, width: Int, height: Int) {}
                            override fun surfaceDestroyed(holder: SurfaceHolder) {
                                decoder.stop()
                            }
                        })
                    }
                }
            )
        } else {
            val selfTestGamepad by inputHub.state.collectAsState()
            val bgBrush = remember {
                Brush.linearGradient(
                    listOf(Color(0xFF07111F), Color(0xFF0E223D), Color(0xFF111326))
                )
            }
            val rampBrush = remember {
                Brush.horizontalGradient(
                    listOf(Color.Red, Color.Green, Color.Blue, Color.White)
                )
            }
            Canvas(modifier = Modifier.fillMaxSize()) {
                drawRect(brush = bgBrush)
                // 120Hz frame-pacing sweep bar
                drawRect(
                    color = Color(0xFF38BDF8),
                    topLeft = Offset(size.width * sweepX, size.height * 0.22f),
                    size = Size(14f, size.height * 0.52f)
                )
                // 10-bit gradient bar
                drawRect(
                    brush = rampBrush,
                    topLeft = Offset(size.width * 0.1f, size.height * 0.82f),
                    size = Size(size.width * 0.8f, 22f)
                )
                // Live controller stick reticle
                val cx = size.width * 0.5f + selfTestGamepad.leftStickX * 200f
                val cy = size.height * 0.5f + selfTestGamepad.leftStickY * 200f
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
            if (showTelemetryHud) {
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
                                if (networkRttMs > 0 || networkLossPct > 0f) {
                                    val netLabel = when {
                                        networkLossPct > 1.5f || networkRttMs > 85 -> "Net: Poor"
                                        networkLossPct > 0.4f || networkRttMs > 45 -> "Net: Fair"
                                        else -> "Net: Good"
                                    }
                                    "$netLabel (${networkRttMs}ms)"
                                } else null,
                                statusSuffix
                            ).joinToString(" · "),
                            style = MaterialTheme.typography.bodySmall,
                            color = Color(0xFF94A3B8)
                        )
                        if ((networkLossPct > 1.5f || networkRttMs > 85) && quality.resolution != StreamResolution.P1080) {
                            OutlinedButton(onClick = onApplySafeProfile) {
                                Text("Switch to 1080p 60Hz SDR", color = Color(0xFFFBBF24))
                            }
                        }
                    }
                }
            } else {
                Box {}
            }

            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                if (!selfTestMode) {
                    OutlinedButton(onClick = { showDictationBar = !showDictationBar }) {
                        Icon(Icons.Default.Mic, contentDescription = "Dictate Chat", tint = Color.White)
                    }
                }
                OutlinedButton(onClick = { showQuickMenu = !showQuickMenu }) {
                    Text("Menu", color = Color.White)
                }
                OutlinedButton(onClick = onToggleVirtualGamepad) {
                    Text(if (showVirtualGamepad) "Hide Pad" else "Pad", color = Color.White)
                }
                Button(onClick = { inputHub.pulseRumble() }) {
                    Icon(Icons.Default.Gamepad, contentDescription = null)
                    Text(" ${controllerName.take(12)}")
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

        if (showQuickMenu) {
            Box(
                modifier = Modifier
                    .fillMaxSize()
                    .background(Color(0xAA020617)),
                contentAlignment = Alignment.Center
            ) {
                Surface(
                    color = Color(0xEE0F172A),
                    shape = RoundedCornerShape(16.dp),
                    modifier = Modifier.padding(24.dp)
                ) {
                    Column(
                        modifier = Modifier.padding(20.dp),
                        verticalArrangement = Arrangement.spacedBy(10.dp)
                    ) {
                        Text("PrismPlay Quick Menu", fontWeight = FontWeight.Bold, color = Color.White)
                        Text(
                            "Chord Guide: Press L1 + R1 + Start (or Back + Start) anytime to toggle this menu.",
                            style = MaterialTheme.typography.bodySmall,
                            color = Color(0xFF94A3B8)
                        )
                        OutlinedButton(
                            onClick = { onToggleTelemetryHud() },
                            modifier = Modifier.fillMaxWidth()
                        ) { Text(if (showTelemetryHud) "Hide Stats HUD" else "Show Stats HUD", color = Color.White) }
                        OutlinedButton(
                            onClick = { onToggleVirtualGamepad() },
                            modifier = Modifier.fillMaxWidth()
                        ) { Text(if (showVirtualGamepad) "Hide Virtual Gamepad" else "Show Virtual Gamepad", color = Color.White) }
                        Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                            OutlinedButton(onClick = { showQuickMenu = false }) {
                                Text("Resume", color = Color.White)
                            }
                            Button(
                                onClick = onClose,
                                colors = ButtonDefaults.buttonColors(containerColor = Color(0xFFDC2626))
                            ) { Text("Disconnect") }
                        }
                    }
                }
            }
        }

        if (showDictationBar) {
            Surface(
                color = Color(0xEB0F172A),
                shape = RoundedCornerShape(16.dp),
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 20.dp, vertical = 18.dp)
                    .align(Alignment.BottomCenter)
            ) {
                Column(modifier = Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Row(horizontalArrangement = Arrangement.spacedBy(6.dp), verticalAlignment = Alignment.CenterVertically) {
                        listOf("" to "Direct", "/p " to "/p", "/g " to "/g", "/s " to "/s").forEach { (prefix, label) ->
                            OutlinedButton(onClick = { chatPrefix = prefix }, enabled = chatPrefix != prefix) {
                                Text(label, color = Color.White)
                            }
                        }
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            Switch(checked = mmoChatMode, onCheckedChange = { mmoChatMode = it })
                            Text(" MMO Enter", color = Color.White, style = MaterialTheme.typography.bodySmall)
                        }
                    }
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
                        Button(onClick = {
                            if (isDictating) {
                                dictationHelper.stopListening()
                            } else if (ContextCompat.checkSelfPermission(context, Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED) {
                                dictationHelper.startListening()
                            } else {
                                audioPermLauncher.launch(Manifest.permission.RECORD_AUDIO)
                            }
                        }) {
                            Icon(Icons.Default.Mic, contentDescription = null)
                            Text(if (isDictating) " Stop" else " Speak")
                        }
                        OutlinedTextField(
                            value = dictationText,
                            onValueChange = { dictationText = it },
                            modifier = Modifier.weight(1f),
                            singleLine = true,
                            placeholder = { Text("Speak or type chat...") }
                        )
                        Button(onClick = { sendDictatedChat(dictationText) }) {
                            Icon(Icons.AutoMirrored.Filled.Send, contentDescription = "Send Chat")
                        }
                    }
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
