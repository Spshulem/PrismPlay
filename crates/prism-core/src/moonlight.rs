use crate::models::{GamepadInputState, KeyboardInputEvent, MouseInputEvent, StreamQualityConfig};
use serde::{Deserialize, Serialize};
use thiserror::Error;
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::net::TcpStream;
use tokio::time::{timeout, Duration};

#[derive(Debug, Error)]
pub enum MoonlightError {
    #[error("Moonlight I/O error: {0}")]
    Io(String),
    #[error("Moonlight HTTP error: {0}")]
    Http(String),
    #[error("Moonlight RTSP error: {0}")]
    Rtsp(String),
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct MoonlightRtpPacket {
    pub sequence: u16,
    pub timestamp: u32,
    pub ssrc: u32,
    pub payload_type: u8,
    pub marker: bool,
    pub payload_offset: usize,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct MoonlightLaunchResult {
    pub rtsp_url: String,
    pub rtsp_handshake_ok: bool,
    pub rtsp_responses: Vec<String>,
}

pub fn encode_gamepad(state: GamepadInputState) -> Vec<u8> {
    let mut pkt = Vec::with_capacity(20);
    pkt.extend_from_slice(&0x000Cu16.to_le_bytes());
    pkt.extend_from_slice(&18u16.to_le_bytes());
    pkt.extend_from_slice(&(state.controller_index as u16).to_le_bytes());
    pkt.extend_from_slice(&0x000Fu16.to_le_bytes());
    pkt.extend_from_slice(&state.buttons.to_le_bytes());
    pkt.push((state.left_trigger.clamp(0.0, 1.0) * 255.0) as u8);
    pkt.push((state.right_trigger.clamp(0.0, 1.0) * 255.0) as u8);
    pkt.extend_from_slice(&((state.left_stick_x.clamp(-1.0, 1.0) * 32767.0) as i16).to_le_bytes());
    pkt.extend_from_slice(&((state.left_stick_y.clamp(-1.0, 1.0) * 32767.0) as i16).to_le_bytes());
    pkt.extend_from_slice(&((state.right_stick_x.clamp(-1.0, 1.0) * 32767.0) as i16).to_le_bytes());
    pkt.extend_from_slice(&((state.right_stick_y.clamp(-1.0, 1.0) * 32767.0) as i16).to_le_bytes());
    pkt
}

pub fn encode_mouse(event: MouseInputEvent) -> Vec<u8> {
    let mut pkt = Vec::with_capacity(8);
    match event {
        MouseInputEvent::RelativeMove { dx, dy } => {
            pkt.extend_from_slice(&0x0007u16.to_le_bytes());
            pkt.extend_from_slice(&dx.to_le_bytes());
            pkt.extend_from_slice(&dy.to_le_bytes());
        }
        MouseInputEvent::Button { index, is_down } => {
            pkt.extend_from_slice(&0x0008u16.to_le_bytes());
            pkt.push(if is_down { 0x01 } else { 0x02 });
            pkt.push(index.saturating_add(1));
        }
        MouseInputEvent::Wheel { delta_y } => {
            pkt.extend_from_slice(&0x000Au16.to_le_bytes());
            pkt.extend_from_slice(&delta_y.to_le_bytes());
        }
    }
    pkt
}

pub fn encode_keyboard(event: KeyboardInputEvent) -> Vec<u8> {
    let mut pkt = Vec::with_capacity(6);
    pkt.extend_from_slice(&(if event.is_down { 0x0003u16 } else { 0x0004u16 }).to_le_bytes());
    pkt.extend_from_slice(&event.key_code.to_le_bytes());
    pkt.push((event.modifiers & 0x0F) as u8);
    pkt
}

pub fn build_launch_url(
    host: &str,
    port: u16,
    app_id: &str,
    unique_id: &str,
    quality: &StreamQualityConfig,
) -> String {
    let (w, h) = quality.effective_dimensions();
    format!(
        "http://{}:{}/launch?uniqueid={}&appid={}&mode={}x{}x{}&additionalStates=1&sops=1&rikey=00112233445566778899AABBCCDDEEFF&rikeyid=1",
        host,
        port,
        unique_id,
        app_id,
        w,
        h,
        quality.target_fps
    )
}

pub fn parse_rtsp_session_url(xml: &str) -> Option<String> {
    for tag in ["sessionUrl0", "sessionUrl"] {
        let open = format!("<{tag}>");
        let close = format!("</{tag}>");
        if let Some(start) = xml.find(&open) {
            let after = &xml[start + open.len()..];
            if let Some(end) = after.find(&close) {
                let candidate = after[..end].trim();
                if !candidate.is_empty() {
                    return Some(candidate.to_string());
                }
            }
        }
    }
    None
}

pub fn build_rtsp_sequence(rtsp_url: &str, fps: u32, bitrate_kbps: u32) -> Vec<String> {
    vec![
        format!("OPTIONS {rtsp_url} RTSP/1.0\r\nCSeq: 1\r\n\r\n"),
        format!("DESCRIBE {rtsp_url} RTSP/1.0\r\nCSeq: 2\r\nAccept: application/sdp\r\n\r\n"),
        "SETUP streamid=video/0/0 RTSP/1.0\r\nCSeq: 3\r\nTransport: unicast;X-GS-ClientPort=47998\r\n\r\n".into(),
        format!(
            "ANNOUNCE streamid=control/13/0 RTSP/1.0\r\nCSeq: 4\r\nContent-Type: application/sdp\r\nX-Prism-FPS: {fps}\r\nX-Prism-Bitrate: {bitrate_kbps}\r\n\r\n"
        ),
        "PLAY / RTSP/1.0\r\nCSeq: 5\r\n\r\n".into(),
    ]
}

pub fn parse_rtp_video_packet(packet: &[u8]) -> Option<MoonlightRtpPacket> {
    if packet.len() < 12 || (packet[0] >> 6) != 2 {
        return None;
    }
    let csrc_count = (packet[0] & 0x0F) as usize;
    let has_ext = (packet[0] & 0x10) != 0;
    let marker = (packet[1] & 0x80) != 0;
    let payload_type = packet[1] & 0x7F;
    let sequence = u16::from_be_bytes([packet[2], packet[3]]);
    let timestamp = u32::from_be_bytes([packet[4], packet[5], packet[6], packet[7]]);
    let ssrc = u32::from_be_bytes([packet[8], packet[9], packet[10], packet[11]]);
    let mut offset = 12 + csrc_count * 4;
    if has_ext {
        if packet.len() < offset + 4 {
            return None;
        }
        let ext_words = u16::from_be_bytes([packet[offset + 2], packet[offset + 3]]) as usize;
        offset += 4 + ext_words * 4;
    }
    if offset > packet.len() {
        return None;
    }
    Some(MoonlightRtpPacket {
        sequence,
        timestamp,
        ssrc,
        payload_type,
        marker,
        payload_offset: offset,
    })
}

pub async fn run_rtsp_handshake(
    host: &str,
    port: u16,
    rtsp_url: &str,
    fps: u32,
    bitrate_kbps: u32,
) -> Result<Vec<String>, MoonlightError> {
    let addr = format!("{host}:{port}");
    let mut stream = timeout(Duration::from_secs(3), TcpStream::connect(&addr))
        .await
        .map_err(|_| MoonlightError::Rtsp(format!("Timed out connecting to {addr}")))?
        .map_err(|e| MoonlightError::Io(e.to_string()))?;

    let msgs = build_rtsp_sequence(rtsp_url, fps, bitrate_kbps);
    let mut responses = Vec::with_capacity(msgs.len());
    let mut buf = [0u8; 2048];
    for msg in msgs {
        timeout(Duration::from_secs(2), stream.write_all(msg.as_bytes()))
            .await
            .map_err(|_| MoonlightError::Rtsp("RTSP write timed out".into()))?
            .map_err(|e| MoonlightError::Io(e.to_string()))?;
        let n = timeout(Duration::from_secs(2), stream.read(&mut buf))
            .await
            .map_err(|_| MoonlightError::Rtsp("RTSP response timed out".into()))?
            .map_err(|e| MoonlightError::Io(e.to_string()))?;
        responses.push(
            String::from_utf8_lossy(&buf[..n])
                .lines()
                .next()
                .unwrap_or("")
                .to_string(),
        );
    }
    Ok(responses)
}

pub async fn launch_app(
    client: &reqwest::Client,
    host: &str,
    http_port: u16,
    app_id: &str,
    unique_id: &str,
    quality: &StreamQualityConfig,
) -> Result<MoonlightLaunchResult, MoonlightError> {
    let url = build_launch_url(host, http_port, app_id, unique_id, quality);
    let resp = client
        .get(&url)
        .timeout(Duration::from_secs(5))
        .send()
        .await
        .map_err(|e| MoonlightError::Http(e.to_string()))?;
    let body = resp.text().await.unwrap_or_default();
    let rtsp_url = parse_rtsp_session_url(&body)
        .unwrap_or_else(|| format!("rtsp://{host}:48010/nvstream"));

    let parsed_port = url::Url::parse(&rtsp_url)
        .ok()
        .and_then(|u| u.port())
        .unwrap_or(48010);

    match run_rtsp_handshake(host, parsed_port, &rtsp_url, quality.target_fps, quality.bitrate_kbps()).await {
        Ok(rtsp_responses) => Ok(MoonlightLaunchResult {
            rtsp_url,
            rtsp_handshake_ok: true,
            rtsp_responses,
        }),
        Err(_) => Ok(MoonlightLaunchResult {
            rtsp_url,
            rtsp_handshake_ok: false,
            rtsp_responses: Vec::new(),
        }),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn encodes_gamepad_mouse_keyboard_and_parses_rtsp_and_rtp() {
        let gp = encode_gamepad(GamepadInputState {
            controller_index: 0,
            buttons: 0x1000,
            left_trigger: 1.0,
            right_trigger: 0.5,
            left_stick_x: 0.5,
            left_stick_y: -0.5,
            right_stick_x: 0.0,
            right_stick_y: 0.0,
        });
        assert_eq!(gp.len(), 20);
        assert_eq!(&gp[0..2], &0x000Cu16.to_le_bytes());
        assert_eq!(gp[10], 255);

        let mouse = encode_mouse(MouseInputEvent::RelativeMove { dx: 12, dy: -4 });
        assert_eq!(mouse.len(), 6);
        assert_eq!(&mouse[0..2], &0x0007u16.to_le_bytes());

        let kb = encode_keyboard(KeyboardInputEvent {
            key_code: 40,
            is_down: true,
            modifiers: 0x02,
        });
        assert_eq!(kb.len(), 5);
        assert_eq!(&kb[0..2], &0x0003u16.to_le_bytes());

        let seq = build_rtsp_sequence("rtsp://192.168.1.25:48010/nvstream", 120, 75_000);
        assert_eq!(seq.len(), 5);
        assert!(seq[0].starts_with("OPTIONS rtsp://192.168.1.25:48010/nvstream"));
        assert!(seq[3].contains("X-Prism-FPS: 120"));

        let xml = "<root status_code=\"200\"><sessionUrl0>rtsp://192.168.1.25:48010/abc</sessionUrl0></root>";
        assert_eq!(
            parse_rtsp_session_url(xml).as_deref(),
            Some("rtsp://192.168.1.25:48010/abc")
        );

        let rtp = [0x80, 0xE0, 0x00, 0x2A, 0, 0, 0, 10, 0, 0, 0, 1, 0x00, 0x00, 0x00, 0x01];
        let parsed = parse_rtp_video_packet(&rtp).expect("valid RTP");
        assert_eq!(parsed.sequence, 42);
        assert_eq!(parsed.payload_type, 96);
        assert!(parsed.marker);
        assert_eq!(parsed.payload_offset, 12);
    }
}

pub async fn start_video_relay(listen_port: u16) -> Result<String, MoonlightError> {
    let (ws_url, tx) = crate::ws_relay::spawn_loopback_ws_relay()
        .await
        .map_err(|e| MoonlightError::Io(e.to_string()))?;
    let udp = tokio::net::UdpSocket::bind(format!("0.0.0.0:{listen_port}"))
        .await
        .map_err(|e| MoonlightError::Io(e.to_string()))?;

    tokio::spawn(async move {
        let mut buf = vec![0u8; 65536];
        let mut frame_buf = Vec::<u8>::with_capacity(262_144);
        while let Ok((n, _)) = udp.recv_from(&mut buf).await {
            if let Some(pkt) = parse_rtp_video_packet(&buf[..n]) {
                let payload = &buf[pkt.payload_offset..n];
                if !payload.starts_with(&[0, 0, 0, 1]) && !payload.starts_with(&[0, 0, 1]) {
                    frame_buf.extend_from_slice(&[0, 0, 0, 1]);
                }
                frame_buf.extend_from_slice(payload);
                if pkt.marker && !frame_buf.is_empty() {
                    let _ = tx.send(frame_buf.clone());
                    frame_buf.clear();
                }
            }
        }
    });

    Ok(ws_url)
}
