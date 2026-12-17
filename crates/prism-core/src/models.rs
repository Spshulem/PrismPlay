use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum ProviderId {
    GeforceNow,
    XboxCloud,
    XboxRemote,
    PlayStationRemote,
    PlayStationCloud,
    Boosteroid,
    AmazonLuna,
    Moonlight,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum ProviderMaturity {
    Ready,
    RoadmapStub,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ProviderDescriptor {
    pub id: ProviderId,
    pub display_name: String,
    pub short_tag: String,
    pub subtitle: String,
    pub icon_name: String,
    pub accent_hex: String,
    pub maturity: ProviderMaturity,
    pub supports_web_oauth: bool,
    pub supports_device_code_auth: bool,
    pub supports_catalog: bool,
    pub supports_console_targets: bool,
    pub supports_hdr_10bit: bool,
    pub supports_120hz: bool,
    pub max_resolution_label: String,
    pub portal_url: Option<String>,
    pub disclaimer: String,
}

impl ProviderDescriptor {
    pub fn all_descriptors() -> Vec<Self> {
        let base_disclaimer = "Independent, unofficial open-source client. Sign in with your own provider account.".to_string();
        vec![
            Self {
                id: ProviderId::GeforceNow,
                display_name: "PC Cloud Stream".into(),
                short_tag: "GFN".into(),
                subtitle: "GeForce NOW up to 5K 120Hz 10-bit HDR".into(),
                icon_name: "cloud".into(),
                accent_hex: "#76B900".into(),
                maturity: ProviderMaturity::Ready,
                supports_web_oauth: true,
                supports_device_code_auth: true,
                supports_catalog: true,
                supports_console_targets: false,
                supports_hdr_10bit: true,
                supports_120hz: true,
                max_resolution_label: "5K 120Hz HDR10".into(),
                portal_url: Some("https://play.geforcenow.com/mall/".into()),
                disclaimer: base_disclaimer.clone(),
            },
            Self {
                id: ProviderId::XboxCloud,
                display_name: "Console Cloud Stream".into(),
                short_tag: "xCloud".into(),
                subtitle: "Xbox Cloud Gaming WebRTC & Web Portal".into(),
                icon_name: "gamepad-2".into(),
                accent_hex: "#107C10".into(),
                maturity: ProviderMaturity::Ready,
                supports_web_oauth: false,
                supports_device_code_auth: true,
                supports_catalog: true,
                supports_console_targets: false,
                supports_hdr_10bit: false,
                supports_120hz: false,
                max_resolution_label: "1080p 60Hz".into(),
                portal_url: Some("https://www.xbox.com/play".into()),
                disclaimer: base_disclaimer.clone(),
            },
            Self {
                id: ProviderId::XboxRemote,
                display_name: "Console Remote (Xbox)".into(),
                short_tag: "Xbox LAN".into(),
                subtitle: "Direct home console streaming & Wake-on-LAN".into(),
                icon_name: "tv".into(),
                accent_hex: "#107C10".into(),
                maturity: ProviderMaturity::Ready,
                supports_web_oauth: false,
                supports_device_code_auth: true,
                supports_catalog: true,
                supports_console_targets: true,
                supports_hdr_10bit: false,
                supports_120hz: false,
                max_resolution_label: "1080p 60Hz".into(),
                portal_url: None,
                disclaimer: base_disclaimer.clone(),
            },
            Self {
                id: ProviderId::PlayStationRemote,
                display_name: "Remote Console (PS)".into(),
                short_tag: "PS Remote".into(),
                subtitle: "Direct PS5 / PS4 Remote Play over LAN or WAN".into(),
                icon_name: "joystick".into(),
                accent_hex: "#0070CC".into(),
                maturity: ProviderMaturity::Ready,
                supports_web_oauth: true,
                supports_device_code_auth: false,
                supports_catalog: true,
                supports_console_targets: true,
                supports_hdr_10bit: true,
                supports_120hz: false,
                max_resolution_label: "1080p 60Hz HDR".into(),
                portal_url: None,
                disclaimer: base_disclaimer.clone(),
            },
            Self {
                id: ProviderId::PlayStationCloud,
                display_name: "Console Cloud (PS+)".into(),
                short_tag: "PS+ Cloud".into(),
                subtitle: "PS Plus catalog browser (hardware-gated cloud)".into(),
                icon_name: "sparkles".into(),
                accent_hex: "#00439C".into(),
                maturity: ProviderMaturity::RoadmapStub,
                supports_web_oauth: true,
                supports_device_code_auth: false,
                supports_catalog: true,
                supports_console_targets: false,
                supports_hdr_10bit: false,
                supports_120hz: false,
                max_resolution_label: "PS5 / Portal Only".into(),
                portal_url: None,
                disclaimer: "Sony locks serverless PS Plus cloud streaming to PS5 and PlayStation Portal hardware.".into(),
            },
            Self {
                id: ProviderId::Boosteroid,
                display_name: "Cloud PC (Boosteroid)".into(),
                short_tag: "Boosteroid".into(),
                subtitle: "Full Web Portal with persistent login & controller".into(),
                icon_name: "cloud-lightning".into(),
                accent_hex: "#3A86FF".into(),
                maturity: ProviderMaturity::Ready,
                supports_web_oauth: false,
                supports_device_code_auth: false,
                supports_catalog: false,
                supports_console_targets: false,
                supports_hdr_10bit: false,
                supports_120hz: true,
                max_resolution_label: "4K 120Hz".into(),
                portal_url: Some("https://cloud.boosteroid.com/application".into()),
                disclaimer: base_disclaimer.clone(),
            },
            Self {
                id: ProviderId::AmazonLuna,
                display_name: "Cloud Library (Luna)".into(),
                short_tag: "Luna".into(),
                subtitle: "Fullscreen Web Portal with persistent cookies".into(),
                icon_name: "moon".into(),
                accent_hex: "#9146FF".into(),
                maturity: ProviderMaturity::Ready,
                supports_web_oauth: false,
                supports_device_code_auth: false,
                supports_catalog: false,
                supports_console_targets: false,
                supports_hdr_10bit: false,
                supports_120hz: false,
                max_resolution_label: "1080p 60Hz".into(),
                portal_url: Some("https://luna.amazon.com/".into()),
                disclaimer: base_disclaimer.clone(),
            },
            Self {
                id: ProviderId::Moonlight,
                display_name: "Home PC (Moonlight)".into(),
                short_tag: "Sunshine".into(),
                subtitle: "Self-hosted Sunshine / Apollo PC up to 5K 120Hz HDR".into(),
                icon_name: "monitor".into(),
                accent_hex: "#6366F1".into(),
                maturity: ProviderMaturity::Ready,
                supports_web_oauth: false,
                supports_device_code_auth: false,
                supports_catalog: true,
                supports_console_targets: true,
                supports_hdr_10bit: true,
                supports_120hz: true,
                max_resolution_label: "5K 120Hz HDR10".into(),
                portal_url: None,
                disclaimer: base_disclaimer,
            },
        ]
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct CatalogItem {
    pub id: String,
    pub provider_id: ProviderId,
    pub title: String,
    pub subtitle: String,
    pub artwork_url: Option<String>,
    pub storefront: Option<String>,
    pub is_console_target: bool,
    pub supports_hdr: bool,
    pub supports_120hz: bool,
    pub metadata: BTreeMap<String, String>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum StreamResolution {
    Auto,
    SteamDeck800p,
    P1080,
    P1440,
    Uhd4K,
    Uhd5K,
    Uw1080,
    Uw1440,
    Wqxga1610,
}

impl StreamResolution {
    pub fn recommended_auto_dimensions(display_width: u32, display_height: u32) -> (u32, u32) {
        if display_width == 0 || display_height == 0 {
            return (1920, 1080);
        }
        let long_side = display_width.max(display_height);
        let short_side = display_width.min(display_height);
        if long_side >= 3200 && short_side >= 1800 {
            return (3840, 2160);
        }
        if long_side >= 2400 && short_side >= 1350 {
            return (2560, 1440);
        }
        if long_side == 1280 && short_side == 800 {
            return (1280, 800);
        }
        (1920, 1080)
    }

    pub fn dimensions(self) -> (u32, u32) {
        match self {
            Self::Auto => (3840, 2160),
            Self::SteamDeck800p => (1280, 800),
            Self::P1080 => (1920, 1080),
            Self::P1440 => (2560, 1440),
            Self::Uhd4K => (3840, 2160),
            Self::Uhd5K => (5120, 2880),
            Self::Uw1080 => (2560, 1080),
            Self::Uw1440 => (3440, 1440),
            Self::Wqxga1610 => (2560, 1600),
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum StreamVideoCodec {
    Auto,
    HevcMain10,
    Av1,
    H264,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum StreamScalingMode {
    Fit,
    Fill,
    Stretch,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct StreamQualityConfig {
    pub resolution: StreamResolution,
    pub target_fps: u32,
    pub video_codec: StreamVideoCodec,
    pub prefer_hdr10: bool,
    pub bitrate_mbps: u32,
    pub scaling_mode: StreamScalingMode,
    pub enable_haptics: bool,
    pub steam_deck_mode: bool,
    pub display_native_width: u32,
    pub display_native_height: u32,
}

impl Default for StreamQualityConfig {
    fn default() -> Self {
        Self {
            resolution: StreamResolution::Auto,
            target_fps: 120,
            video_codec: StreamVideoCodec::Auto,
            prefer_hdr10: true,
            bitrate_mbps: 75,
            scaling_mode: StreamScalingMode::Fit,
            enable_haptics: true,
            steam_deck_mode: false,
            display_native_width: 0,
            display_native_height: 0,
        }
    }
}

impl StreamQualityConfig {
    pub fn clamped_bitrate_mbps(&self) -> u32 {
        self.bitrate_mbps.clamp(5, 150)
    }

    pub fn bitrate_kbps(&self) -> u32 {
        self.clamped_bitrate_mbps() * 1000
    }

    pub fn effective_dimensions(&self) -> (u32, u32) {
        if self.resolution == StreamResolution::Auto {
            StreamResolution::recommended_auto_dimensions(
                self.display_native_width,
                self.display_native_height,
            )
        } else {
            self.resolution.dimensions()
        }
    }

    pub fn steam_deck_preset() -> Self {
        Self {
            resolution: StreamResolution::SteamDeck800p,
            target_fps: 90,
            video_codec: StreamVideoCodec::HevcMain10,
            prefer_hdr10: true,
            bitrate_mbps: 45,
            scaling_mode: StreamScalingMode::Fit,
            enable_haptics: true,
            steam_deck_mode: true,
            display_native_width: 1280,
            display_native_height: 800,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct GamepadInputState {
    pub controller_index: u8,
    pub buttons: u16,
    pub left_trigger: f32,
    pub right_trigger: f32,
    pub left_stick_x: f32,
    pub left_stick_y: f32,
    pub right_stick_x: f32,
    pub right_stick_y: f32,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "type", rename_all = "camelCase")]
pub enum MouseInputEvent {
    RelativeMove { dx: i16, dy: i16 },
    Button { index: u8, is_down: bool },
    Wheel { delta_y: i16 },
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct KeyboardInputEvent {
    pub key_code: u16,
    pub is_down: bool,
    pub modifiers: u16,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ManualHostEntry {
    pub id: String,
    pub provider_id: ProviderId,
    pub display_name: String,
    pub address: String,
    pub port: u16,
    pub mac_address: Option<String>,
    pub is_paired: bool,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize, Default)]
#[serde(rename_all = "camelCase")]
pub struct GameProfileOverride {
    pub resolution: Option<StreamResolution>,
    pub target_fps: Option<u32>,
    pub bitrate_mbps: Option<u32>,
    pub prefer_hdr10: Option<bool>,
    pub deadzone: Option<f32>,
    pub gyro_to_mouse: Option<bool>,
}

impl StreamQualityConfig {
    pub fn applying(&self, profile: &GameProfileOverride) -> Self {
        let mut next = self.clone();
        if let Some(res) = profile.resolution {
            next.resolution = res;
        }
        if let Some(fps) = profile.target_fps {
            next.target_fps = fps;
        }
        if let Some(bitrate) = profile.bitrate_mbps {
            next.bitrate_mbps = bitrate.clamp(5, 150);
        }
        if let Some(hdr) = profile.prefer_hdr10 {
            next.prefer_hdr10 = hdr;
        }
        next
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PrismSyncBundle {
    pub version: u32,
    pub exported_at: String,
    pub quality: StreamQualityConfig,
    pub favorites: Vec<CatalogItem>,
    pub hosts: Vec<ManualHostEntry>,
    #[serde(default)]
    pub game_profiles: BTreeMap<String, GameProfileOverride>,
}

impl PrismSyncBundle {
    pub fn from_state(state: &PersistedAppState) -> Self {
        Self {
            version: 1,
            exported_at: chrono::Utc::now().to_rfc3339(),
            quality: state.quality.clone(),
            favorites: state.favorites.clone(),
            hosts: state.hosts.clone(),
            game_profiles: state.game_profiles.clone(),
        }
    }

    pub fn merge_into(&self, state: &mut PersistedAppState) -> usize {
        state.quality = self.quality.clone();
        let mut added = 0usize;
        for fav in &self.favorites {
            if !state
                .favorites
                .iter()
                .any(|f| f.provider_id == fav.provider_id && f.id == fav.id)
            {
                state.favorites.push(fav.clone());
                added += 1;
            }
        }
        for host in &self.hosts {
            if !state
                .hosts
                .iter()
                .any(|h| h.provider_id == host.provider_id && h.address == host.address && h.port == host.port)
            {
                state.hosts.push(host.clone());
                added += 1;
            }
        }
        for (k, v) in &self.game_profiles {
            state.game_profiles.insert(k.clone(), v.clone());
        }
        added
    }
}

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PersistedAppState {
    pub quality: StreamQualityConfig,
    pub favorites: Vec<CatalogItem>,
    pub recents: Vec<CatalogItem>,
    pub hosts: Vec<ManualHostEntry>,
    #[serde(default)]
    pub game_profiles: BTreeMap<String, GameProfileOverride>,
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn quality_auto_dimensions_and_bitrate_clamp() {
        assert_eq!(
            StreamResolution::recommended_auto_dimensions(1280, 800),
            (1280, 800)
        );
        assert_eq!(
            StreamResolution::recommended_auto_dimensions(2560, 1440),
            (2560, 1440)
        );
        assert_eq!(
            StreamResolution::recommended_auto_dimensions(3840, 2160),
            (3840, 2160)
        );
        let cfg = StreamQualityConfig {
            bitrate_mbps: 999,
            ..StreamQualityConfig::steam_deck_preset()
        };
        assert_eq!(cfg.clamped_bitrate_mbps(), 150);
        assert_eq!(cfg.effective_dimensions(), (1280, 800));

        let ov = GameProfileOverride {
            target_fps: Some(60),
            bitrate_mbps: Some(50),
            prefer_hdr10: Some(false),
            ..Default::default()
        };
        let applied = cfg.applying(&ov);
        assert_eq!(applied.target_fps, 60);
        assert_eq!(applied.bitrate_mbps, 50);
        assert!(!applied.prefer_hdr10);
    }

    #[test]
    fn sync_bundle_merges_favorites_hosts_and_profiles() {
        let mut target = PersistedAppState::default();
        let mut profiles = BTreeMap::new();
        profiles.insert(
            "geforceNow:cyberpunk".into(),
            GameProfileOverride {
                target_fps: Some(90),
                ..Default::default()
            },
        );
        let bundle = PrismSyncBundle {
            version: 1,
            exported_at: "2026-12-16T20:00:00Z".into(),
            quality: StreamQualityConfig::steam_deck_preset(),
            favorites: vec![CatalogItem {
                id: "cyberpunk".into(),
                provider_id: ProviderId::GeforceNow,
                title: "Cyberpunk 2077".into(),
                subtitle: "Steam".into(),
                artwork_url: None,
                storefront: Some("STEAM".into()),
                is_console_target: false,
                supports_hdr: true,
                supports_120hz: true,
                metadata: BTreeMap::new(),
            }],
            hosts: vec![],
            game_profiles: profiles,
        };
        let merged = bundle.merge_into(&mut target);
        assert_eq!(merged, 1);
        assert_eq!(target.quality.target_fps, 90);
        assert!(target.game_profiles.contains_key("geforceNow:cyberpunk"));
    }
}
