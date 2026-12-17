use reqwest::Client;
use serde::{Deserialize, Serialize};
use std::collections::{BTreeMap, HashSet};
use std::net::SocketAddr;
use std::time::Duration;
use thiserror::Error;
use tokio::net::{TcpStream, UdpSocket};
use tokio::time::timeout;

use crate::models::{CatalogItem, ProviderId};

#[derive(Debug, Error)]
pub enum NetworkError {
    #[error("invalid MAC address: {0}")]
    InvalidMac(String),
    #[error("socket error: {0}")]
    Io(String),
    #[error("host query failed: {0}")]
    Query(String),
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct DiscoveredPlayStationConsole {
    pub host_id: String,
    pub name: String,
    pub model: String,
    pub address: String,
    pub port: u16,
    pub system_version: Option<String>,
    pub is_standby: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct MoonlightServerInfo {
    pub hostname: String,
    pub unique_id: String,
    pub mac_address: Option<String>,
    pub https_port: u16,
    pub external_port: u16,
    pub is_paired: bool,
    pub current_game: i32,
    pub supports_hevc: bool,
}

pub fn parse_mac_bytes(mac: &str) -> Result<[u8; 6], NetworkError> {
    let hex_only: String = mac.chars().filter(|c| c.is_ascii_hexdigit()).collect();
    if hex_only.len() != 12 {
        return Err(NetworkError::InvalidMac(mac.to_string()));
    }
    let mut bytes = [0u8; 6];
    for (idx, chunk) in hex_only.as_bytes().chunks_exact(2).enumerate() {
        let s = std::str::from_utf8(chunk)
            .map_err(|_| NetworkError::InvalidMac(mac.to_string()))?;
        bytes[idx] = u8::from_str_radix(s, 16)
            .map_err(|_| NetworkError::InvalidMac(mac.to_string()))?;
    }
    Ok(bytes)
}

pub fn build_wol_magic_packet(mac: &str) -> Result<[u8; 102], NetworkError> {
    let mac_bytes = parse_mac_bytes(mac)?;
    let mut packet = [0u8; 102];
    packet[0..6].fill(0xFF);
    for i in 0..16 {
        let offset = 6 + i * 6;
        packet[offset..offset + 6].copy_from_slice(&mac_bytes);
    }
    Ok(packet)
}

pub async fn send_wol(mac: &str, broadcast_ip: &str, port: u16) -> Result<(), NetworkError> {
    let packet = build_wol_magic_packet(mac)?;
    let sock = UdpSocket::bind("0.0.0.0:0")
        .await
        .map_err(|e| NetworkError::Io(e.to_string()))?;
    sock.set_broadcast(true)
        .map_err(|e| NetworkError::Io(e.to_string()))?;
    let target: SocketAddr = format!("{broadcast_ip}:{port}")
        .parse()
        .map_err(|e: std::net::AddrParseError| NetworkError::Io(e.to_string()))?;
    sock.send_to(&packet, target)
        .await
        .map_err(|e| NetworkError::Io(e.to_string()))?;
    Ok(())
}

pub async fn probe_tcp_host(address: &str, port: u16, timeout_ms: u64) -> bool {
    let addr = format!("{address}:{port}");
    timeout(Duration::from_millis(timeout_ms), TcpStream::connect(addr))
        .await
        .map(|res| res.is_ok())
        .unwrap_or(false)
}

pub fn build_ps_discovery_probe(is_ps5: bool) -> Vec<u8> {
    let ddp = if is_ps5 { "00030010" } else { "00020020" };
    format!("SRCH * HTTP/1.1\r\ndevice-discovery-protocol-version:{ddp}\r\n\r\n").into_bytes()
}

pub fn build_ps_wakeup_packet(credential_id: &str, is_ps5: bool) -> Vec<u8> {
    let ddp = if is_ps5 { "00030010" } else { "00020020" };
    format!(
        "WAKEUP * HTTP/1.1\r\nclient-type:vr\r\nauth-type:R\r\nuser-credential:{credential_id}\r\ndevice-discovery-protocol-version:{ddp}\r\n\r\n"
    )
    .into_bytes()
}

pub fn parse_ps_discovery_response(
    data: &[u8],
    source_addr: &str,
) -> Option<DiscoveredPlayStationConsole> {
    let text = std::str::from_utf8(data).ok()?;
    let mut lines = text.split("\r\n");
    let first = lines.next()?;
    if !first.contains("HTTP/1.1") {
        return None;
    }
    let is_standby = first.contains("620");
    let mut headers = BTreeMap::new();
    for line in lines {
        if let Some((k, v)) = line.split_once(':') {
            headers.insert(k.trim().to_lowercase(), v.trim().to_string());
        }
    }
    let host_id = headers
        .get("host-id")
        .filter(|s| !s.is_empty())
        .cloned()
        .unwrap_or_else(|| source_addr.to_string());
    let name = headers
        .get("host-name")
        .filter(|s| !s.is_empty())
        .cloned()
        .unwrap_or_else(|| format!("PlayStation ({source_addr})"));
    let model = headers
        .get("host-type")
        .filter(|s| !s.is_empty())
        .cloned()
        .unwrap_or_else(|| "PS5".into());
    let port = headers
        .get("host-request-port")
        .and_then(|s| s.parse::<u16>().ok())
        .unwrap_or(9295);
    let system_version = headers.get("system-version").cloned();

    Some(DiscoveredPlayStationConsole {
        host_id,
        name,
        model,
        address: source_addr.to_string(),
        port,
        system_version,
        is_standby,
    })
}

pub async fn discover_ps_consoles(timeout_ms: u64) -> Vec<DiscoveredPlayStationConsole> {
    let Ok(sock) = UdpSocket::bind("0.0.0.0:0").await else {
        return Vec::new();
    };
    if sock.set_broadcast(true).is_err() {
        return Vec::new();
    }
    let _ = sock
        .send_to(&build_ps_discovery_probe(true), "255.255.255.255:9302")
        .await;
    let _ = sock
        .send_to(&build_ps_discovery_probe(false), "255.255.255.255:987")
        .await;

    let mut found = Vec::new();
    let mut seen = HashSet::new();
    let deadline = tokio::time::Instant::now() + Duration::from_millis(timeout_ms.max(250));
    let mut buf = [0u8; 2048];

    while tokio::time::Instant::now() < deadline {
        let remaining = deadline.saturating_duration_since(tokio::time::Instant::now());
        match timeout(remaining, sock.recv_from(&mut buf)).await {
            Ok(Ok((n, addr))) => {
                if let Some(console) =
                    parse_ps_discovery_response(&buf[..n], &addr.ip().to_string())
                {
                    if seen.insert(console.host_id.clone()) {
                        found.push(console);
                    }
                }
            }
            _ => break,
        }
    }
    found
}

pub async fn send_ps_wakeup(
    address: &str,
    credential_id: &str,
    is_ps5: bool,
) -> Result<(), NetworkError> {
    let port = if is_ps5 { 9302 } else { 987 };
    let sock = UdpSocket::bind("0.0.0.0:0")
        .await
        .map_err(|e| NetworkError::Io(e.to_string()))?;
    let target: SocketAddr = format!("{address}:{port}")
        .parse()
        .map_err(|e: std::net::AddrParseError| NetworkError::Io(e.to_string()))?;
    sock.send_to(&build_ps_wakeup_packet(credential_id, is_ps5), target)
        .await
        .map_err(|e| NetworkError::Io(e.to_string()))?;
    Ok(())
}

fn extract_xml_tag(xml: &str, tag: &str) -> Option<String> {
    let open = format!("<{tag}>");
    let close = format!("</{tag}>");
    let start = xml.find(&open)? + open.len();
    let end = xml[start..].find(&close)? + start;
    Some(xml[start..end].trim().to_string())
}

pub fn parse_moonlight_server_info(xml: &str) -> Option<MoonlightServerInfo> {
    let hostname = extract_xml_tag(xml, "hostname")?;
    if hostname.is_empty() {
        return None;
    }
    let unique_id = extract_xml_tag(xml, "uniqueid").unwrap_or_else(|| hostname.clone());
    let mac_address = extract_xml_tag(xml, "mac").filter(|s| !s.is_empty());
    let https_port = extract_xml_tag(xml, "HttpsPort")
        .and_then(|s| s.parse::<u16>().ok())
        .unwrap_or(47984);
    let external_port = extract_xml_tag(xml, "ExternalPort")
        .and_then(|s| s.parse::<u16>().ok())
        .unwrap_or(47989);
    let is_paired = extract_xml_tag(xml, "PairStatus").as_deref() == Some("1");
    let current_game = extract_xml_tag(xml, "currentgame")
        .and_then(|s| s.parse::<i32>().ok())
        .unwrap_or(0);
    let codec_mode = extract_xml_tag(xml, "ServerCodecModeSupport")
        .and_then(|s| s.parse::<i32>().ok())
        .unwrap_or(256);

    Some(MoonlightServerInfo {
        hostname,
        unique_id,
        mac_address,
        https_port,
        external_port,
        is_paired,
        current_game,
        supports_hevc: (codec_mode & 0x100) != 0 || codec_mode >= 256,
    })
}

pub fn parse_moonlight_applist(xml: &str, host_id: &str, host_name: &str) -> Vec<CatalogItem> {
    let mut items = Vec::new();
    let mut rest = xml;
    while let Some(start) = rest.find("<App>") {
        let after_start = &rest[start + 5..];
        let Some(end) = after_start.find("</App>") else {
            break;
        };
        let block = &after_start[..end];
        if let (Some(app_id), Some(title)) =
            (extract_xml_tag(block, "ID"), extract_xml_tag(block, "AppTitle"))
        {
            let hdr = extract_xml_tag(block, "IsHdrSupported").as_deref() != Some("0");
            let mut metadata = BTreeMap::new();
            metadata.insert("hostId".into(), host_id.to_string());
            metadata.insert("appId".into(), app_id.clone());
            items.push(CatalogItem {
                id: format!("moonlight:{host_id}:{app_id}"),
                provider_id: ProviderId::Moonlight,
                title,
                subtitle: format!("Host: {host_name}"),
                artwork_url: None,
                storefront: Some("Sunshine / Apollo".into()),
                is_console_target: false,
                supports_hdr: hdr,
                supports_120hz: true,
                metadata,
            });
        }
        rest = &after_start[end + 6..];
    }
    items
}

pub async fn query_moonlight_host(
    client: &Client,
    address: &str,
    port: u16,
) -> Result<(MoonlightServerInfo, Vec<CatalogItem>), NetworkError> {
    let info_url = format!("http://{address}:{port}/serverinfo");
    let resp = client
        .get(&info_url)
        .timeout(Duration::from_secs(4))
        .send()
        .await
        .map_err(|e| NetworkError::Query(e.to_string()))?;
    let xml = resp
        .text()
        .await
        .map_err(|e| NetworkError::Query(e.to_string()))?;
    let info = parse_moonlight_server_info(&xml)
        .ok_or_else(|| NetworkError::Query("Invalid Moonlight /serverinfo XML".into()))?;

    let mut apps = Vec::new();
    if info.is_paired {
        let app_url = format!("http://{address}:{port}/applist");
        if let Ok(app_resp) = client.get(&app_url).timeout(Duration::from_secs(4)).send().await {
            if let Ok(app_xml) = app_resp.text().await {
                apps = parse_moonlight_applist(&app_xml, &info.unique_id, &info.hostname);
            }
        }
    }
    Ok((info, apps))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn wol_magic_packet_supports_colon_hyphen_and_compact_mac() {
        let p1 = build_wol_magic_packet("AA:BB:CC:DD:EE:FF").unwrap();
        let p2 = build_wol_magic_packet("aa-bb-cc-dd-ee-ff").unwrap();
        let p3 = build_wol_magic_packet("aabbccddeeff").unwrap();
        assert_eq!(p1.len(), 102);
        assert_eq!(p1, p2);
        assert_eq!(p2, p3);
        assert_eq!(&p1[0..6], &[0xFF; 6]);
        assert_eq!(&p1[6..12], &[0xAA, 0xBB, 0xCC, 0xDD, 0xEE, 0xFF]);
        assert_eq!(&p1[96..102], &[0xAA, 0xBB, 0xCC, 0xDD, 0xEE, 0xFF]);
        assert!(build_wol_magic_packet("not-a-mac").is_err());
    }

    #[test]
    fn ps_discovery_and_moonlight_xml_parse_cleanly() {
        let probe = String::from_utf8(build_ps_discovery_probe(true)).unwrap();
        assert!(probe.contains("SRCH * HTTP/1.1"));
        assert!(probe.contains("00030010"));

        let ps_resp = b"HTTP/1.1 200 Ok\r\nhost-id: PS5-AABB11\r\nhost-name: Living Room PS5\r\nhost-type: PS5\r\nhost-request-port: 9295\r\nsystem-version: 10000000\r\n\r\n";
        let console = parse_ps_discovery_response(ps_resp, "192.168.1.50").unwrap();
        assert_eq!(console.host_id, "PS5-AABB11");
        assert_eq!(console.name, "Living Room PS5");
        assert_eq!(console.port, 9295);
        assert!(!console.is_standby);

        let info_xml = "<root status_code=\"200\"><hostname>SunshinePC</hostname><uniqueid>uuid-123</uniqueid><mac>AA:BB:CC:DD:EE:FF</mac><PairStatus>1</PairStatus><HttpsPort>47984</HttpsPort><ExternalPort>47989</ExternalPort><ServerCodecModeSupport>256</ServerCodecModeSupport></root>";
        let info = parse_moonlight_server_info(info_xml).unwrap();
        assert_eq!(info.hostname, "SunshinePC");
        assert!(info.is_paired);
        assert!(info.supports_hevc);

        let apps_xml = "<root status_code=\"200\"><App><ID>101</ID><AppTitle>Desktop</AppTitle><IsHdrSupported>1</IsHdrSupported></App><App><ID>202</ID><AppTitle>Steam Big Picture</AppTitle><IsHdrSupported>1</IsHdrSupported></App></root>";
        let apps = parse_moonlight_applist(apps_xml, &info.unique_id, &info.hostname);
        assert_eq!(apps.len(), 2);
        assert_eq!(apps[1].title, "Steam Big Picture");
        assert_eq!(apps[1].metadata.get("appId").unwrap(), "202");
    }
}
