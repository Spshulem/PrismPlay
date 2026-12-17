use std::collections::HashSet;

use crate::models::StreamVideoCodec;

pub fn normalize_remote_offer(sdp: &str) -> String {
    let sep = if sdp.contains("\r\n") { "\r\n" } else { "\n" };
    let h265_safe = rewrite_h265_safety(sdp);

    h265_safe
        .split(sep)
        .map(|line| {
            if !line.starts_with("a=fmtp:") {
                return line.to_string();
            }
            let mut out = line.to_string();

            // Clamp H.264 profile-level-id level byte > 0x34 (level 5.2) to 34
            if let Some(idx) = out.find("profile-level-id=") {
                let start = idx + "profile-level-id=".len();
                if out.len() >= start + 6 {
                    let slice = &out[start..start + 6];
                    if slice.chars().all(|c| c.is_ascii_hexdigit()) {
                        if let Ok(lvl) = u8::from_str_radix(&slice[4..6], 16) {
                            if lvl > 0x34 {
                                let replacement = format!("profile-level-id={}34", &slice[0..4]);
                                out.replace_range(idx..start + 6, &replacement);
                            }
                        }
                    }
                }
            }

            // Clamp AV1 level-idx > 16 to 16
            if let Some(idx) = out.find("level-idx=") {
                let start = idx + "level-idx=".len();
                let digits_len = out[start..]
                    .chars()
                    .take_while(|c| c.is_ascii_digit())
                    .count();
                if digits_len > 0 {
                    if let Ok(lvl) = out[start..start + digits_len].parse::<u32>() {
                        if lvl > 16 {
                            out.replace_range(idx..start + digits_len, "level-idx=16");
                        }
                    }
                }
            }

            out
        })
        .collect::<Vec<_>>()
        .join(sep)
}

pub fn rewrite_h265_safety(sdp: &str) -> String {
    let sep = if sdp.contains("\r\n") { "\r\n" } else { "\n" };
    sdp.split(sep)
        .map(|line| {
            if !line.starts_with("a=fmtp:") {
                return line.to_string();
            }
            let mut out = line
                .replace("tier-flag=1", "tier-flag=0")
                .replace("TIER-FLAG=1", "tier-flag=0");
            if out.contains("profile-id=2") {
                if let Some(idx) = out.find("level-id=") {
                    let start = idx + "level-id=".len();
                    let digits_len = out[start..]
                        .chars()
                        .take_while(|c| c.is_ascii_digit())
                        .count();
                    if digits_len > 0 {
                        if let Ok(lvl) = out[start..start + digits_len].parse::<u32>() {
                            if lvl > 153 {
                                out.replace_range(idx..start + digits_len, "level-id=153");
                            }
                        }
                    }
                }
            }
            out
        })
        .collect::<Vec<_>>()
        .join(sep)
}

fn attribute_line_pt(line: &str) -> Option<&str> {
    for prefix in ["a=rtpmap:", "a=fmtp:", "a=rtcp-fb:"] {
        if let Some(rest) = line.strip_prefix(prefix) {
            return rest.split_whitespace().next();
        }
    }
    None
}

pub fn prefer_codec(sdp: &str, codec: StreamVideoCodec, prefer_ten_bit: bool) -> String {
    let target_name = match codec {
        StreamVideoCodec::H264 => "h264",
        StreamVideoCodec::Auto | StreamVideoCodec::HevcMain10 => "h265",
        StreamVideoCodec::Av1 => "av1",
    };
    let sep = if sdp.contains("\r\n") { "\r\n" } else { "\n" };
    let lines: Vec<&str> = sdp.split(sep).collect();

    let mut allowed_pts: HashSet<String> = HashSet::new();
    let mut in_video = false;
    for line in &lines {
        if line.starts_with("m=video") {
            in_video = true;
            continue;
        }
        if line.starts_with("m=") {
            in_video = false;
            continue;
        }
        if !in_video || !line.starts_with("a=rtpmap:") {
            continue;
        }
        let mut parts = line.trim_start_matches("a=rtpmap:").split_whitespace();
        let (Some(pt), Some(codec_spec)) = (parts.next(), parts.next()) else {
            continue;
        };
        let name = codec_spec.split('/').next().unwrap_or("").to_lowercase();
        if name == target_name || (target_name == "h265" && name == "hevc") {
            allowed_pts.insert(pt.to_string());
        }
    }

    if allowed_pts.is_empty() {
        return match codec {
            StreamVideoCodec::Auto => prefer_codec(sdp, StreamVideoCodec::Av1, false),
            StreamVideoCodec::H264 => sdp.to_string(),
            _ => prefer_codec(sdp, StreamVideoCodec::H264, false),
        };
    }

    in_video = false;
    for line in &lines {
        if line.starts_with("m=video") {
            in_video = true;
            continue;
        }
        if line.starts_with("m=") {
            in_video = false;
            continue;
        }
        if !in_video || !line.starts_with("a=fmtp:") {
            continue;
        }
        let mut parts = line.trim_start_matches("a=fmtp:").split_whitespace();
        let Some(rtx_pt) = parts.next() else { continue };
        let params: Vec<&str> = parts.collect();
        let joined = params.join(" ");
        if let Some(apt_idx) = joined.find("apt=") {
            let apt = joined[apt_idx + 4..]
                .split([';', ' '])
                .next()
                .unwrap_or("");
            if allowed_pts.contains(apt) {
                allowed_pts.insert(rtx_pt.to_string());
            }
        }
    }

    let preferred_profile = if prefer_ten_bit {
        "profile-id=2"
    } else {
        "profile-id=1"
    };
    let mut h265_preferred: HashSet<String> = HashSet::new();
    if target_name == "h265" {
        for pt in &allowed_pts {
            let prefix = format!("a=fmtp:{pt} ");
            if lines
                .iter()
                .any(|l| l.starts_with(&prefix) && l.contains(preferred_profile))
            {
                h265_preferred.insert(pt.clone());
            }
        }
    }

    let mut result: Vec<String> = Vec::new();
    in_video = false;
    for line in &lines {
        if line.starts_with("m=video") {
            in_video = true;
            let parts: Vec<&str> = line.split(' ').collect();
            if parts.len() > 3 && parts[1] != "0" {
                let header = &parts[..3];
                let offered = &parts[3..];
                let mut ordered: Vec<&str> = if target_name == "h265" {
                    offered
                        .iter()
                        .copied()
                        .filter(|pt| h265_preferred.contains(*pt))
                        .chain(
                            offered
                                .iter()
                                .copied()
                                .filter(|pt| allowed_pts.contains(*pt) && !h265_preferred.contains(*pt)),
                        )
                        .collect()
                } else {
                    offered
                        .iter()
                        .copied()
                        .filter(|pt| allowed_pts.contains(*pt))
                        .collect()
                };
                if !ordered.is_empty() {
                    let mut out_parts = header.to_vec();
                    out_parts.append(&mut ordered);
                    result.push(out_parts.join(" "));
                    continue;
                }
            }
            result.push((*line).to_string());
            continue;
        }
        if line.starts_with("m=") {
            in_video = false;
        }
        if in_video {
            if let Some(pt) = attribute_line_pt(line) {
                if !allowed_pts.contains(pt) {
                    continue;
                }
            }
        }
        result.push((*line).to_string());
    }
    result.join(sep)
}

pub fn inject_bitrate_kbps(sdp: &str, video_kbps: u32) -> String {
    let audio_kbps = 256u32;
    let sep = if sdp.contains("\r\n") { "\r\n" } else { "\n" };
    let mut result: Vec<String> = Vec::new();
    let mut pending_bw: Option<String> = None;
    let mut has_bw = false;
    let mut injected = false;

    let flush = |result: &mut Vec<String>,
                 pending_bw: &Option<String>,
                 has_bw: bool,
                 injected: &mut bool| {
        if let Some(bw) = pending_bw {
            if !has_bw && !*injected {
                result.push(bw.clone());
                *injected = true;
            }
        }
    };

    for line in sdp.split(sep) {
        if line.starts_with("m=") {
            flush(&mut result, &pending_bw, has_bw, &mut injected);
            let is_rejected = line.split(' ').nth(1) == Some("0");
            if !is_rejected && line.starts_with("m=video") {
                pending_bw = Some(format!("b=AS:{video_kbps}"));
            } else if !is_rejected && line.starts_with("m=audio") {
                pending_bw = Some(format!("b=AS:{audio_kbps}"));
            } else {
                pending_bw = None;
            }
            has_bw = false;
            injected = false;
            result.push(line.to_string());
            continue;
        }

        if pending_bw.is_some() {
            if line.starts_with("b=") {
                has_bw = true;
                injected = true;
                result.push(line.to_string());
                continue;
            }
            if line.starts_with("c=") {
                result.push(line.to_string());
                flush(&mut result, &pending_bw, has_bw, &mut injected);
                continue;
            }
            if line.starts_with("a=") || line.starts_with("k=") {
                flush(&mut result, &pending_bw, has_bw, &mut injected);
            }
        }

        if line.starts_with("a=fmtp:") && line.contains("minptime=") && !line.contains("stereo=1") {
            result.push(format!("{line};stereo=1"));
            continue;
        }
        result.push(line.to_string());
    }
    flush(&mut result, &pending_bw, has_bw, &mut injected);
    result.join(sep)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn prefers_hevc_main10_places_b_as_after_c_and_normalizes_levels() {
        let sdp = [
            "v=0",
            "m=video 9 UDP/TLS/RTP/SAVPF 96 98 100",
            "c=IN IP4 0.0.0.0",
            "a=rtpmap:96 H264/90000",
            "a=fmtp:96 profile-level-id=42e03c",
            "a=rtpmap:98 H265/90000",
            "a=fmtp:98 profile-id=1;tier-flag=1;level-id=180",
            "a=rtpmap:100 H265/90000",
            "a=fmtp:100 profile-id=2;tier-flag=1;level-id=180",
        ]
        .join("\r\n");

        let normalized = normalize_remote_offer(&sdp);
        assert!(normalized.contains("profile-level-id=42e034"));
        assert!(normalized.contains("tier-flag=0"));
        assert!(normalized.contains("profile-id=2;tier-flag=0;level-id=153"));

        let preferred = prefer_codec(&normalized, StreamVideoCodec::HevcMain10, true);
        let with_bw = inject_bitrate_kbps(&preferred, 75_000);
        let lines: Vec<&str> = with_bw.split("\r\n").collect();
        assert_eq!(lines[1], "m=video 9 UDP/TLS/RTP/SAVPF 100 98");
        assert_eq!(lines[2], "c=IN IP4 0.0.0.0");
        assert_eq!(lines[3], "b=AS:75000");
    }
}
