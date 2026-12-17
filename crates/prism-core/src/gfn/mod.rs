pub mod auth;
pub mod catalog;
pub mod cloudmatch;
pub mod input;
pub mod sdp;

use std::collections::BTreeMap;

pub struct GFNEndpoints;

impl GFNEndpoints {
    pub const AUTH_ENDPOINT: &'static str = "https://login.nvidia.com/authorize";
    pub const TOKEN_ENDPOINT: &'static str = "https://login.nvidia.com/token";
    pub const DEVICE_AUTHORIZE_ENDPOINT: &'static str = "https://login.nvidia.com/device/authorize";
    pub const CLIENT_TOKEN_ENDPOINT: &'static str = "https://login.nvidia.com/client_token";
    pub const USERINFO_ENDPOINT: &'static str = "https://login.nvidia.com/userinfo";
    pub const SERVICE_URLS_ENDPOINT: &'static str = "https://pcs.geforcenow.com/v1/serviceUrls";
    pub const GRAPHQL_ENDPOINT: &'static str = "https://games.geforce.com/graphql";
    pub const PUBLIC_CATALOG_ENDPOINT: &'static str =
        "https://static.nvidiagrid.net/supported-public-game-list/locales/gfnpc-en-US.json";
    pub const DEFAULT_STREAMING_URL: &'static str = "https://prod.cloudmatchbeta.nvidiagrid.net/";

    pub const CLIENT_ID: &'static str = "ZU7sPN-miLujMD95LfOQ453IB0AtjM8sMyvgJ9wCXEQ";
    pub const DEVICE_FLOW_CLIENT_ID: &'static str = "zp4TWyCwtbLiUfcG0_ecveyZEK1OlNiee-8qthakGn8";
    pub const STEAM_DECK_CLIENT_ID: &'static str = "q61ddeJrVt7O90Nl-P-N7I36yctih4Ml6FyXLrb6j-U";
    pub const SCOPES: &'static str = "openid consent email tk_client age";
    pub const DEFAULT_IDP_ID: &'static str = "PDiAhv2kJTFeQ7WOPqiQ2tRZ7lGhR2X11dXvM4TZSxg";
    pub const GFN_CLIENT_ID: &'static str = "ec7e38d4-03af-4b58-b131-cfb0495903ab";
    pub const GFN_CLIENT_VERSION: &'static str = "2.0.87.131";
    pub const WEB_ORIGIN: &'static str = "https://play.geforcenow.com";
    pub const WEB_REFERER: &'static str = "https://play.geforcenow.com/";
    pub const LOOPBACK_PORTS: [u16; 5] = [2259, 6460, 7119, 8870, 9096];
    pub const USER_AGENT: &'static str = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/128.0.0.0 Safari/537.36 NVIDIACEFClient/HEAD/debb5919f6 GFN-PC/2.0.87.131";
    pub const STEAM_DECK_USER_AGENT: &'static str = "Mozilla/5.0 (X11; Linux x86_64; Steam Deck) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/128.0.0.0 Safari/537.36";
}

pub fn gfn_standard_headers(
    token: &str,
    client_id: &str,
    device_id: &str,
    include_origin: bool,
    streamer: &str,
) -> BTreeMap<String, String> {
    let mut headers = BTreeMap::new();
    headers.insert("User-Agent".into(), GFNEndpoints::USER_AGENT.into());
    headers.insert("Authorization".into(), format!("GFNJWT {token}"));
    headers.insert("Accept".into(), "application/json".into());
    headers.insert("Content-Type".into(), "application/json".into());
    headers.insert("nv-browser-type".into(), "CHROME".into());
    headers.insert("nv-client-id".into(), client_id.into());
    headers.insert("nv-client-streamer".into(), streamer.into());
    headers.insert("nv-client-type".into(), "NATIVE".into());
    headers.insert("nv-client-version".into(), GFNEndpoints::GFN_CLIENT_VERSION.into());
    headers.insert("nv-device-make".into(), "UNKNOWN".into());
    headers.insert("nv-device-model".into(), "UNKNOWN".into());
    headers.insert("nv-device-os".into(), "WINDOWS".into());
    headers.insert("nv-device-type".into(), "DESKTOP".into());
    headers.insert("x-device-id".into(), device_id.into());
    if include_origin {
        headers.insert("Origin".into(), GFNEndpoints::WEB_ORIGIN.into());
        headers.insert("Referer".into(), GFNEndpoints::WEB_REFERER.into());
    }
    headers
}
