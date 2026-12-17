package com.spencershulem.prismplay.core

import kotlinx.serialization.Serializable

@Serializable
enum class ProviderId(val wireValue: String) {
    GEFORCE_NOW("geforceNow"),
    XBOX_CLOUD("xboxCloud"),
    XBOX_REMOTE("xboxRemote"),
    PLAYSTATION_REMOTE("playStationRemote"),
    PLAYSTATION_CLOUD("playStationCloud"),
    BOOSTEROID("boosteroid"),
    AMAZON_LUNA("amazonLuna"),
    MOONLIGHT("moonlight")
}

enum class ProviderMaturity {
    READY,
    ROADMAP_STUB
}

data class ProviderDescriptor(
    val id: ProviderId,
    val displayName: String,
    val shortTag: String,
    val subtitle: String,
    val accentHex: Long,
    val maturity: ProviderMaturity = ProviderMaturity.READY,
    val supportsWebOAuth: Boolean = false,
    val supportsDeviceCodeAuth: Boolean = false,
    val supportsCatalog: Boolean = true,
    val supportsConsoleTargets: Boolean = false,
    val supportsHdr10Bit: Boolean = false,
    val supports120Hz: Boolean = false,
    val maxResolutionLabel: String = "1080p",
    val portalUrl: String? = null
) {
    companion object {
        fun all(): List<ProviderDescriptor> = listOf(
            ProviderDescriptor(
                id = ProviderId.GEFORCE_NOW,
                displayName = "PC Cloud Stream",
                shortTag = "GFN",
                subtitle = "GeForce NOW up to 5K 120Hz 10-bit HDR",
                accentHex = 0xFF76B900,
                supportsWebOAuth = true,
                supportsDeviceCodeAuth = true,
                supportsCatalog = true,
                supportsHdr10Bit = true,
                supports120Hz = true,
                maxResolutionLabel = "5K 120Hz HDR10",
                portalUrl = "https://play.geforcenow.com/mall/"
            ),
            ProviderDescriptor(
                id = ProviderId.XBOX_CLOUD,
                displayName = "Console Cloud Stream",
                shortTag = "xCloud",
                subtitle = "Xbox Cloud Gaming & Web Portal",
                accentHex = 0xFF107C10,
                supportsDeviceCodeAuth = true,
                supportsCatalog = true,
                maxResolutionLabel = "1080p 60Hz",
                portalUrl = "https://www.xbox.com/play"
            ),
            ProviderDescriptor(
                id = ProviderId.XBOX_REMOTE,
                displayName = "Console Remote (Xbox)",
                shortTag = "Xbox LAN",
                subtitle = "Direct home console streaming & Wake-on-LAN",
                accentHex = 0xFF107C10,
                supportsDeviceCodeAuth = true,
                supportsCatalog = true,
                supportsConsoleTargets = true,
                maxResolutionLabel = "1080p 60Hz"
            ),
            ProviderDescriptor(
                id = ProviderId.PLAYSTATION_REMOTE,
                displayName = "Remote Console (PS)",
                shortTag = "PS Remote",
                subtitle = "Direct PS5 / PS4 Remote Play over LAN or WAN",
                accentHex = 0xFF0070CC,
                supportsWebOAuth = true,
                supportsCatalog = true,
                supportsConsoleTargets = true,
                supportsHdr10Bit = true,
                maxResolutionLabel = "1080p 60Hz HDR"
            ),
            ProviderDescriptor(
                id = ProviderId.PLAYSTATION_CLOUD,
                displayName = "Console Cloud (PS+)",
                shortTag = "PS+ Cloud",
                subtitle = "PS Plus catalog browser (hardware-gated cloud)",
                accentHex = 0xFF00439C,
                maturity = ProviderMaturity.ROADMAP_STUB,
                supportsWebOAuth = true,
                supportsCatalog = true,
                maxResolutionLabel = "PS5 / Portal Only"
            ),
            ProviderDescriptor(
                id = ProviderId.BOOSTEROID,
                displayName = "Cloud PC (Boosteroid)",
                shortTag = "Boosteroid",
                subtitle = "Fullscreen Web Portal with persistent login",
                accentHex = 0xFF3A86FF,
                supportsCatalog = false,
                supports120Hz = true,
                maxResolutionLabel = "4K 120Hz",
                portalUrl = "https://cloud.boosteroid.com/application"
            ),
            ProviderDescriptor(
                id = ProviderId.AMAZON_LUNA,
                displayName = "Cloud Library (Luna)",
                shortTag = "Luna",
                subtitle = "Fullscreen Web Portal with controller navigation",
                accentHex = 0xFF9146FF,
                supportsCatalog = false,
                maxResolutionLabel = "1080p 60Hz",
                portalUrl = "https://luna.amazon.com/"
            ),
            ProviderDescriptor(
                id = ProviderId.MOONLIGHT,
                displayName = "Home PC (Moonlight)",
                shortTag = "Sunshine",
                subtitle = "Self-hosted Sunshine / Apollo up to 5K 120Hz HDR",
                accentHex = 0xFF6366F1,
                supportsCatalog = true,
                supportsConsoleTargets = true,
                supportsHdr10Bit = true,
                supports120Hz = true,
                maxResolutionLabel = "5K 120Hz HDR10"
            )
        )
    }
}

@Serializable
data class CatalogItem(
    val id: String,
    val providerId: ProviderId,
    val title: String,
    val subtitle: String = "",
    val artworkUrl: String? = null,
    val storefront: String? = null,
    val isConsoleTarget: Boolean = false,
    val supportsHdr: Boolean = false,
    val supports120Hz: Boolean = false,
    val metadata: Map<String, String> = emptyMap()
)

@Serializable
enum class StreamResolution(val label: String, val width: Int, val height: Int) {
    AUTO("Auto (Match Display)", 3840, 2160),
    P1080("1080p (1920×1080)", 1920, 1080),
    P1440("1440p (2560×1440)", 2560, 1440),
    UHD_4K("4K (3840×2160)", 3840, 2160),
    UHD_5K("5K (5120×2880)", 5120, 2880),
    UW_1080("Ultrawide 1080p", 2560, 1080),
    UW_1440("Ultrawide 1440p", 3440, 1440),
    WQXGA_1610("16:10 QHD+", 2560, 1600);

    companion object {
        fun recommendedAutoDimensions(displayWidth: Int, displayHeight: Int): Pair<Int, Int> {
            if (displayWidth <= 0 || displayHeight <= 0) return 1920 to 1080
            val longSide = maxOf(displayWidth, displayHeight)
            val shortSide = minOf(displayWidth, displayHeight)
            if (longSide >= 3200 && shortSide >= 1800) return 3840 to 2160
            if (longSide >= 2400 && shortSide >= 1350) return 2560 to 1440
            return 1920 to 1080
        }
    }
}

@Serializable
enum class StreamVideoCodec(val label: String) {
    AUTO("Auto (HEVC Main10 → AV1 → H.264)"),
    HEVC_MAIN10("HEVC Main10 (10-bit HDR)"),
    AV1("AV1 Hardware"),
    H264("H.264 Compatibility")
}

@Serializable
enum class StreamScalingMode(val label: String) {
    FIT("Fit"),
    FILL("Fill"),
    STRETCH("Stretch");

    fun next(): StreamScalingMode = when (this) {
        FIT -> FILL
        FILL -> STRETCH
        STRETCH -> FIT
    }
}

@Serializable
data class StreamQualityConfig(
    val resolution: StreamResolution = StreamResolution.AUTO,
    val targetFps: Int = 120,
    val videoCodec: StreamVideoCodec = StreamVideoCodec.AUTO,
    val preferHdr10: Boolean = true,
    val bitrateMbps: Int = 75,
    val scalingMode: StreamScalingMode = StreamScalingMode.FIT,
    val enableHaptics: Boolean = true,
    val showTouchOverlay: Boolean = false,
    val displayNativeWidth: Int = 0,
    val displayNativeHeight: Int = 0
) {
    fun clampedBitrateMbps(): Int = bitrateMbps.coerceIn(5, 150)

    fun effectiveDimensions(): Pair<Int, Int> =
        if (resolution == StreamResolution.AUTO) {
            StreamResolution.recommendedAutoDimensions(displayNativeWidth, displayNativeHeight)
        } else {
            resolution.width to resolution.height
        }

    fun applying(profile: GameProfileOverride?): StreamQualityConfig {
        if (profile == null) return this
        return copy(
            resolution = profile.resolution ?: resolution,
            targetFps = profile.targetFps ?: targetFps,
            bitrateMbps = (profile.bitrateMbps ?: bitrateMbps).coerceIn(5, 150),
            preferHdr10 = profile.preferHdr10 ?: preferHdr10
        )
    }
}

@Serializable
data class GameProfileOverride(
    val resolution: StreamResolution? = null,
    val targetFps: Int? = null,
    val bitrateMbps: Int? = null,
    val preferHdr10: Boolean? = null,
    val deadzone: Float? = null,
    val gyroToMouse: Boolean? = null
)

@Serializable
data class PrismSyncBundle(
    val version: Int = 1,
    val exportedAt: String = "",
    val quality: StreamQualityConfig = StreamQualityConfig(),
    val favorites: List<CatalogItem> = emptyList(),
    val hosts: List<ManualHostEntry> = emptyList(),
    val gameProfiles: Map<String, GameProfileOverride> = emptyMap()
)

@Serializable
data class ManualHostEntry(
    val id: String,
    val providerId: ProviderId,
    val displayName: String,
    val address: String,
    val port: Int,
    val macAddress: String? = null,
    val isPaired: Boolean = false
)

data class GamepadInputState(
    val controllerIndex: Int = 0,
    val buttons: Int = 0,
    val leftTrigger: Float = 0f,
    val rightTrigger: Float = 0f,
    val leftStickX: Float = 0f,
    val leftStickY: Float = 0f,
    val rightStickX: Float = 0f,
    val rightStickY: Float = 0f
)

enum class FeedbackCategory(val wireValue: String, val title: String) {
    GENERAL("general", "General Feedback"),
    BUG_REPORT("bug_report", "Bug Report"),
    STREAMING_ISSUE("streaming_issue", "Streaming Quality"),
    CONTROLLER_INPUT("controller_input", "Controller & Input"),
    FEATURE_REQUEST("feature_request", "Feature Idea")
}

data class FeedbackSubmission(
    val category: FeedbackCategory,
    val message: String,
    val reporterName: String? = null,
    val contactEmail: String? = null,
    val relatedService: String? = null,
    val appVersion: String = "1.0.0",
    val platform: String = "Android",
    val osVersion: String = "",
    val qualitySummary: String = ""
)
