package com.spencershulem.prismplay.streaming

import android.media.MediaCodec
import android.media.MediaFormat
import android.os.Build
import android.view.Surface
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import java.io.ByteArrayOutputStream
import java.net.DatagramPacket
import java.net.DatagramSocket

class DirectVideoDecoder(
    private val mimeType: String,
    private val width: Int,
    private val height: Int,
    private val udpPort: Int,
    private val onStatus: (String) -> Unit,
    private val onFrameDecoded: (Int) -> Unit
) {
    private var codec: MediaCodec? = null
    private var job: Job? = null
    private var socket: DatagramSocket? = null

    private companion object {
        val START_CODE = byteArrayOf(0, 0, 0, 1)
    }

    private class DirectByteArrayOutputStream(initialCapacity: Int) : ByteArrayOutputStream(initialCapacity) {
        fun rawBuffer(): ByteArray = buf
    }

    fun start(surface: Surface, scope: CoroutineScope) {
        stop()
        job = scope.launch(Dispatchers.IO) {
            runCatching {
                val format = MediaFormat.createVideoFormat(mimeType, width, height)
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                    format.setInteger(MediaFormat.KEY_LOW_LATENCY, 1)
                }
                val mc = MediaCodec.createDecoderByType(mimeType)
                mc.configure(format, surface, null, 0)
                mc.start()
                codec = mc

                val sock = DatagramSocket(udpPort)
                sock.receiveBufferSize = 4 * 1024 * 1024
                sock.soTimeout = 1000
                socket = sock
                onStatus("Hardware MediaCodec ($mimeType) listening on UDP :$udpPort")

                val packetBuf = ByteArray(65536)
                val pkt = DatagramPacket(packetBuf, packetBuf.size)
                val frameOut = DirectByteArrayOutputStream(262_144)
                val info = MediaCodec.BufferInfo()
                var fpsCount = 0
                var windowStart = System.currentTimeMillis()
                var ptsUs = 0L

                while (isActive) {
                    try {
                        pkt.length = packetBuf.size
                        sock.receive(pkt)
                        if (pkt.length > 12) {
                            val headerOffset = parseRtpOffset(packetBuf, pkt.length)
                            if (headerOffset < pkt.length) {
                                if (!(packetBuf[headerOffset] == 0.toByte() && packetBuf[headerOffset + 1] == 0.toByte() && packetBuf[headerOffset + 2] == 1.toByte())) {
                                    frameOut.write(START_CODE)
                                }
                                frameOut.write(packetBuf, headerOffset, pkt.length - headerOffset)
                                val marker = (packetBuf[1].toInt() and 0x80) != 0
                                if (marker && frameOut.size() > 0) {
                                    val size = frameOut.size()
                                    val inIdx = mc.dequeueInputBuffer(5_000)
                                    if (inIdx >= 0) {
                                        mc.getInputBuffer(inIdx)?.apply {
                                            clear()
                                            put(frameOut.rawBuffer(), 0, size)
                                        }
                                        mc.queueInputBuffer(inIdx, 0, size, ptsUs, 0)
                                        ptsUs += 8_333L
                                    }
                                    frameOut.reset()
                                }
                            }
                        }
                    } catch (_: Exception) {
                        // Socket timeout or partial frame
                    }

                    var outIdx = mc.dequeueOutputBuffer(info, 0)
                    while (outIdx >= 0) {
                        mc.releaseOutputBuffer(outIdx, true)
                        fpsCount += 1
                        val now = System.currentTimeMillis()
                        if (now - windowStart >= 1000L) {
                            onFrameDecoded(fpsCount)
                            fpsCount = 0
                            windowStart = now
                        }
                        outIdx = mc.dequeueOutputBuffer(info, 0)
                    }
                }
            }.onFailure { err ->
                onStatus("Direct MediaCodec notice: ${err.message}")
            }
        }
    }

    private fun parseRtpOffset(pkt: ByteArray, len: Int): Int {
        if (len < 12 || ((pkt[0].toInt() ushr 6) and 3) != 2) return 0
        val cc = pkt[0].toInt() and 0x0F
        val hasExt = (pkt[0].toInt() and 0x10) != 0
        var off = 12 + cc * 4
        if (hasExt && off + 4 <= len) {
            val extWords = ((pkt[off + 2].toInt() and 0xFF) shl 8) or (pkt[off + 3].toInt() and 0xFF)
            off += 4 + extWords * 4
        }
        return off.coerceAtMost(len)
    }

    fun stop() {
        job?.cancel()
        job = null
        runCatching { socket?.close() }
        socket = null
        runCatching {
            codec?.stop()
            codec?.release()
        }
        codec = null
    }
}
