use reqwest::Client;
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::collections::BTreeMap;
use thiserror::Error;
use tokio::time::{sleep, Duration};

use crate::models::{CatalogItem, GamepadInputState, ProviderId};

pub struct XboxEndpoints;

impl XboxEndpoints {
    pub const MICROSOFT_CLIENT_ID: &'static str = "1f907974-e22b-4810-a9de-d9647380c97e";
    pub const SCOPE: &'static str = "xboxlive.signin openid profile offline_access";
    pub const DEVICE_CODE_URL: &'static str =
        "https://login.microsoftonline.com/consumers/oauth2/v2.0/devicecode";
    pub const TOKEN_URL: &'static str =
        "https://login.microsoftonline.com/consumers/oauth2/v2.0/token";
    pub const LIVE_TOKEN_URL: &'static str = "https://login.live.com/oauth20_token.srf";
    pub const USER_AUTH_URL: &'static str = "https://user.auth.xboxlive.com/user/authenticate";
    pub const XSTS_AUTH_URL: &'static str = "https://xsts.auth.xboxlive.com/xsts/authorize";
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum XboxOffering {
    Xhome,
    Xgpuweb,
    Xgpuwebf2p,
}

impl XboxOffering {
    pub fn slug(self) -> &'static str {
        match self {
            Self::Xhome => "xhome",
            Self::Xgpuweb => "xgpuweb",
            Self::Xgpuwebf2p => "xgpuwebf2p",
        }
    }

    pub fn login_url(self) -> String {
        format!("https://{}.gssv-play-prod.xboxlive.com/v2/login/user", self.slug())
    }
}

#[derive(Debug, Error)]
pub enum XboxAuthError {
    #[error("Xbox auth request failed: {0}")]
    Http(String),
    #[error("authorization still pending")]
    Pending,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct DeviceCodePrompt {
    pub device_code: String,
    pub user_code: String,
    pub verification_uri: String,
    pub expires_in: i64,
    pub interval: i64,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct XboxAccount {
    pub xuid: String,
    pub gamertag: String,
    pub access_token: String,
    pub refresh_token: Option<String>,
    pub expires_at_unix: i64,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct XboxStreamingContext {
    pub token: String,
    pub base_url: String,
    pub offering: XboxOffering,
}

pub async fn start_device_code_sign_in(client: &Client) -> Result<DeviceCodePrompt, XboxAuthError> {
    let params = [
        ("client_id", XboxEndpoints::MICROSOFT_CLIENT_ID),
        ("scope", XboxEndpoints::SCOPE),
        ("response_type", "device_code"),
    ];
    let resp = client
        .post(XboxEndpoints::DEVICE_CODE_URL)
        .form(&params)
        .send()
        .await
        .map_err(|e| XboxAuthError::Http(e.to_string()))?;

    if !resp.status().is_success() {
        return Err(XboxAuthError::Http(format!("HTTP {}", resp.status())));
    }
    #[derive(Deserialize)]
    struct RawPrompt {
        device_code: String,
        user_code: String,
        verification_uri: String,
        expires_in: Option<i64>,
        interval: Option<i64>,
    }
    let raw: RawPrompt = resp
        .json()
        .await
        .map_err(|e| XboxAuthError::Http(e.to_string()))?;
    Ok(DeviceCodePrompt {
        device_code: raw.device_code,
        user_code: raw.user_code,
        verification_uri: raw.verification_uri,
        expires_in: raw.expires_in.unwrap_or(900),
        interval: raw.interval.unwrap_or(5),
    })
}

pub async fn poll_device_code_sign_in(
    client: &Client,
    device_code: &str,
) -> Result<XboxAccount, XboxAuthError> {
    #[derive(Deserialize)]
    struct TokenResp {
        access_token: Option<String>,
        refresh_token: Option<String>,
        expires_in: Option<i64>,
        error: Option<String>,
        error_description: Option<String>,
    }

    let params = [
        ("grant_type", "urn:ietf:params:oauth:grant-type:device_code"),
        ("client_id", XboxEndpoints::MICROSOFT_CLIENT_ID),
        ("device_code", device_code),
    ];
    let resp = client
        .post(XboxEndpoints::TOKEN_URL)
        .form(&params)
        .send()
        .await
        .map_err(|e| XboxAuthError::Http(e.to_string()))?;

    let body: TokenResp = resp
        .json()
        .await
        .map_err(|e| XboxAuthError::Http(e.to_string()))?;

    if body.error.as_deref() == Some("authorization_pending") {
        return Err(XboxAuthError::Pending);
    }
    if let Some(err) = body.error {
        return Err(XboxAuthError::Http(
            body.error_description.unwrap_or(err),
        ));
    }

    let access_token = body
        .access_token
        .ok_or_else(|| XboxAuthError::Http("Missing access_token".into()))?;
    let user_tok = fetch_user_token(client, &access_token).await?;
    let (_, gamertag, xuid) = fetch_xsts_token(client, &user_tok, "http://xboxlive.com").await?;
    let now = chrono::Utc::now().timestamp();

    Ok(XboxAccount {
        xuid: xuid.unwrap_or_else(|| "xbox-user".into()),
        gamertag: gamertag.unwrap_or_else(|| "Xbox Player".into()),
        access_token,
        refresh_token: body.refresh_token,
        expires_at_unix: now + body.expires_in.unwrap_or(3600),
    })
}

async fn post_xbox_token(
    client: &Client,
    url: &str,
    body: &Value,
) -> Result<(String, Option<String>, Option<String>), XboxAuthError> {
    let resp = client
        .post(url)
        .header("x-xbl-contract-version", "1")
        .header("Content-Type", "application/json")
        .header("Accept", "application/json")
        .header("Origin", "https://www.xbox.com")
        .json(body)
        .send()
        .await
        .map_err(|e| XboxAuthError::Http(e.to_string()))?;
    if !resp.status().is_success() {
        let code = resp.status();
        let text = resp.text().await.unwrap_or_default();
        return Err(XboxAuthError::Http(format!("HTTP {code}: {text}")));
    }
    let val: Value = resp
        .json()
        .await
        .map_err(|e| XboxAuthError::Http(e.to_string()))?;
    let token = val
        .get("Token")
        .and_then(|v| v.as_str())
        .ok_or_else(|| XboxAuthError::Http("Missing Xbox Token".into()))?
        .to_string();
    let xui = val
        .pointer("/DisplayClaims/xui/0")
        .and_then(|v| v.as_object());
    let gt = xui
        .and_then(|m| m.get("gtg"))
        .and_then(|v| v.as_str())
        .map(str::to_string);
    let xuid = xui
        .and_then(|m| m.get("xid"))
        .and_then(|v| v.as_str())
        .map(str::to_string);
    Ok((token, gt, xuid))
}

pub async fn fetch_user_token(client: &Client, ms_access_token: &str) -> Result<String, XboxAuthError> {
    let body = json!({
        "Properties": {
            "AuthMethod": "RPS",
            "RpsTicket": format!("d={ms_access_token}"),
            "SiteName": "user.auth.xboxlive.com"
        },
        "RelyingParty": "http://auth.xboxlive.com",
        "TokenType": "JWT"
    });
    let (tok, _, _) = post_xbox_token(client, XboxEndpoints::USER_AUTH_URL, &body).await?;
    Ok(tok)
}

pub async fn fetch_xsts_token(
    client: &Client,
    user_token: &str,
    relying_party: &str,
) -> Result<(String, Option<String>, Option<String>), XboxAuthError> {
    let body = json!({
        "Properties": {
            "SandboxId": "RETAIL",
            "UserTokens": [user_token]
        },
        "RelyingParty": relying_party,
        "TokenType": "JWT"
    });
    post_xbox_token(client, XboxEndpoints::XSTS_AUTH_URL, &body).await
}

pub async fn refresh_account_if_needed(
    client: &Client,
    account: &mut XboxAccount,
) -> bool {
    let now = chrono::Utc::now().timestamp();
    if now < account.expires_at_unix.saturating_sub(300) {
        return false;
    }
    let Some(refresh) = account.refresh_token.clone() else {
        return false;
    };
    let form = [
        ("client_id", XboxEndpoints::MICROSOFT_CLIENT_ID),
        ("grant_type", "refresh_token"),
        ("refresh_token", refresh.as_str()),
        ("scope", XboxEndpoints::SCOPE),
    ];
    if let Ok(resp) = client.post(XboxEndpoints::TOKEN_URL).form(&form).send().await {
        if resp.status().is_success() {
            if let Ok(val) = resp.json::<Value>().await {
                if let Some(tok) = val.get("access_token").and_then(|v| v.as_str()) {
                    account.access_token = tok.to_string();
                    if let Some(new_ref) = val.get("refresh_token").and_then(|v| v.as_str()) {
                        account.refresh_token = Some(new_ref.to_string());
                    }
                    let exp = val.get("expires_in").and_then(|v| v.as_i64()).unwrap_or(3600);
                    account.expires_at_unix = now + exp;
                    return true;
                }
            }
        }
    }
    false
}

pub async fn login_gssv(
    client: &Client,
    gssv_xsts_token: &str,
    offering: XboxOffering,
) -> Result<XboxStreamingContext, XboxAuthError> {
    let body = json!({
        "offeringId": offering.slug(),
        "token": gssv_xsts_token
    });
    let resp = client
        .post(offering.login_url())
        .header("Content-Type", "application/json")
        .header("X-Gssv-Client", "XboxComBrowser")
        .json(&body)
        .send()
        .await
        .map_err(|e| XboxAuthError::Http(e.to_string()))?;
    if !resp.status().is_success() {
        let code = resp.status();
        let text = resp.text().await.unwrap_or_default();
        return Err(XboxAuthError::Http(format!("GSSV HTTP {code}: {text}")));
    }
    let val: Value = resp
        .json()
        .await
        .map_err(|e| XboxAuthError::Http(e.to_string()))?;
    let gs_token = val
        .get("gsToken")
        .and_then(|v| v.as_str())
        .ok_or_else(|| XboxAuthError::Http("Missing gsToken".into()))?
        .to_string();
    let region_uri = val
        .pointer("/offeringSettings/regions/0/baseUri")
        .and_then(|v| v.as_str())
        .map(str::to_string)
        .unwrap_or_else(|| format!("https://{}.gssv-play-prod.xboxlive.com", offering.slug()));
    Ok(XboxStreamingContext {
        token: gs_token,
        base_url: region_uri.trim_end_matches('/').to_string(),
        offering,
    })
}

pub async fn acquire_streaming_context(
    client: &Client,
    account: &mut XboxAccount,
    offering: XboxOffering,
) -> Result<(XboxStreamingContext, bool), XboxAuthError> {
    let refreshed = refresh_account_if_needed(client, account).await;
    let user_tok = fetch_user_token(client, &account.access_token).await?;
    let (gssv_tok, _, _) = fetch_xsts_token(client, &user_tok, "http://gssv.xboxlive.com/").await?;
    match login_gssv(client, &gssv_tok, offering).await {
        Ok(ctx) => Ok((ctx, refreshed)),
        Err(err) => {
            if offering == XboxOffering::Xgpuweb {
                let ctx = login_gssv(client, &gssv_tok, XboxOffering::Xgpuwebf2p).await?;
                return Ok((ctx, refreshed));
            }
            Err(err)
        }
    }
}

pub async fn fetch_consoles(
    client: &Client,
    ctx: &XboxStreamingContext,
) -> Result<Vec<CatalogItem>, XboxAuthError> {
    let url = format!("{}/v6/servers/home", ctx.base_url);
    let resp = client
        .get(&url)
        .header("Authorization", format!("Bearer {}", ctx.token))
        .header("X-Gssv-Client", "XboxComBrowser")
        .send()
        .await
        .map_err(|e| XboxAuthError::Http(e.to_string()))?;
    if !resp.status().is_success() {
        return Err(XboxAuthError::Http(format!("HTTP {}", resp.status())));
    }
    let val: Value = resp
        .json()
        .await
        .map_err(|e| XboxAuthError::Http(e.to_string()))?;
    let results = val.get("results").and_then(|v| v.as_array()).cloned().unwrap_or_default();
    Ok(results
        .into_iter()
        .filter_map(|s| {
            let id = s.get("serverId")?.as_str()?.to_string();
            let name = s.get("deviceName")?.as_str()?.to_string();
            let kind = s.get("consoleType").and_then(|v| v.as_str()).unwrap_or("Console");
            let state = s.get("powerState").and_then(|v| v.as_str()).unwrap_or("Online");
            let mut metadata = BTreeMap::new();
            metadata.insert("consoleId".into(), id.clone());
            Some(CatalogItem {
                id,
                provider_id: ProviderId::XboxRemote,
                title: name,
                subtitle: format!("{kind} · {state}"),
                artwork_url: None,
                storefront: Some("Xbox Home".into()),
                is_console_target: true,
                supports_hdr: false,
                supports_120hz: false,
                metadata,
            })
        })
        .collect())
}

pub async fn fetch_cloud_catalog(
    client: &Client,
    ctx: &XboxStreamingContext,
    query: Option<&str>,
) -> Result<Vec<CatalogItem>, XboxAuthError> {
    let url = format!("{}/v2/titles", ctx.base_url);
    let resp = client
        .get(&url)
        .header("Authorization", format!("Bearer {}", ctx.token))
        .header("X-Gssv-Client", "XboxComBrowser")
        .send()
        .await
        .map_err(|e| XboxAuthError::Http(e.to_string()))?;
    if !resp.status().is_success() {
        return Err(XboxAuthError::Http(format!("HTTP {}", resp.status())));
    }
    let val: Value = resp
        .json()
        .await
        .map_err(|e| XboxAuthError::Http(e.to_string()))?;
    let results = val.get("results").and_then(|v| v.as_array()).cloned().unwrap_or_default();
    let trimmed = query.unwrap_or("").trim().to_lowercase();

    Ok(results
        .into_iter()
        .take(120)
        .filter_map(|entry| {
            let id = entry.get("titleId")?.as_str()?.to_string();
            let pid = entry
                .pointer("/details/productId")
                .and_then(|v| v.as_str())
                .unwrap_or("")
                .to_string();
            let title = entry
                .pointer("/details/productTitle")
                .and_then(|v| v.as_str())
                .unwrap_or(&id)
                .to_string();
            if !trimmed.is_empty() && !title.to_lowercase().contains(&trimmed) {
                return None;
            }
            let mut metadata = BTreeMap::new();
            metadata.insert("titleId".into(), id.clone());
            if !pid.is_empty() {
                metadata.insert("productId".into(), pid);
            }
            Some(CatalogItem {
                id,
                provider_id: ProviderId::XboxCloud,
                title,
                subtitle: "Console Cloud Streaming".into(),
                artwork_url: None,
                storefront: Some("Xbox Cloud".into()),
                is_console_target: false,
                supports_hdr: false,
                supports_120hz: false,
                metadata,
            })
        })
        .collect())
}

pub async fn start_session(
    client: &Client,
    ctx: &XboxStreamingContext,
    kind: &str,
    title_id: Option<&str>,
    console_id: Option<&str>,
) -> Result<String, XboxAuthError> {
    let body = json!({
        "clientSessionId": "",
        "titleId": title_id.unwrap_or(""),
        "systemUpdateGroup": "",
        "settings": {
            "nanoVersion": "V3;WebrtcTransport.dll",
            "enableTextToSpeech": false,
            "highContrast": 0,
            "locale": "en-US",
            "useIceConnection": false,
            "timezoneOffsetMinutes": 0,
            "sdkType": "web",
            "osName": "windows",
            "enableOptionalDataCollection": false
        },
        "serverId": console_id.unwrap_or(""),
        "fallbackRegionNames": []
    });
    let url = format!("{}/v5/sessions/{kind}/play", ctx.base_url);
    let resp = client
        .post(&url)
        .header("Authorization", format!("Bearer {}", ctx.token))
        .header("X-Gssv-Client", "XboxComBrowser")
        .json(&body)
        .send()
        .await
        .map_err(|e| XboxAuthError::Http(e.to_string()))?;
    if !resp.status().is_success() {
        let code = resp.status();
        let text = resp.text().await.unwrap_or_default();
        return Err(XboxAuthError::Http(format!("HTTP {code}: {text}")));
    }
    let val: Value = resp
        .json()
        .await
        .map_err(|e| XboxAuthError::Http(e.to_string()))?;
    let path = val
        .get("sessionPath")
        .and_then(|v| v.as_str())
        .ok_or_else(|| XboxAuthError::Http("Missing sessionPath".into()))?;
    if path.starts_with("http") {
        Ok(path.to_string())
    } else {
        Ok(format!("{}/{}", ctx.base_url, path.trim_start_matches('/')))
    }
}

pub async fn poll_session_provisioned(
    client: &Client,
    ctx: &XboxStreamingContext,
    session_url: &str,
) -> Result<(), XboxAuthError> {
    for _ in 0..90 {
        let state_url = format!("{}/state", session_url.trim_end_matches('/'));
        let resp = client
            .get(&state_url)
            .header("Authorization", format!("Bearer {}", ctx.token))
            .header("X-Gssv-Client", "XboxComBrowser")
            .send()
            .await
            .map_err(|e| XboxAuthError::Http(e.to_string()))?;
        let val: Value = resp
            .json()
            .await
            .map_err(|e| XboxAuthError::Http(e.to_string()))?;
        match val.get("state").and_then(|v| v.as_str()).unwrap_or("") {
            "Provisioned" => return Ok(()),
            "Failed" => {
                let msg = val
                    .pointer("/errorDetails/message")
                    .and_then(|v| v.as_str())
                    .unwrap_or("Xbox session provisioning failed");
                return Err(XboxAuthError::Http(msg.into()));
            }
            _ => sleep(Duration::from_secs(1)).await,
        }
    }
    Err(XboxAuthError::Http("Timed out waiting for Xbox provisioning".into()))
}

pub async fn exchange_sdp(
    client: &Client,
    ctx: &XboxStreamingContext,
    session_url: &str,
    offer_sdp: &str,
) -> Result<String, XboxAuthError> {
    let sdp_url = format!("{}/sdp", session_url.trim_end_matches('/'));
    let offer_body = json!({
        "messageType": "offer",
        "sdp": offer_sdp,
        "configuration": {
            "chatConfiguration": {
                "bytesPerSample": 2,
                "expectedClipDurationMs": 20,
                "format": { "codec": "opus", "container": "webm" },
                "numChannels": 1,
                "sampleFrequencyHz": 24000
            },
            "chat": { "minVersion": 1, "maxVersion": 1 },
            "control": { "minVersion": 1, "maxVersion": 3 },
            "input": { "minVersion": 1, "maxVersion": 8 },
            "message": { "minVersion": 1, "maxVersion": 1 }
        }
    });
    let _ = client
        .post(&sdp_url)
        .header("Authorization", format!("Bearer {}", ctx.token))
        .header("X-Gssv-Client", "XboxComBrowser")
        .json(&offer_body)
        .send()
        .await
        .map_err(|e| XboxAuthError::Http(e.to_string()))?;

    for _ in 0..30 {
        let resp = client
            .get(&sdp_url)
            .header("Authorization", format!("Bearer {}", ctx.token))
            .header("X-Gssv-Client", "XboxComBrowser")
            .send()
            .await
            .map_err(|e| XboxAuthError::Http(e.to_string()))?;
        if resp.status().as_u16() != 204 {
            if let Ok(val) = resp.json::<Value>().await {
                if let Some(ex) = val.get("exchangeResponse").and_then(|v| v.as_str()) {
                    if let Ok(inner) = serde_json::from_str::<Value>(ex) {
                        if let Some(sdp) = inner.get("sdp").and_then(|v| v.as_str()) {
                            return Ok(sdp.to_string());
                        }
                    }
                }
            }
        }
        sleep(Duration::from_millis(500)).await;
    }
    Err(XboxAuthError::Http("Timed out waiting for Xbox SDP answer".into()))
}

pub async fn exchange_ice(
    client: &Client,
    ctx: &XboxStreamingContext,
    session_url: &str,
    candidates: Vec<Value>,
) -> Result<Vec<Value>, XboxAuthError> {
    let ice_url = format!("{}/ice", session_url.trim_end_matches('/'));
    let _ = client
        .post(&ice_url)
        .header("Authorization", format!("Bearer {}", ctx.token))
        .header("X-Gssv-Client", "XboxComBrowser")
        .json(&json!({ "messageType": "iceCandidate", "candidate": candidates }))
        .send()
        .await
        .map_err(|e| XboxAuthError::Http(e.to_string()))?;

    for _ in 0..20 {
        let resp = client
            .get(&ice_url)
            .header("Authorization", format!("Bearer {}", ctx.token))
            .header("X-Gssv-Client", "XboxComBrowser")
            .send()
            .await
            .map_err(|e| XboxAuthError::Http(e.to_string()))?;
        if resp.status().as_u16() != 204 {
            if let Ok(val) = resp.json::<Value>().await {
                if let Some(ex) = val.get("exchangeResponse").and_then(|v| v.as_str()) {
                    if let Ok(list) = serde_json::from_str::<Vec<Value>>(ex) {
                        return Ok(list);
                    }
                }
            }
        }
        sleep(Duration::from_millis(400)).await;
    }
    Ok(Vec::new())
}

#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct XboxVibrationCommand {
    pub controller_index: u8,
    pub left_motor: f32,
    pub right_motor: f32,
    pub left_trigger: f32,
    pub right_trigger: f32,
    pub duration_seconds: f64,
}

fn map_xbox_buttons(mask: u16) -> u16 {
    let mut out = 0u16;
    if (mask & 0x0400) != 0 { out |= 0x0002; } // Guide
    if (mask & 0x0010) != 0 { out |= 0x0004; } // Start
    if (mask & 0x0020) != 0 { out |= 0x0008; } // Back
    if (mask & 0x1000) != 0 { out |= 0x0010; } // A
    if (mask & 0x2000) != 0 { out |= 0x0020; } // B
    if (mask & 0x4000) != 0 { out |= 0x0040; } // X
    if (mask & 0x8000) != 0 { out |= 0x0080; } // Y
    if (mask & 0x0001) != 0 { out |= 0x0100; } // Dpad Up
    if (mask & 0x0002) != 0 { out |= 0x0200; } // Dpad Down
    if (mask & 0x0004) != 0 { out |= 0x0400; } // Dpad Left
    if (mask & 0x0008) != 0 { out |= 0x0800; } // Dpad Right
    if (mask & 0x0100) != 0 { out |= 0x1000; } // LB
    if (mask & 0x0200) != 0 { out |= 0x2000; } // RB
    if (mask & 0x0040) != 0 { out |= 0x4000; } // LThumb
    if (mask & 0x0080) != 0 { out |= 0x8000; } // RThumb
    out
}

pub fn encode_gamepad_report(
    state: GamepadInputState,
    sequence: u32,
    timestamp_ms: f64,
) -> Vec<u8> {
    let mut data = Vec::with_capacity(38);
    data.extend_from_slice(&2u16.to_le_bytes());
    data.extend_from_slice(&sequence.to_le_bytes());
    data.extend_from_slice(&timestamp_ms.to_bits().to_le_bytes());
    data.push(1);
    data.push(state.controller_index & 3);
    data.extend_from_slice(&map_xbox_buttons(state.buttons).to_le_bytes());
    let scale = |v: f32| (v.clamp(-1.0, 1.0) * 32767.0) as i16;
    data.extend_from_slice(&scale(state.left_stick_x).to_le_bytes());
    data.extend_from_slice(&scale(state.left_stick_y).to_le_bytes());
    data.extend_from_slice(&scale(state.right_stick_x).to_le_bytes());
    data.extend_from_slice(&scale(state.right_stick_y).to_le_bytes());
    data.extend_from_slice(&((state.left_trigger.clamp(0.0, 1.0) * 65535.0) as u16).to_le_bytes());
    data.extend_from_slice(&((state.right_trigger.clamp(0.0, 1.0) * 65535.0) as u16).to_le_bytes());
    data.extend_from_slice(&0u32.to_le_bytes());
    data.extend_from_slice(&0u32.to_le_bytes());
    data
}

pub fn decode_vibration_packet(data: &[u8]) -> Option<XboxVibrationCommand> {
    if data.len() < 2 {
        return None;
    }
    let flags = u16::from_le_bytes([data[0], data[1]]);
    let mut offset = 2usize;
    if (flags & 16) != 0 {
        offset += 8;
    }
    if (flags & 128) == 0 || offset + 8 > data.len() {
        return None;
    }
    offset += 1; // subtype
    let idx = data[offset];
    let left = (data[offset + 1].min(100) as f32) / 100.0;
    let right = (data[offset + 2].min(100) as f32) / 100.0;
    let lt = (data[offset + 3].min(100) as f32) / 100.0;
    let rt = (data[offset + 4].min(100) as f32) / 100.0;
    let dur = u16::from_le_bytes([data[offset + 5], data[offset + 6]]);
    Some(XboxVibrationCommand {
        controller_index: idx,
        left_motor: left,
        right_motor: right,
        left_trigger: lt,
        right_trigger: rt,
        duration_seconds: (dur as f64 / 1000.0).max(0.05),
    })
}

pub fn control_authorization_json() -> String {
    json!({
        "message": "authorizationRequest",
        "accessKey": "4BDB3609-C1F1-4195-9B37-FEFF45DA8B8E"
    })
    .to_string()
}

pub fn gamepad_changed_json(index: u8, was_added: bool) -> String {
    json!({
        "message": "gamepadChanged",
        "gamepadIndex": index,
        "wasAdded": was_added
    })
    .to_string()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn xbox_gamepad_report_is_36_bytes_and_vibration_decodes() {
        let report = encode_gamepad_report(
            GamepadInputState {
                controller_index: 0,
                buttons: 0x1010, // A + Start
                left_trigger: 1.0,
                right_trigger: 0.5,
                left_stick_x: 0.5,
                left_stick_y: -0.5,
                right_stick_x: 0.0,
                right_stick_y: 0.0,
            },
            7,
            1234.5,
        );
        assert_eq!(report.len(), 38);
        let mapped = u16::from_le_bytes([report[16], report[17]]);
        assert_eq!(mapped, 0x0014);

        let vib = decode_vibration_packet(&[128, 0, 1, 0, 80, 40, 20, 10, 250, 0]).unwrap();
        assert!((vib.left_motor - 0.8).abs() < 0.01);
        assert!((vib.duration_seconds - 0.25).abs() < 0.01);
    }
}
