//! Portable UDP v2 packet bytes and reliable-keyframe reassembly barrier.
//! Socket ownership, pacing and SC-RECORD authentication remain separate consumers.

mod packet;
mod reassembly;

pub use packet::{
    encode_probe, packetize, parse_packet, parse_probe, PacketError, PacketHeader, DEFAULT_PAYLOAD,
    HEADER_SIZE, MAX_DATAGRAM_BYTES, MAX_INPUT_BYTES, PROBE_SIZE, WIRE_VERSION,
};
pub use reassembly::{Frame, Reassembler, ReassemblyOutput};
