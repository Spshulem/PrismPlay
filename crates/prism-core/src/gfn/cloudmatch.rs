use reqwest::Client;
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use thiserror::Error;
use uuid::Uuid;

use crate::models::StreamQualityConfig;

use super::{gfn_standard_headers, GFNEndpoints};

#[derive(Debug, Error)]
pub enum CloudMatchError {
    #[error("CloudMatch HTTP error ({0}): {1}")]
    Http(u16, String),
    #[error("CloudMatch request failed: {0}")]
    Network(String),
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct GfnServerZone {
    pub name: String,
    pub address: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct GfnServerInfo {
    pub regions: Vec<GfnServerZone>,
    pub local_region_name: Option<String>,
    pub vpc_id: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct GfnSessionAllocation {
    pub session_id: String,
    pub status: i32,
    pub streaming_base_url: String,
    pub server_ip: Option<String>,
    pub signaling_url: Option<String>,
    pub queue_position: Option<i32>,
    pub accepted_sdr_hdr_mode: i32,
    pub is_in_queue: bool,
}

pub async fn fetch_server_info(
    client: &Client,
    base_url: &str,
    token: &str,
    device_id: &str,
) -> Result<GfnServerInfo, CloudMatchError> {
    let trimmed = base_url.trim_end_matches('/');
    let url = format!("{trimmed}/v2/serverInfo");
    let mut req = client.get(&url);
    for (k, v) in gfn_standard_headers(
        token,
        GFNEndpoints::GFN_CLIENT_ID,
        device_id,
        true,
        "NVIDIA-CLASSIC",
    ) {
        req = req.header(&k, &v);
    }
    let resp = req
        .send()
        .await
        .map_err(|e| CloudMatchError::Network(e.to_string()))?;
    if !resp.status().is_success() {
        let code = resp.status().as_u16();
        let body = resp.text().await.unwrap_or_default();
        return Err(CloudMatchError::Http(code, body));
    }
    let json_val: Value = resp
        .json()
        .await
        .map_err(|e| CloudMatchError::Network(e.to_string()))?;

    let mut regions = Vec::new();
    if let Some(arr) = json_val
        .pointer("/metaData")
        .or_else(|| json_val.pointer("/serverInfo/metaData"))
        .and_then(|v| v.as_array())
    {
        for entry in arr {
            if let (Some(key), Some(val)) = (
                entry.get("key").and_then(|v| v.as_str()),
                entry.get("value").and_then(|v| v.as_str()),
            ) {
                if !key.is_empty() && val.starts_with("http") {
                    regions.push(GfnServerZone {
                        name: key.into(),
                        address: if val.ends_with('/') {
                            val.into()
                        } else {
                            format!("{val}/")
                        },
                    });
                }
            }
        }
    }

    let vpc_id = json_val
        .pointer("/requestStatus/serverId")
        .and_then(|v| v.as_str())
        .map(|s| s.to_string());
    let local_region_name = json_val
        .get("localRegionName")
        .and_then(|v| v.as_str())
        .map(|s| s.to_string());

    Ok(GfnServerInfo {
        regions,
        local_region_name,
        vpc_id,
    })
}

pub async fn allocate_session(
    client: &Client,
    base_url: &str,
    token: &str,
    app_id: &str,
    quality: &StreamQualityConfig,
    device_id: &str,
    client_id: &str,
) -> Result<GfnSessionAllocation, CloudMatchError> {
    let session_id = Uuid::new_v4().to_string();
    let trimmed = base_url.trim_end_matches('/');
    let url = format!("{trimmed}/v2/session");
    let (w, h) = quality.effective_dimensions();
    let sdr_hdr_mode = if quality.prefer_hdr10 { 2 } else { 0 };
    let color_depth = if quality.prefer_hdr10 { 10 } else { 8 };

    let payload = json!({
        "sessionRequestData": {
            "appId": app_id,
            "internalTitle": Value::Null,
            "availableSupportedControllers": [],
            "networkTestSessionId": Value::Null,
            "parentSessionId": Value::Null,
            "clientIdentification": "NVIDIA-PC",
            "deviceHashId": device_id,
            "clientVersion": GFNEndpoints::GFN_CLIENT_VERSION,
            "sdkVersion": "1.0",
            "streamerVersion": 1,
            "clientPlatformName": if quality.steam_deck_mode { "linux" } else { "windows" },
            "clientRequestMonitorSettings": [{
                "widthInPixels": w,
                "heightInPixels": h,
                "framesPerSecond": quality.target_fps,
                "sdrHdrMode": sdr_hdr_mode,
                "displayData": {
                    "desiredContentMaxLuminance": 1000,
                    "desiredContentMinLuminance": 0,
                    "desiredContentMaxFrameAverageLuminance": 600
                },
                "dpi": 0
            }],
            "useOps": true,
            "audioMode": 2,
            "metaData": [
                { "key": "SubSessionId", "value": session_id },
                { "key": "streamerProbingMode", "value": "0" },
                { "key": "colorDepth", "value": color_depth.to_string() }
            ],
            "sdrHdrMode": sdr_hdr_mode,
            "clientDisplayHdrCapabilities": {
                "version": 1,
                "hdrEdrSupportedFlagsBitmask": if quality.prefer_hdr10 { 1 } else { 0 },
                "staticMetadataDescriptorId": 0
            },
            "surroundAudioInfo": 0,
            "accountLinked": true,
            "partnerCustomData": "",
            "enablePersistingGameSettings": true,
            "secureRTSPSupported": true,
            "requestsNonce": Uuid::new_v4().to_string(),
            "appLaunchMode": 1,
            "gameTitle": Value::Null,
            "clientTimezoneOffset": 0
        }
    });

    let mut req = client.post(&url);
    for (k, v) in gfn_standard_headers(token, client_id, device_id, true, "WEBRTC") {
        req = req.header(&k, &v);
    }
    let resp = req
        .json(&payload)
        .send()
        .await
        .map_err(|e| CloudMatchError::Network(e.to_string()))?;
    let code = resp.status().as_u16();
    let val: Value = resp
        .json()
        .await
        .map_err(|e| CloudMatchError::Network(e.to_string()))?;
    if code >= 400 {
        return Err(CloudMatchError::Http(code, val.to_string()));
    }

    parse_session_response(&val, trimmed)
}

fn parse_session_response(val: &Value, base_url: &str) -> Result<GfnSessionAllocation, CloudMatchError> {
    let session = val.get("session").unwrap_or(val);
    let session_id = session
        .get("sessionId")
        .and_then(|v| v.as_str())
        .unwrap_or("")
        .to_string();
    let status = session.get("status").and_then(|v| v.as_i64()).unwrap_or(0) as i32;
    let queue_position = session
        .pointer("/seatSetupInfo/queuePosition")
        .and_then(|v| v.as_i64())
        .map(|n| n as i32);
    let server_ip = session
        .pointer("/connectionInfo/0/ip")
        .and_then(|v| v.as_str())
        .map(|s| s.to_string());
    let signaling_url = session
        .pointer("/connectionInfo/0/resourcePath")
        .and_then(|v| v.as_str())
        .map(|s| s.to_string());

    Ok(GfnSessionAllocation {
        session_id,
        status,
        streaming_base_url: base_url.into(),
        server_ip,
        signaling_url,
        queue_position,
        accepted_sdr_hdr_mode: 0,
        is_in_queue: status == 1 && queue_position.is_some_and(|q| q > 0),
    })
}
