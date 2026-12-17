use crate::models::GamepadInputState;
use serde::{Deserialize, Serialize};
use thiserror::Error;
use tokio::net::UdpSocket;
use tokio::time::{timeout, Duration};

#[derive(Debug, Error)]
pub enum PlayStationError {
    #[error("PlayStation transport error: {0}")]
    Transport(String),
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PsTakionAvHeader {
    pub is_video: bool,
    pub packet_index: u16,
    pub frame_index: u16,
    pub unit_index: usize,
    pub units_total: usize,
    pub fec_units: usize,
    pub source_units: usize,
    pub codec: u8,
    pub is_haptics: bool,
    pub payload_offset: usize,
}

impl PsTakionAvHeader {
    pub fn parse(datagram: &[u8]) -> Option<Self> {
        if datagram.len() < 0x14 {
            return None;
        }
        let pkt_type = datagram[0] & 0x0F;
        if pkt_type != 0x02 && pkt_type != 0x03 {
            return None;
        }
        let is_video = pkt_type == 0x02;
        let has_nalu_info = (datagram[0] & 0x10) != 0;
        let units = u32::from_be_bytes([datagram[5], datagram[6], datagram[7], datagram[8]]);

        let (unit_index, total, fec, source, is_haptics, payload_offset) = if is_video {
            let ui = ((units >> 21) & 0x7FF) as usize;
            let tot = (((units >> 10) & 0x7FF) as usize) + 1;
            let f = (units & 0x3FF) as usize;
            if datagram.len() <= 0x14 {
                return None;
            }
            let off = 0x15 + if has_nalu_info { 3 } else { 0 };
            (ui, tot, f, tot.saturating_sub(f), false, off)
        } else {
            let ui = ((units >> 24) & 0xFF) as usize;
            let tot = (((units >> 16) & 0xFF) as usize) + 1;
            let f = ((units >> 4) & 0x0F) as usize;
            let s = (units & 0x0F) as usize;
            let haptics_offset = 0x13 + if has_nalu_info { 3 } else { 0 };
            if datagram.len() <= haptics_offset {
                return None;
            }
            (ui, tot, f, s, datagram[haptics_offset] == 0x02, haptics_offset + 1)
        };

        if payload_offset > datagram.len() || source == 0 {
            return None;
        }

        Some(Self {
            is_video,
            packet_index: u16::from_be_bytes([datagram[1], datagram[2]]),
            frame_index: u16::from_be_bytes([datagram[3], datagram[4]]),
            unit_index,
            units_total: total,
            fec_units: fec,
            source_units: source,
            codec: datagram[9],
            is_haptics,
            payload_offset,
        })
    }
}

const fn build_gf_tables() -> ([u8; 512], [u8; 256]) {
    let mut exp = [0u8; 512];
    let mut log = [0u8; 256];
    let mut x: usize = 1;
    let mut i = 0;
    while i < 255 {
        exp[i] = x as u8;
        log[x] = i as u8;
        x <<= 1;
        if x >= 256 {
            x ^= 0x11D;
        }
        i += 1;
    }
    let mut j = 255;
    while j < 512 {
        exp[j] = exp[j - 255];
        j += 1;
    }
    (exp, log)
}

const GF_TABLES: ([u8; 512], [u8; 256]) = build_gf_tables();

pub struct PsGf256;

impl PsGf256 {
    pub fn multiply(a: u8, b: u8) -> u8 {
        if a == 0 || b == 0 {
            return 0;
        }
        let (exp, log) = (&GF_TABLES.0, &GF_TABLES.1);
        exp[log[a as usize] as usize + log[b as usize] as usize]
    }

    pub fn inverse(a: u8) -> u8 {
        assert_ne!(a, 0, "GF256 zero inverse");
        let (exp, log) = (&GF_TABLES.0, &GF_TABLES.1);
        exp[255 - log[a as usize] as usize]
    }

    pub fn multiply_add(dest: &mut [u8], src: &[u8], factor: u8) {
        if factor == 0 {
            return;
        }
        let (exp, log) = (&GF_TABLES.0, &GF_TABLES.1);
        let lf = log[factor as usize] as usize;
        for (d, &s) in dest.iter_mut().zip(src.iter()) {
            if s != 0 {
                *d ^= exp[log[s as usize] as usize + lf];
            }
        }
    }
}

pub struct PsCauchyFec;

impl PsCauchyFec {
    pub fn coefficient(row: usize, col: usize, coding_units: usize) -> u8 {
        PsGf256::inverse((row ^ (coding_units + col)) as u8)
    }

    pub fn encode(units: &mut [Vec<u8>], source_count: usize, coding_count: usize) {
        let (sources, codings) = units.split_at_mut(source_count);
        for (i, dst) in codings.iter_mut().enumerate().take(coding_count) {
            dst.fill(0);
            for (j, src) in sources.iter().enumerate() {
                PsGf256::multiply_add(dst, src, Self::coefficient(i, j, coding_count));
            }
        }
    }

    pub fn decode(
        units: &mut [Vec<u8>],
        present: &[bool],
        source_count: usize,
        coding_count: usize,
    ) -> bool {
        if (0..source_count).all(|idx| present[idx]) {
            return true;
        }
        let available: Vec<usize> = (0..(source_count + coding_count))
            .filter(|&i| present[i])
            .collect();
        if available.len() < source_count {
            return false;
        }
        let chosen = &available[..source_count];
        let mut matrix = vec![vec![0u8; source_count]; source_count];
        for (row, &unit) in chosen.iter().enumerate() {
            for col in 0..source_count {
                matrix[row][col] = if unit < source_count {
                    u8::from(unit == col)
                } else {
                    Self::coefficient(unit - source_count, col, coding_count)
                };
            }
        }
        let unit_len = units.first().map(|u| u.len()).unwrap_or(0);
        let mut rhs: Vec<Vec<u8>> = chosen.iter().map(|&u| units[u].clone()).collect();

        for col in 0..source_count {
            let Some(pivot_row) = (col..source_count).find(|&r| matrix[r][col] != 0) else {
                return false;
            };
            if pivot_row != col {
                matrix.swap(pivot_row, col);
                rhs.swap(pivot_row, col);
            }
            let inv = PsGf256::inverse(matrix[col][col]);
            if inv != 1 {
                for cell in &mut matrix[col] {
                    *cell = PsGf256::multiply(*cell, inv);
                }
                for byte in &mut rhs[col] {
                    *byte = PsGf256::multiply(*byte, inv);
                }
            }
            let pivot_mat = matrix[col].clone();
            let pivot_rhs = rhs[col].clone();
            for r in 0..source_count {
                if r == col {
                    continue;
                }
                let factor = matrix[r][col];
                if factor != 0 {
                    PsGf256::multiply_add(&mut matrix[r], &pivot_mat, factor);
                    PsGf256::multiply_add(&mut rhs[r], &pivot_rhs, factor);
                }
            }
        }

        for (i, dst) in units.iter_mut().enumerate().take(source_count) {
            if !present[i] && rhs[i].len() == unit_len {
                std::mem::swap(dst, &mut rhs[i]);
            }
        }
        true
    }
}

pub fn encode_dualsense_input(state: GamepadInputState, sequence: u16) -> Vec<u8> {
    let mut pkt = Vec::with_capacity(28);
    pkt.extend_from_slice(&[0x00, 0x07]); // Takion feedback packet magic
    pkt.extend_from_slice(&sequence.to_le_bytes());
    pkt.push(state.controller_index);
    pkt.extend_from_slice(&state.buttons.to_le_bytes());
    pkt.push((state.left_trigger.clamp(0.0, 1.0) * 255.0) as u8);
    pkt.push((state.right_trigger.clamp(0.0, 1.0) * 255.0) as u8);
    let lx = ((state.left_stick_x.clamp(-1.0, 1.0) * 127.0) + 128.0) as u8;
    let ly = ((state.left_stick_y.clamp(-1.0, 1.0) * 127.0) + 128.0) as u8;
    let rx = ((state.right_stick_x.clamp(-1.0, 1.0) * 127.0) + 128.0) as u8;
    let ry = ((state.right_stick_y.clamp(-1.0, 1.0) * 127.0) + 128.0) as u8;
    pkt.extend_from_slice(&[lx, ly, rx, ry]);
    pkt.resize(28, 0);
    pkt
}

pub fn decode_rumble_feedback(payload: &[u8]) -> Option<(u8, u8)> {
    if payload.len() >= 4 && payload[0] == 0x07 {
        Some((payload[2], payload[3]))
    } else {
        None
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PsProbeResult {
    pub reachable: bool,
    pub latency_ms: u64,
    pub address: String,
    pub port: u16,
}

pub async fn probe_console_session(address: &str, port: u16) -> Result<PsProbeResult, PlayStationError> {
    let sock = UdpSocket::bind("0.0.0.0:0")
        .await
        .map_err(|e| PlayStationError::Transport(e.to_string()))?;
    let probe = crate::network::build_ps_discovery_probe(port != 987);
    let start = std::time::Instant::now();
    let target = format!("{address}:{port}");
    sock.send_to(&probe, &target)
        .await
        .map_err(|e| PlayStationError::Transport(e.to_string()))?;

    let mut buf = [0u8; 1024];
    let reachable = timeout(Duration::from_millis(800), sock.recv_from(&mut buf))
        .await
        .is_ok();
    let latency_ms = start.elapsed().as_millis() as u64;
    Ok(PsProbeResult {
        reachable,
        latency_ms,
        address: address.to_string(),
        port,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn dualsense_codec_and_cauchy_fec_recover_missing_unit() {
        let state = GamepadInputState {
            controller_index: 0,
            buttons: 0x1000,
            left_trigger: 1.0,
            right_trigger: 0.25,
            left_stick_x: 0.0,
            left_stick_y: 0.0,
            right_stick_x: 0.0,
            right_stick_y: 0.0,
        };
        let encoded = encode_dualsense_input(state, 9);
        assert_eq!(encoded.len(), 28);
        assert_eq!(encoded[7], 255);
        assert_eq!(decode_rumble_feedback(&[0x07, 0x01, 180, 95]), Some((180, 95)));

        let mut units = vec![
            vec![1, 2, 3, 4],
            vec![5, 6, 7, 8],
            vec![0; 4],
            vec![0; 4],
        ];
        let original0 = units[0].clone();
        PsCauchyFec::encode(&mut units, 2, 2);
        units[0].fill(0);
        let recovered = PsCauchyFec::decode(&mut units, &[false, true, true, true], 2, 2);
        assert!(recovered);
        assert_eq!(units[0], original0);

        let av = [
            0x02, 0x00, 0x05, 0x00, 0x0A, 0x00, 0x00, 0x04, 0x01, 0x04, 0, 0, 0, 0, 0, 0, 0, 0, 0,
            0, 0x00, 0xAA,
        ];
        let parsed = PsTakionAvHeader::parse(&av).expect("valid video header");
        assert!(parsed.is_video);
        assert_eq!(parsed.frame_index, 10);
        assert_eq!(parsed.units_total, 2);
        assert_eq!(parsed.fec_units, 1);
    }
}

pub async fn start_video_relay(listen_port: u16) -> Result<String, PlayStationError> {
    let (ws_url, relay) = crate::ws_relay::spawn_loopback_ws_relay()
        .await
        .map_err(|e| PlayStationError::Transport(e.to_string()))?;
    let udp = UdpSocket::bind(format!("0.0.0.0:{listen_port}"))
        .await
        .map_err(|e| PlayStationError::Transport(e.to_string()))?;

    tokio::spawn(async move {
        let mut buf = vec![0u8; 65536];
        let mut cur_frame = 0u16;
        let mut frame_buf = Vec::<u8>::with_capacity(262_144);
        while let Ok((n, _)) = udp.recv_from(&mut buf).await {
            if let Some(hdr) = PsTakionAvHeader::parse(&buf[..n]) {
                if hdr.is_video {
                    if hdr.frame_index != cur_frame && !frame_buf.is_empty() {
                        relay.send_frame(&frame_buf);
                        frame_buf.clear();
                    }
                    cur_frame = hdr.frame_index;
                    if hdr.unit_index < hdr.source_units && hdr.payload_offset < n {
                        let slice = &buf[hdr.payload_offset..n];
                        if !slice.starts_with(&[0, 0, 0, 1]) && !slice.starts_with(&[0, 0, 1]) {
                            frame_buf.extend_from_slice(&[0, 0, 0, 1]);
                        }
                        frame_buf.extend_from_slice(slice);
                    }
                }
            }
        }
    });

    Ok(ws_url)
}
