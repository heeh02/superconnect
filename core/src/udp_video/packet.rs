pub const HEADER_SIZE: usize = 14;
pub const WIRE_VERSION: u8 = 2;
pub const DEFAULT_PAYLOAD: usize = 1200;
pub const PROBE_SIZE: usize = 7;
pub const MAX_DATAGRAM_BYTES: usize = 65_535;
pub const MAX_INPUT_BYTES: usize = 16 * 1024 * 1024;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct PacketHeader {
    pub is_keyframe: bool,
    pub fragment_index: u16,
    pub fragment_count: u16,
    pub frame_seq: u32,
    pub gop_epoch: u32,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum PacketError {
    TooLarge,
}

pub fn packetize(
    prefix: &[u8],
    frame: &[u8],
    frame_seq: u32,
    gop_epoch: u32,
    is_keyframe: bool,
    max_payload: usize,
) -> Result<Vec<Vec<u8>>, PacketError> {
    let total = prefix
        .len()
        .checked_add(frame.len())
        .ok_or(PacketError::TooLarge)?;
    let cap = max_payload.max(1);
    let count = total.div_ceil(cap).max(1);
    if total > MAX_INPUT_BYTES
        || count > u16::MAX as usize
        || cap.min(total) > MAX_DATAGRAM_BYTES - HEADER_SIZE
    {
        return Err(PacketError::TooLarge);
    }
    let mut packets = Vec::with_capacity(count);
    for index in 0..count {
        let start = index * cap;
        let end = start.saturating_add(cap).min(total);
        let mut bytes = Vec::with_capacity(HEADER_SIZE + end - start);
        bytes.extend_from_slice(&[WIRE_VERSION, u8::from(is_keyframe)]);
        bytes.extend_from_slice(&(index as u16).to_le_bytes());
        bytes.extend_from_slice(&(count as u16).to_le_bytes());
        bytes.extend_from_slice(&frame_seq.to_le_bytes());
        bytes.extend_from_slice(&gop_epoch.to_le_bytes());
        if start < prefix.len() {
            bytes.extend_from_slice(&prefix[start..end.min(prefix.len())]);
        }
        if end > prefix.len() {
            bytes.extend_from_slice(
                &frame[start.max(prefix.len()) - prefix.len()..end - prefix.len()],
            );
        }
        packets.push(bytes);
    }
    Ok(packets)
}

pub fn parse_packet(bytes: &[u8]) -> Option<(PacketHeader, &[u8])> {
    if !(HEADER_SIZE..=MAX_DATAGRAM_BYTES).contains(&bytes.len()) || bytes[0] != WIRE_VERSION {
        return None;
    }
    let fragment_index = u16::from_le_bytes(bytes[2..4].try_into().ok()?);
    let fragment_count = u16::from_le_bytes(bytes[4..6].try_into().ok()?);
    if fragment_count == 0 || fragment_index >= fragment_count {
        return None;
    }
    Some((
        PacketHeader {
            is_keyframe: bytes[1] & 1 != 0,
            fragment_index,
            fragment_count,
            frame_seq: u32::from_le_bytes(bytes[6..10].try_into().ok()?),
            gop_epoch: u32::from_le_bytes(bytes[10..14].try_into().ok()?),
        },
        &bytes[HEADER_SIZE..],
    ))
}

pub fn encode_probe(token: u32) -> [u8; PROBE_SIZE] {
    let mut result = [b'S', b'P', 1, 0, 0, 0, 0];
    result[3..].copy_from_slice(&token.to_le_bytes());
    result
}

pub fn parse_probe(bytes: &[u8]) -> Option<u32> {
    if bytes.len() != PROBE_SIZE || bytes[..3] != [b'S', b'P', 1] {
        return None;
    }
    Some(u32::from_le_bytes(bytes[3..].try_into().ok()?))
}
