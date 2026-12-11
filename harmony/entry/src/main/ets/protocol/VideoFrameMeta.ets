/*
 * VideoFrameMeta — FR120 FrameIdentityV1 wire formats (tablet side).
 * ⚠️ OPEN-CORE: PRIVATE branch ONLY — never merge to public dev/main.
 *
 * Byte-for-byte adapter for mac SuperconnectCore/VideoFrameMeta.swift. The metadata parser remains
 * Rust-owned through CoreWireRuntime, and the UDP probe parser is Rust-owned through the UDP NAPI
 * owner. This file only maps native results into the existing ArkTS API.
 *
 *  1) VideoFrameMeta — a v1 16-byte / negotiated v2 24-byte per-frame identity header the Mac prepends
 *     access unit on BOTH transports (TCP: first bytes of the VIDEO payload; UDP: fragmented into
 *     fragment 0, so a reassembled frame starts with it). LE layout:
 *       [0] 0x53 'S'  [1] 0x4D 'M'  [2] version(1)  [3] flags(bit0=synthetic, bit1=keyframe)
 *     v1: [4..7] sourceFrameID u32 [8..11] captureTimeMs u32 [12..15] accessUnitSeq u32
 *     v2: [4..11] streamEpoch u64 LE, then the same fields at [12..23]
 *     Detection is by SNIFFING the magic — Annex-B from the Mac emitter always starts
 *     00 00 00 01, never 'S' 'M' — so a legacy (meta-less) stream parses transparently.
 *
 *  2) UDP viability probe — 'S' 'P' version(1) token:u32-LE (7 bytes). The Mac fires these before
 *     routing P-frames over UDP; we echo the token over reliable TCP (udp_probe_ack). Checked
 *     BEFORE the reassembler (a probe is never a video packet: video starts with version 0x02).
 */

import { coreParseVideoMeta } from './CoreWireRuntime';
import sc from 'libsuperconnect.so';
import type { CoreVideoMetaDecode } from 'libsuperconnect.so';

export const VIDEO_META_SIZE: number = 16;
export const VIDEO_META_V2_SIZE: number = 24;
export const VIDEO_META_MAGIC0: number = 0x53;   // 'S'
export const VIDEO_META_MAGIC1: number = 0x4D;   // 'M'
export const VIDEO_META_VERSION: number = 1;
export const VIDEO_META_LATEST_VERSION: number = 2;
export const VIDEO_META_SYNTHETIC: number = 0x01;
export const VIDEO_META_KEYFRAME: number = 0x02;

export interface VideoMetaFields {
  isSynthetic: boolean;   // heartbeat resend of sourceFrameID (idle desktop keep-alive)
  isKeyframe: boolean;
  sourceFrameID: number;  // u32; the desktop state this AU encodes (0 = legacy/unknown)
  captureTimeMs: number;  // u32; low bits of the Mac host-clock capture time (informational)
  accessUnitSeq: number;  // u32; monotonic per encode submission
  streamEpochHi: number;  // v2 u64 split into two safe u32 values; v1 = 0
  streamEpochLo: number;
}

export class VideoMetaParse {
  version: number;
  fields: VideoMetaFields;
  /** The payload WITH the negotiated 16/24-byte header stripped — the Annex-B access unit. */
  rest: Uint8Array;
  constructor(version: number, fields: VideoMetaFields, rest: Uint8Array) {
    this.version = version;
    this.fields = fields;
    this.rest = rest;
  }
}

/** True when the payload starts with the meta magic (regardless of version/length). */
export function hasVideoMeta(payload: Uint8Array): boolean {
  return coreParseVideoMeta(payload).result !== 1;
}

/**
 * Parse + strip a v1/v2 meta header, or null when the payload does NOT start with a valid header.
 * `null` has two meanings which callers MUST distinguish with hasVideoMeta(): no magic
 * is a legacy pre-FrameIdentity Annex-B sender; magic + null is malformed and must be dropped.
 */
export function parseVideoMeta(payload: Uint8Array): VideoMetaParse | null {
  const decoded: CoreVideoMetaDecode = coreParseVideoMeta(payload);
  if (decoded.result !== 2) { return null; }
  const fields: VideoMetaFields = {
    isSynthetic: decoded.isSynthetic,
    isKeyframe: decoded.isKeyframe,
    sourceFrameID: decoded.sourceFrameID,
    captureTimeMs: decoded.captureTimeMs,
    accessUnitSeq: decoded.accessUnitSeq,
    streamEpochLo: decoded.streamEpochLo,
    streamEpochHi: decoded.streamEpochHi,
  };
  return new VideoMetaParse(decoded.version, fields, payload.subarray(decoded.payloadOffset));
}

// ── UDP viability probe ────────────────────────────────────────────────────────────────────────

export const UDP_PROBE_MAGIC0: number = 0x53;   // 'S'
export const UDP_PROBE_MAGIC1: number = 0x50;   // 'P'
export const UDP_PROBE_VERSION: number = 1;
export const UDP_PROBE_SIZE: number = 7;

/** The Rust-owned probe token, or null when `pkt` is not a well-formed probe. */
export function parseUdpProbe(pkt: Uint8Array): number | null {
  return sc.coreUdpVideoProbeDecode(pkt);
}
