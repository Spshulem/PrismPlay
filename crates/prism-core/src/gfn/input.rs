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
    data[offset..offset + 4]
        .copy_from_slice(&(if event.is_down { 3u32 } else { 4u32 }).to_le_bytes());
    data[offset + 4..offset + 6].copy_from_slice(&event.key_code.to_be_bytes());
    data[offset + 6..offset + 8].copy_from_slice(&event.modifiers.to_be_bytes());
    data[offset + 10..offset + 18].copy_from_slice(&timestamp_us.to_be_bytes());
    data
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
}
