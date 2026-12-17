use std::net::SocketAddr;
use std::time::Duration;
use thiserror::Error;
use tokio::net::{TcpStream, UdpSocket};
use tokio::time::timeout;

#[derive(Debug, Error)]
pub enum NetworkError {
    #[error("invalid MAC address: {0}")]
    InvalidMac(String),
    #[error("socket error: {0}")]
    Io(String),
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
}
