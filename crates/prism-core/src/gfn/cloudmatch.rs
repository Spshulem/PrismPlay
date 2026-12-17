use reqwest::Client;
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use thiserror::Error;
use uuid::Uuid;

use crate::models::StreamQualityConfig;

use super::{gfn_standard_headers, GFNEndpoints};

#[derive(Debug, Error)]
pub enum CloudMatchError {
    #[error("unauthorized (HTTP 401): {0}")]
    Unauthorized(String),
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

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct GfnIceServerConfig {
    pub urls: Vec<String>,
    pub username: Option<String>,
    pub credential: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct GfnSessionAllocation {
    pub session_id: String,
    pub status: i32,
    pub streaming_base_url: String,
    pub server_ip: String,
    pub signaling_url: String,
    pub queue_position: Option<i32>,
    pub accepted_sdr_hdr_mode: i32,
    pub is_in_queue: bool,
    pub client_id: String,
    pub device_id: String,
    pub ice_servers: Vec<GfnIceServerConfig>,
}

pub fn normalized_rig_host(value: Option<&str>) -> Option<String> {
    let host = value?.trim();
    if host.is_empty() || host.starts_with('.') {
        return None;
    }
    Some(host.to_string())
}

pub fn resolve_signaling_url(server_ip: &str, resource_path: &str) -> String {
    if resource_path.starts_with("rtsps://") || resource_path.starts_with("rtsp://") {
        let without_scheme = if let Some(rest) = resource_path.strip_prefix("rtsps://") {
            rest
        } else {
            resource_path.strip_prefix("rtsp://").unwrap_or(resource_path)
        };
        let host = without_scheme
            .split(':')
            .next()
            .and_then(|s| s.split('/').next());
        if let Some(valid_host) = normalized_rig_host(host) {
            return format!("wss://{valid_host}/nvst/");
        }
    }
    if resource_path.starts_with("wss://") {
        return resource_path.to_string();
    }
    let Some(clean_ip) = normalized_rig_host(Some(server_ip)) else {
        return String::new();
    };
    if resource_path.starts_with('/') {
        return format!("wss://{clean_ip}:443{resource_path}");
    }
    format!("wss://{clean_ip}:443/nvst/")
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
    if code == 401 {
        return Err(CloudMatchError::Unauthorized(val.to_string()));
    }
    if code >= 400 {
        return Err(CloudMatchError::Http(code, val.to_string()));
    }

    parse_session_response(&val, trimmed, client_id, device_id)
}

pub async fn poll_session(
    client: &Client,
    current: &GfnSessionAllocation,
    token: &str,
) -> Result<GfnSessionAllocation, CloudMatchError> {
    let base = if current.server_ip.is_empty() {
        current.streaming_base_url.trim_end_matches('/').to_string()
    } else {
        format!("https://{}", current.server_ip)
    };
    let url = format!("{base}/v2/session/{}", current.session_id);
    let mut req = client.get(&url);
    for (k, v) in gfn_standard_headers(
        token,
        &current.client_id,
        &current.device_id,
        false,
        "WEBRTC",
    ) {
        req = req.header(&k, &v);
    }
    let resp = req
        .send()
        .await
        .map_err(|e| CloudMatchError::Network(e.to_string()))?;
    let code = resp.status().as_u16();
    let val: Value = resp
        .json()
        .await
        .map_err(|e| CloudMatchError::Network(e.to_string()))?;
    if code == 401 {
        return Err(CloudMatchError::Unauthorized(val.to_string()));
    }
    if code >= 400 {
        return Err(CloudMatchError::Http(code, val.to_string()));
    }
    parse_session_response(
        &val,
        &current.streaming_base_url,
        &current.client_id,
        &current.device_id,
    )
}

pub async fn claim_session(
    client: &Client,
    current: &GfnSessionAllocation,
    app_id: &str,
    token: &str,
) -> Result<GfnSessionAllocation, CloudMatchError> {
    let base = if current.server_ip.is_empty() {
        current.streaming_base_url.trim_end_matches('/').to_string()
    } else {
        format!("https://{}", current.server_ip)
    };
    let url = format!(
        "{base}/v2/session/{}?keyboardLayout=en-US&languageCode=en_US",
        current.session_id
    );
    let mut req_data = json!({
        "audioMode": 2,
        "remoteControllersBitmap": 0,
        "sdrHdrMode": current.accepted_sdr_hdr_mode,
        "networkTestSessionId": Value::Null,
        "availableSupportedControllers": [],
        "clientVersion": "30.0",
        "deviceHashId": current.device_id,
        "internalTitle": Value::Null,
        "clientPlatformName": "windows",
        "metaData": [
            { "key": "SubSessionId", "value": Uuid::new_v4().to_string() },
            { "key": "wssignaling", "value": "1" },
            { "key": "GSStreamerType", "value": "WebRTC" },
            { "key": "networkType", "value": "Unknown" },
            { "key": "ClientImeSupport", "value": "0" },
            { "key": "surroundAudioInfo", "value": "2" }
        ],
        "surroundAudioInfo": 0,
        "clientTimezoneOffset": 0,
        "clientIdentification": "GFN-PC",
        "parentSessionId": Value::Null,
        "streamerVersion": 1,
        "appLaunchMode": 1,
        "sdkVersion": "1.0",
        "enhancedStreamMode": 1,
        "useOps": true,
        "clientDisplayHdrCapabilities": Value::Null,
        "accountLinked": true,
        "partnerCustomData": "",
        "enablePersistingInGameSettings": true,
        "secureRTSPSupported": false,
        "userAge": 26
    });
    if let Ok(app_int) = app_id.parse::<i64>() {
        req_data["appId"] = json!(app_int);
    }

    let body = json!({
        "action": 2,
        "data": "RESUME",
        "sessionRequestData": req_data,
        "metaData": []
    });

    let mut req = client.put(&url);
    for (k, v) in gfn_standard_headers(
        token,
        &current.client_id,
        &current.device_id,
        true,
        "WEBRTC",
    ) {
        req = req.header(&k, &v);
    }
    let resp = req
        .json(&body)
        .send()
        .await
        .map_err(|e| CloudMatchError::Network(e.to_string()))?;
    let code = resp.status().as_u16();
    let val: Value = resp
        .json()
        .await
        .map_err(|e| CloudMatchError::Network(e.to_string()))?;
    if code == 401 {
        return Err(CloudMatchError::Unauthorized(val.to_string()));
    }
    if code >= 400 {
        return Err(CloudMatchError::Http(code, val.to_string()));
    }
    parse_session_response(
        &val,
        &current.streaming_base_url,
        &current.client_id,
        &current.device_id,
    )
}

pub async fn stop_session(
    client: &Client,
    allocation: &GfnSessionAllocation,
    token: &str,
) -> Result<(), CloudMatchError> {
    let base = if allocation.server_ip.is_empty() {
        allocation.streaming_base_url.trim_end_matches('/').to_string()
    } else {
        format!("https://{}", allocation.server_ip)
    };
    let url = format!("{base}/v2/session/{}", allocation.session_id);
    let mut req = client.delete(&url);
    for (k, v) in gfn_standard_headers(
        token,
        &allocation.client_id,
        &allocation.device_id,
        false,
        "WEBRTC",
    ) {
        req = req.header(&k, &v);
    }
    let _ = req.send().await;
    Ok(())
}

pub fn parse_session_response(
    val: &Value,
    base_url: &str,
    client_id: &str,
    device_id: &str,
) -> Result<GfnSessionAllocation, CloudMatchError> {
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

    let resource_path = session
        .pointer("/connectionInfo/0/resourcePath")
        .and_then(|v| v.as_str())
        .unwrap_or("");
    let raw_ip = session
        .pointer("/connectionInfo/0/ip")
        .and_then(|v| v.as_str())
        .or_else(|| {
            session
                .pointer("/sessionControlInfo/ip")
                .and_then(|v| v.as_str())
        });
    let server_ip = normalized_rig_host(raw_ip)
        .or_else(|| {
            if !resource_path.is_empty() && !resource_path.starts_with('/') {
                url::Url::parse(resource_path)
                    .ok()
                    .and_then(|u| u.host_str().map(str::to_string))
            } else {
                None
            }
        })
        .unwrap_or_default();

    let signaling_url = resolve_signaling_url(&server_ip, resource_path);
    let accepted_sdr_hdr_mode = session
        .pointer("/monitorSettings/0/sdrHdrMode")
        .and_then(|v| v.as_i64())
        .or_else(|| {
            session
                .pointer("/sessionRequestData/sdrHdrMode")
                .and_then(|v| v.as_i64())
        })
        .unwrap_or(0) as i32;

    let mut ice_servers = Vec::new();
    let ice_arr = session
        .get("iceServerConfiguration")
        .and_then(|c| c.get("iceServers"))
        .or_else(|| session.get("iceServers"))
        .or_else(|| session.pointer("/connectionInfo/0/iceServers"))
        .and_then(|v| v.as_array());

    if let Some(arr) = ice_arr {
        for item in arr {
            let mut urls = Vec::new();
            if let Some(u) = item.get("url").and_then(|v| v.as_str()) {
                urls.push(u.to_string());
            }
            if let Some(arr_urls) = item.get("urls").and_then(|v| v.as_array()) {
                for entry in arr_urls {
                    if let Some(s) = entry.as_str() {
                        urls.push(s.to_string());
                    }
                }
            }
            if !urls.is_empty() {
                ice_servers.push(GfnIceServerConfig {
                    urls,
                    username: item
                        .get("username")
                        .and_then(|v| v.as_str())
                        .map(str::to_string),
                    credential: item
                        .get("credential")
                        .and_then(|v| v.as_str())
                        .map(str::to_string),
                });
            }
        }
    }

    Ok(GfnSessionAllocation {
        session_id,
        status,
        streaming_base_url: base_url.trim_end_matches('/').to_string(),
        server_ip,
        signaling_url,
        queue_position,
        accepted_sdr_hdr_mode,
        is_in_queue: status == 1 && queue_position.is_some_and(|q| q > 0),
        client_id: client_id.to_string(),
        device_id: device_id.to_string(),
        ice_servers,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn signaling_url_resolves_all_cloudmatch_shapes() {
        assert_eq!(
            resolve_signaling_url("1.2.3.4", "rtsps://rig-host.nvidiagrid.net:48322/foo"),
            "wss://rig-host.nvidiagrid.net/nvst/"
        );
        assert_eq!(
            resolve_signaling_url("1.2.3.4", "wss://direct.rig.net/custom"),
            "wss://direct.rig.net/custom"
        );
        assert_eq!(
            resolve_signaling_url("1.2.3.4", "/nvst/sign_in"),
            "wss://1.2.3.4:443/nvst/sign_in"
        );
        assert_eq!(
            resolve_signaling_url("1.2.3.4", ""),
            "wss://1.2.3.4:443/nvst/"
        );
        assert_eq!(resolve_signaling_url("", ""), "");
    }

    #[test]
    fn parse_session_response_extracts_ice_and_queue() {
        let sample = json!({
            "session": {
                "sessionId": "sess-99",
                "status": 1,
                "seatSetupInfo": { "queuePosition": 4 },
                "monitorSettings": [{ "sdrHdrMode": 2 }],
                "connectionInfo": [{
                    "ip": "203.0.113.10",
                    "resourcePath": "rtsps://rig.cloud.nvidiagrid.net:48322"
                }],
                "iceServers": [
                    { "urls": ["stun:stun.nvidiagrid.net:3478"] },
                    { "url": "turn:turn.nvidiagrid.net:3478", "username": "u1", "credential": "p1" }
                ]
            }
        });
        let alloc = parse_session_response(&sample, "https://prod.cloudmatchbeta.nvidiagrid.net", "cid", "did").unwrap();
        assert_eq!(alloc.session_id, "sess-99");
        assert!(alloc.is_in_queue);
        assert_eq!(alloc.queue_position, Some(4));
        assert_eq!(alloc.accepted_sdr_hdr_mode, 2);
        assert_eq!(alloc.signaling_url, "wss://rig.cloud.nvidiagrid.net/nvst/");
        assert_eq!(alloc.ice_servers.len(), 2);
        assert_eq!(alloc.ice_servers[1].username.as_deref(), Some("u1"));
    }
}
