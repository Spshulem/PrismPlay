use crate::models::{GamepadInputState, KeyboardInputEvent, MouseInputEvent};

pub fn parse_handshake_protocol_version(data: &[u8]) -> Option<u16> {
    if data.len() < 2 {
        return None;
    }
    let first_word = u16::from_le_bytes([data[0], data[1]]);
    if first_word == 526 {
        if data.len() < 4 {
            return Some(2);
        }
        return Some(u16::from_le_bytes([data[2], data[3]]));
    }
    if data[0] == 0x0E {
        return Some(first_word);
    }
    None
}

pub fn encode_heartbeat() -> Vec<u8> {
    2u32.to_le_bytes().to_vec()
}

pub fn encode_haptics_enabled(enabled: bool, protocol_version: u16, timestamp_us: u64) -> Vec<u8> {
    let offset = if protocol_version >= 3 { 10 } else { 0 };
    let mut data = vec![0u8; offset + 6];
    if protocol_version >= 3 {
        write_single_event_header(&mut data, timestamp_us);
    }
    data[offset..offset + 4].copy_from_slice(&13u32.to_le_bytes());
    data[offset + 4..offset + 6].copy_from_slice(&(if enabled { 1u16 } else { 0u16 }).to_be_bytes());
    data
}

pub fn encode_gamepad(
    state: GamepadInputState,
    sequence: u16,
    protocol_version: u16,
    timestamp_us: u64,
) -> Vec<u8> {
    let payload_size: usize = 38;
    let offset = if protocol_version >= 3 { 16 } else { 0 };
    let mut data = vec![0u8; offset + payload_size];

    if protocol_version >= 3 {
        data[0] = 0x23;
        data[1..9].copy_from_slice(&timestamp_us.to_be_bytes());
        data[9] = 0x26;
        data[10] = state.controller_index;
        data[11..13].copy_from_slice(&sequence.to_be_bytes());
        data[13] = 0x21;
        data[14..16].copy_from_slice(&(payload_size as u16).to_be_bytes());
    }

    data[offset..offset + 4].copy_from_slice(&12u32.to_le_bytes());
    data[offset + 4..offset + 6].copy_from_slice(&26u16.to_le_bytes());
    let idx = (state.controller_index & 3) as u16;
    data[offset + 6..offset + 8].copy_from_slice(&idx.to_le_bytes());
    let bitmap: u16 = (1 << idx) | (1 << (idx + 8));
    data[offset + 8..offset + 10].copy_from_slice(&bitmap.to_le_bytes());
    data[offset + 10..offset + 12].copy_from_slice(&20u16.to_le_bytes());
    data[offset + 12..offset + 14].copy_from_slice(&state.buttons.to_le_bytes());
    data[offset + 14] = (state.left_trigger.clamp(0.0, 1.0) * 255.0) as u8;
    data[offset + 15] = (state.right_trigger.clamp(0.0, 1.0) * 255.0) as u8;
    data[offset + 16..offset + 18].copy_from_slice(&scale_axis(state.left_stick_x).to_le_bytes());
    data[offset + 18..offset + 20].copy_from_slice(&scale_axis(state.left_stick_y).to_le_bytes());
    data[offset + 20..offset + 22].copy_from_slice(&scale_axis(state.right_stick_x).to_le_bytes());
    data[offset + 22..offset + 24].copy_from_slice(&scale_axis(state.right_stick_y).to_le_bytes());
    data[offset + 26] = 0x55;
    data[offset + 30..offset + 38].copy_from_slice(&timestamp_us.to_le_bytes());
    data
}

pub fn encode_mouse_event(
    event: MouseInputEvent,
    protocol_version: u16,
    timestamp_us: u64,
) -> Vec<u8> {
    match event {
        MouseInputEvent::RelativeMove { dx, dy } => {
            let payload_size = 22usize;
            let offset = if protocol_version >= 3 { 12 } else { 0 };
            let mut data = vec![0u8; offset + payload_size];
            if protocol_version >= 3 {
                data[0] = 0x23;
                data[1..9].copy_from_slice(&timestamp_us.to_be_bytes());
                data[9] = 0x21;
                data[10..12].copy_from_slice(&(payload_size as u16).to_be_bytes());
            }
            data[offset..offset + 4].copy_from_slice(&7u32.to_le_bytes());
            data[offset + 4..offset + 6].copy_from_slice(&dx.to_be_bytes());
            data[offset + 6..offset + 8].copy_from_slice(&dy.to_be_bytes());
            data[offset + 14..offset + 22].copy_from_slice(&timestamp_us.to_be_bytes());
            data
        }
        MouseInputEvent::Button { index, is_down } => {
            let offset = if protocol_version >= 3 { 10 } else { 0 };
            let mut data = vec![0u8; offset + 18];
            if protocol_version >= 3 {
                write_single_event_header(&mut data, timestamp_us);
            }
            data[offset..offset + 4]
                .copy_from_slice(&(if is_down { 8u32 } else { 9u32 }).to_le_bytes());
            data[offset + 4] = index;
            data[offset + 10..offset + 18].copy_from_slice(&timestamp_us.to_be_bytes());
            data
        }
        MouseInputEvent::Wheel { delta_y } => {
            let offset = if protocol_version >= 3 { 10 } else { 0 };
            let mut data = vec![0u8; offset + 22];
            if protocol_version >= 3 {
                write_single_event_header(&mut data, timestamp_us);
            }
            data[offset..offset + 4].copy_from_slice(&10u32.to_le_bytes());
            data[offset + 6..offset + 8].copy_from_slice(&delta_y.to_be_bytes());
            data[offset + 14..offset + 22].copy_from_slice(&timestamp_us.to_be_bytes());
            data
        }
    }
}

pub fn windows_key_mapping(hid: u16) -> (u16, u16) {
    match hid {
        0x04..=0x1D => {
            let vk = 0x41 + (hid - 0x04);
            let scans: [u16; 26] = [
                0x1E, 0x30, 0x2E, 0x20, 0x12, 0x21, 0x22, 0x23, 0x17, 0x24, 0x25, 0x26, 0x32,
                0x31, 0x18, 0x19, 0x10, 0x13, 0x1F, 0x14, 0x16, 0x2F, 0x11, 0x2D, 0x15, 0x2C,
            ];
            (vk, scans[(hid - 0x04) as usize])
        }
        0x1E..=0x26 => (0x31 + (hid - 0x1E), 0x02 + (hid - 0x1E)),
        0x27 => (0x30, 0x0B),
        0x28 => (0x0D, 0x1C),
        0x29 => (0x1B, 0x01),
        0x2A => (0x08, 0x0E),
        0x2B => (0x09, 0x0F),
        0x2C => (0x20, 0x39),
        0x2D => (0xBD, 0x0C),
        0x2E => (0xBB, 0x0D),
        0x2F => (0xDB, 0x1A),
        0x30 => (0xDD, 0x1B),
        0x31 => (0xDC, 0x2B),
        0x33 => (0xBA, 0x27),
        0x34 => (0xDE, 0x28),
        0x35 => (0xC0, 0x29),
        0x36 => (0xBC, 0x33),
        0x37 => (0xBE, 0x34),
        0x38 => (0xBF, 0x35),
        0x39 => (0x14, 0x3A),
        0x3A..=0x43 => (0x70 + (hid - 0x3A), 0x3B + (hid - 0x3A)),
        0x44 => (0x7A, 0x57),
        0x45 => (0x7B, 0x58),
        0x49 => (0x2D, 0x52),
        0x4A => (0x24, 0x47),
        0x4B => (0x21, 0x49),
        0x4C => (0x2E, 0x53),
        0x4D => (0x23, 0x4F),
        0x4E => (0x22, 0x51),
        0x4F => (0x27, 0x4D),
        0x50 => (0x25, 0x4B),
        0x51 => (0x28, 0x50),
        0x52 => (0x26, 0x48),
        0xE0 => (0xA2, 0x1D),
        0xE1 => (0xA0, 0x2A),
        0xE2 => (0xA4, 0x38),
        0xE3 => (0x5B, 0x5B),
        0xE4 => (0xA3, 0x1D),
        0xE5 => (0xA1, 0x36),
        0xE6 => (0xA5, 0x38),
        0xE7 => (0x5C, 0x5C),
        _ => (hid, hid),
    }
}

pub fn encode_keyboard_event(
    event: KeyboardInputEvent,
    protocol_version: u16,
    timestamp_us: u64,
) -> Vec<u8> {
    let offset = if protocol_version >= 3 { 10 } else { 0 };
    let mut data = vec![0u8; offset + 18];
    if protocol_version >= 3 {
        write_single_event_header(&mut data, timestamp_us);
    }
    let (vk, scancode) = windows_key_mapping(event.key_code);
    data[offset..offset + 4]
        .copy_from_slice(&(if event.is_down { 3u32 } else { 4u32 }).to_le_bytes());
    data[offset + 4..offset + 6].copy_from_slice(&vk.to_be_bytes());
    data[offset + 6..offset + 8].copy_from_slice(&event.modifiers.to_be_bytes());
    data[offset + 8..offset + 10].copy_from_slice(&scancode.to_be_bytes());
    data[offset + 10..offset + 18].copy_from_slice(&timestamp_us.to_be_bytes());
    data
}

pub fn hid_mapping_for_char(ch: char) -> Option<(u16, u16)> {
    match ch {
        'a'..='z' => Some((4 + (ch as u16 - b'a' as u16), 0)),
        'A'..='Z' => Some((4 + (ch as u16 - b'A' as u16), 1)),
        '1'..='9' => Some((30 + (ch as u16 - b'1' as u16), 0)),
        '0' => Some((39, 0)),
        '\n' | '\r' => Some((40, 0)),
        '\t' => Some((43, 0)),
        ' ' => Some((44, 0)),
        '-' => Some((45, 0)),
        '_' => Some((45, 1)),
        '=' => Some((46, 0)),
        '+' => Some((46, 1)),
        '[' => Some((47, 0)),
        '{' => Some((47, 1)),
        ']' => Some((48, 0)),
        '}' => Some((48, 1)),
        '\\' => Some((49, 0)),
        '|' => Some((49, 1)),
        ';' => Some((51, 0)),
        ':' => Some((51, 1)),
        '\'' => Some((52, 0)),
        '"' => Some((52, 1)),
        '`' => Some((53, 0)),
        '~' => Some((53, 1)),
        ',' => Some((54, 0)),
        '<' => Some((54, 1)),
        '.' => Some((55, 0)),
        '>' => Some((55, 1)),
        '/' => Some((56, 0)),
        '?' => Some((56, 1)),
        '!' => Some((30, 1)),
        '@' => Some((31, 1)),
        '#' => Some((32, 1)),
        '$' => Some((33, 1)),
        '%' => Some((34, 1)),
        '^' => Some((35, 1)),
        '&' => Some((36, 1)),
        '*' => Some((37, 1)),
        '(' => Some((38, 1)),
        ')' => Some((39, 1)),
        _ => None,
    }
}

pub fn encode_text_to_key_events(
    text: &str,
    press_enter_before: bool,
    press_enter_after: bool,
    protocol_version: u16,
    start_ts_us: u64,
) -> Vec<Vec<u8>> {
    let mut seq: Vec<(u16, u16)> = Vec::new();
    if press_enter_before {
        seq.push((0x28, 0));
    }
    for ch in text.chars() {
        if let Some(pair) = hid_mapping_for_char(ch) {
            seq.push(pair);
        }
    }
    if press_enter_after {
        seq.push((0x28, 0));
    }
    let mut packets = Vec::with_capacity(seq.len() * 2);
    for (idx, (hid, mods)) in seq.into_iter().enumerate() {
        let t_down = start_ts_us + (idx as u64) * 32_000;
        let t_up = t_down + 16_000;
        packets.push(encode_keyboard_event(
            KeyboardInputEvent { key_code: hid, is_down: true, modifiers: mods },
            protocol_version,
            t_down,
        ));
        packets.push(encode_keyboard_event(
            KeyboardInputEvent { key_code: hid, is_down: false, modifiers: mods },
            protocol_version,
            t_up,
        ));
    }
    packets
}

fn write_single_event_header(data: &mut [u8], timestamp_us: u64) {
    data[0] = 0x22;
    data[1..9].copy_from_slice(&timestamp_us.to_be_bytes());
    data[9] = 0x21;
}

fn scale_axis(v: f32) -> i16 {
    (v.clamp(-1.0, 1.0) * 32767.0) as i16
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn gamepad_v2_is_38_bytes_and_v3_is_54_bytes() {
        let state = GamepadInputState {
            controller_index: 0,
            buttons: 0x1000,
            left_trigger: 1.0,
            right_trigger: 0.5,
            left_stick_x: 0.5,
            left_stick_y: -0.5,
            right_stick_x: 0.0,
            right_stick_y: 1.0,
        };
        let pkt_v2 = encode_gamepad(state, 1, 2, 123_456);
        assert_eq!(pkt_v2.len(), 38);
        assert_eq!(u32::from_le_bytes(pkt_v2[0..4].try_into().unwrap()), 12);
        assert_eq!(pkt_v2[14], 255);
        assert_eq!(pkt_v2[26], 0x55);

        let pkt_v3 = encode_gamepad(state, 42, 3, 987_654);
        assert_eq!(pkt_v3.len(), 54);
        assert_eq!(pkt_v3[0], 0x23);
        assert_eq!(pkt_v3[9], 0x26);
        assert_eq!(pkt_v3[13], 0x21);
        assert_eq!(u16::from_be_bytes([pkt_v3[14], pkt_v3[15]]), 38);
    }

    #[test]
    fn handshake_parses_v2_and_v3() {
        assert_eq!(parse_handshake_protocol_version(&[0x0e, 0x02, 0x03, 0x00]), Some(3));
        assert_eq!(parse_handshake_protocol_version(&[0x0e, 0x02]), Some(2));
        assert_eq!(parse_handshake_protocol_version(&[0x01]), None);
    }

    #[test]
    fn mouse_keyboard_and_text_dictation_sequence_encode_cleanly() {
        let mv = encode_mouse_event(MouseInputEvent::RelativeMove { dx: 12, dy: -6 }, 3, 1_000);
        assert_eq!(mv.len(), 34);
        assert_eq!(mv[0], 0x23);

        let btn = encode_mouse_event(MouseInputEvent::Button { index: 1, is_down: true }, 2, 1_000);
        assert_eq!(btn.len(), 18);
        assert_eq!(btn[4], 1);

        let (vk, scan) = windows_key_mapping(0x04);
        assert_eq!((vk, scan), (0x41, 0x1E));
        let kb = encode_keyboard_event(
            KeyboardInputEvent { key_code: 0x04, is_down: true, modifiers: 0 },
            2,
            2_000,
        );
        assert_eq!(kb.len(), 18);
        assert_eq!(u16::from_be_bytes([kb[4], kb[5]]), 0x41);
        assert_eq!(u16::from_be_bytes([kb[8], kb[9]]), 0x1E);

        let pkts = encode_text_to_key_events("/p hi", true, true, 3, 10_000);
        assert_eq!(pkts.len(), 14);
    }
}
