use std::collections::{BTreeMap, VecDeque};

use super::parse_packet;

const MAX_FRAGMENTS: u16 = 4096;
const MAX_FRAME_BYTES: usize = 8 * 1024 * 1024;
const MAX_PENDING_FRAMES: usize = 4;
const MAX_EARLY_EPOCHS: usize = 4;
const MAX_EARLY_PER_EPOCH: usize = 96;
const MAX_EARLY_PACKETS: usize = 256;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Frame {
    pub bytes: Vec<u8>,
    pub is_keyframe: bool,
}

#[derive(Debug, PartialEq, Eq)]
pub enum ReassemblyOutput {
    Incomplete,
    Frame(Frame),
    Stale,
    Malformed,
}

struct Assembly {
    fragment_count: u16,
    is_keyframe: bool,
    fragments: BTreeMap<u16, Vec<u8>>,
    payload_bytes: usize,
}

/// Two-frame reorder window. A reliable IDR must activate each epoch before dependent frames
/// are released. Complete bytes are still encrypted records; this is not authentication.
#[derive(Default)]
pub struct Reassembler {
    needs_keyframe: bool,
    base_seq: Option<u32>,
    assemblies: BTreeMap<u32, Assembly>,
    ready_frames: VecDeque<Frame>,
    active_epoch: Option<u32>,
    pending_epoch: Option<u32>,
    pending_frames: Vec<Frame>,
    early_packets: BTreeMap<u32, Vec<Vec<u8>>>,
    early_order: VecDeque<u32>,
    early_count: usize,
}

impl Reassembler {
    pub fn needs_keyframe(&self) -> bool {
        self.needs_keyframe
    }
    pub fn should_request_keyframe(&self) -> bool {
        self.needs_keyframe && self.pending_epoch.is_none()
    }
    pub fn has_pending_epoch(&self) -> bool {
        self.pending_epoch.is_some()
    }

    pub fn prepare_epoch(&mut self, epoch: u32, first_sequence: Option<u32>) {
        let packets = self.early_packets.remove(&epoch).unwrap_or_default();
        self.early_order.retain(|value| *value != epoch);
        self.early_count -= packets.len();
        self.pending_epoch = Some(epoch);
        self.active_epoch = None;
        self.clear_assembly();
        self.base_seq = first_sequence;
        self.pending_frames.clear();
        self.needs_keyframe = false;
        for packet in packets {
            let _ = self.ingest(&packet);
        }
    }

    pub fn activate_pending_epoch(&mut self) -> Option<Vec<Frame>> {
        self.active_epoch = Some(self.pending_epoch.take()?);
        if self.needs_keyframe {
            self.pending_frames.clear();
            self.clear_assembly();
            return Some(Vec::new());
        }
        Some(std::mem::take(&mut self.pending_frames))
    }

    pub fn reset(&mut self) {
        *self = Self::default();
    }

    /// Take any additional contiguous frames completed by the last ingest. A native receiver
    /// drains these before waiting for another datagram, avoiding a one-frame delivery delay.
    pub fn drain_ready_frames(&mut self) -> impl Iterator<Item = Frame> + '_ {
        self.ready_frames.drain(..)
    }

    pub fn ingest(&mut self, packet: &[u8]) -> ReassemblyOutput {
        let Some((header, payload)) = parse_packet(packet) else {
            return ReassemblyOutput::Malformed;
        };
        if header.fragment_count > MAX_FRAGMENTS {
            return ReassemblyOutput::Malformed;
        }
        if self.pending_epoch.or(self.active_epoch) != Some(header.gop_epoch) {
            self.remember_early(packet, header.gop_epoch);
            return ReassemblyOutput::Stale;
        }
        if self.pending_epoch.is_some() && self.needs_keyframe {
            return ReassemblyOutput::Stale;
        }
        let base = *self.base_seq.get_or_insert(header.frame_seq);
        let distance = header.frame_seq.wrapping_sub(base);
        if distance >= 0x8000_0000 {
            return ReassemblyOutput::Stale;
        }
        if distance > 1 {
            self.mark_loss();
            self.clear_assembly();
            self.base_seq = Some(header.frame_seq);
        }
        if self.needs_keyframe && self.pending_epoch.is_none() && !header.is_keyframe {
            return ReassemblyOutput::Stale;
        }

        let assembly = self
            .assemblies
            .entry(header.frame_seq)
            .or_insert_with(|| Assembly {
                fragment_count: header.fragment_count,
                is_keyframe: header.is_keyframe,
                fragments: BTreeMap::new(),
                payload_bytes: 0,
            });
        let malformed = if assembly.fragment_count != header.fragment_count
            || assembly.is_keyframe != header.is_keyframe
        {
            true
        } else if let Some(previous) = assembly.fragments.get(&header.fragment_index) {
            previous.as_slice() != payload
        } else if assembly.payload_bytes + payload.len() > MAX_FRAME_BYTES {
            true
        } else {
            assembly
                .fragments
                .insert(header.fragment_index, payload.to_vec());
            assembly.payload_bytes += payload.len();
            false
        };
        if malformed {
            self.mark_loss();
            self.clear_assembly();
            return ReassemblyOutput::Malformed;
        }
        self.drain_contiguous_frames();
        self.ready_frames
            .pop_front()
            .map(ReassemblyOutput::Frame)
            .unwrap_or(ReassemblyOutput::Incomplete)
    }

    fn drain_contiguous_frames(&mut self) {
        while let Some(base) = self.base_seq {
            let complete = self
                .assemblies
                .get(&base)
                .is_some_and(|value| value.fragments.len() == usize::from(value.fragment_count));
            if !complete {
                return;
            }
            let assembly = self.assemblies.remove(&base).unwrap();
            let mut bytes = Vec::with_capacity(assembly.payload_bytes);
            for fragment in assembly.fragments.into_values() {
                bytes.extend(fragment);
            }
            self.base_seq = Some(base.wrapping_add(1));
            if self.needs_keyframe && !assembly.is_keyframe {
                continue;
            }
            if assembly.is_keyframe {
                self.needs_keyframe = false;
            }
            let frame = Frame {
                bytes,
                is_keyframe: assembly.is_keyframe,
            };
            if self.pending_epoch.is_some() {
                self.pending_frames.push(frame);
                if self.pending_frames.len() > MAX_PENDING_FRAMES {
                    self.mark_loss();
                    self.clear_assembly();
                    return;
                }
            } else {
                self.ready_frames.push_back(frame);
            }
        }
    }

    fn clear_assembly(&mut self) {
        self.assemblies.clear();
        self.ready_frames.clear();
        self.base_seq = None;
    }

    fn mark_loss(&mut self) {
        self.needs_keyframe = true;
        self.ready_frames.clear();
        if self.pending_epoch.is_some() {
            self.pending_frames.clear();
        }
    }

    fn remember_early(&mut self, packet: &[u8], epoch: u32) {
        if !self.early_packets.contains_key(&epoch) {
            if self.early_order.len() >= MAX_EARLY_EPOCHS {
                if let Some(oldest) = self.early_order.pop_front() {
                    self.early_count -= self.early_packets.remove(&oldest).map_or(0, |v| v.len());
                }
            }
            self.early_order.push_back(epoch);
            self.early_packets.insert(epoch, Vec::new());
        }
        let packets = self.early_packets.get_mut(&epoch).unwrap();
        if self.early_count >= MAX_EARLY_PACKETS || packets.len() >= MAX_EARLY_PER_EPOCH {
            return;
        }
        packets.push(packet.to_vec());
        self.early_count += 1;
    }
}
