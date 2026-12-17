package com.spencershulem.prismplay.streaming

import android.content.Context
import android.hardware.display.DisplayManager
import android.media.MediaCodecInfo
import android.media.MediaCodecList
import android.os.Build
import android.view.Display

data class AndroidMediaCapabilities(
    val displayWidth: Int,
    val displayHeight: Int,
    val maxRefreshRateHz: Float,
    val supportsHdr: Boolean,
    val supportsHevcMain10: Boolean,
    val supportsAv1: Boolean,
    val supportsH264: Boolean,
    val hardwareDecoders: List<String>
) {
    companion object {
        fun detect(context: Context): AndroidMediaCapabilities {
            val dm = context.getSystemService(Context.DISPLAY_SERVICE) as? DisplayManager
            val display = dm?.getDisplay(Display.DEFAULT_DISPLAY)
            val mode = display?.mode
            val width = mode?.physicalWidth ?: 1920
            val height = mode?.physicalHeight ?: 1080
            val maxHz = display?.supportedModes?.maxOfOrNull { it.refreshRate } ?: (mode?.refreshRate ?: 60f)
            val hdr = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
                display?.isHdr == true
            } else {
                @Suppress("DEPRECATION")
                display?.hdrCapabilities?.supportedHdrTypes?.isNotEmpty() == true
            }

            val codecs = MediaCodecList(MediaCodecList.REGULAR_CODECS).codecInfos
            var hevc10 = false
            var av1 = false
            var h264 = false
            val hwNames = mutableListOf<String>()

            for (info in codecs) {
                if (info.isEncoder) continue
                val isHardware = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                    info.isHardwareAccelerated
                } else {
                    !info.name.startsWith("OMX.google.") && !info.name.startsWith("c2.android.")
                }
                if (!isHardware) continue

                for (mime in info.supportedTypes) {
                    when (mime.lowercase()) {
                        "video/hevc" -> {
                            val caps = runCatching { info.getCapabilitiesForType(mime) }.getOrNull()
                            val has10Bit = caps?.profileLevels?.any {
                                it.profile == MediaCodecInfo.CodecProfileLevel.HEVCProfileMain10 ||
                                    it.profile == MediaCodecInfo.CodecProfileLevel.HEVCProfileMain10HDR10
                            } == true
                            if (has10Bit) hevc10 = true
                            hwNames.add("${info.name} (HEVC${if (has10Bit) " 10-bit" else ""})")
                        }
                        "video/av01" -> {
                            av1 = true
                            hwNames.add("${info.name} (AV1)")
                        }
                        "video/avc" -> {
                            h264 = true
                        }
                    }
                }
            }

            return AndroidMediaCapabilities(
                displayWidth = width,
                displayHeight = height,
                maxRefreshRateHz = maxHz,
                supportsHdr = hdr,
                supportsHevcMain10 = hevc10,
                supportsAv1 = av1,
                supportsH264 = h264,
                hardwareDecoders = hwNames.distinct().take(6)
            )
        }
    }
}
