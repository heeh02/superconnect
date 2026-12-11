/*
 * UdpVideoPacket — the Harmony adapter for the Rust-owned UDP video wire codec.
 *
 * ArkTS keeps the historical API used by the receiver and worker, but it does not own packet bytes,
 * fragment assembly, epoch barriers, reorder windows or loss decisions. Each UI/worker instance creates
 * its own opaque native handle; handles never cross the worker boundary. The native bridge copies every
 * borrowed Rust view before returning it to ArkTS.
 */

import sc from 'libsuperconnect.so';
import type {
  CoreUdpVideoActivateResult,
  CoreUdpVideoFrame,
  CoreUdpVideoIngestResult,
  CoreUdpVideoPacketInfo,
  CoreUdpVideoReassemblerHandle,
  CoreUdpVideoState,
} from 'libsuperconnect.so';

export const UDP_VIDEO_HEADER_SIZE: number = 14;
export const UDP_VIDEO_VERSION: number = 2;
export const UDP_KEYFRAME_FLAG: number = 0x01;
export const UDP_DEFAULT_MAX_PAYLOAD: number = 1200;

export interface UdpHeader {
  isKeyframe: boolean;
  fragIndex: number;
  fragCount: number;
  frameSeq: number;
  gopEpoch: number;
}

export class ParsedPacket {
  header: UdpHeader;
  payload: Uint8Array;
  constructor(header: UdpHeader, payload: Uint8Array) {
    this.header = header;
    this.payload = payload;
  }
}

function uint32(value: number): number {
  if (!Number.isFinite(value)) { throw new Error('UDP video identity must be finite'); }
  return value >>> 0;
}

function payloadLimit(value: number): number {
  if (!Number.isFinite(value)) { throw new Error('UDP video max payload is invalid'); }
  return Math.max(1, Math.floor(value));
}

/**
 * Preserve the existing packetize API. `prefix` is an optional extension for FrameIdentity bytes; it is
 * fragmented before `frame` by the same Rust packetizer used by the Mac source.
 */
export function packetize(frame: Uint8Array, frameSeq: number, gopEpoch: number, isKeyframe: boolean,
                          maxPayload: number = UDP_DEFAULT_MAX_PAYLOAD,
                          prefix: Uint8Array = new Uint8Array(0)): Uint8Array[] {
  return sc.coreUdpVideoPacketize(
    prefix, frame, uint32(frameSeq), uint32(gopEpoch), isKeyframe, payloadLimit(maxPayload));
}

/** Parse a packet header and copy its payload out of the native view. */
export function parse(pkt: Uint8Array): ParsedPacket | null {
  const parsed: CoreUdpVideoPacketInfo | null = sc.coreUdpVideoParse(pkt);
  if (parsed === null) { return null; }
  return new ParsedPacket({
    isKeyframe: parsed.isKeyframe,
    fragIndex: parsed.fragIndex,
    fragCount: parsed.fragCount,
    frameSeq: parsed.frameSeq,
    gopEpoch: parsed.gopEpoch,
  }, parsed.payload);
}

export enum ReassemblyKind { Incomplete = 0, Frame = 1, Stale = 2, Malformed = 3 }

export class ReassemblyResult {
  kind: ReassemblyKind;
  frame: Uint8Array | null;
  isKeyframe: boolean;
  constructor(kind: ReassemblyKind, frame: Uint8Array | null = null, isKeyframe: boolean = false) {
    this.kind = kind;
    this.frame = frame;
    this.isKeyframe = isKeyframe;
  }
}

function resultFromFrame(frame: CoreUdpVideoFrame): ReassemblyResult {
  return new ReassemblyResult(ReassemblyKind.Frame, frame.frame, frame.isKeyframe);
}

function resultFrames(frames: CoreUdpVideoFrame[]): ReassemblyResult[] {
  return frames.map((frame: CoreUdpVideoFrame): ReassemblyResult => resultFromFrame(frame));
}

/**
 * Compatibility owner for the existing receiver API. All mutable reassembly state is in Rust; the
 * small `readyFrames` list only holds copied outputs when one native ingest completes multiple frames.
 */
export class UdpVideoReassembler {
  private handle: CoreUdpVideoReassemblerHandle | null = null;
  private readyFrames: ReassemblyResult[] = [];

  constructor() {
    try {
      if (sc.coreUdpVideoAvailable()) {
        this.handle = sc.coreUdpVideoReassemblerNew();
      }
    } catch (_error) {
      // Optional UDP must fail closed to the existing TCP path when the native archive is unavailable.
      this.handle = null;
    }
  }

  get available(): boolean { return this.handle !== null; }

  get needsKeyframe(): boolean {
    return this.state().needsKeyframe;
  }

  shouldRequestKeyframe(): boolean {
    return this.state().shouldRequestKeyframe;
  }

  prepareEpoch(epoch: number, firstFrameSeq: number = -1): void {
    this.readyFrames = [];
    if (this.handle === null) { return; }
    sc.coreUdpVideoReassemblerPrepareEpoch(
      this.handle, uint32(epoch), firstFrameSeq >= 0, uint32(firstFrameSeq));
  }

  activatePendingEpoch(): ReassemblyResult[] | null {
    if (this.handle === null) { return null; }
    const activated: CoreUdpVideoActivateResult = sc.coreUdpVideoReassemblerActivateEpoch(this.handle);
    if (!activated.activated) { return null; }
    const output: ReassemblyResult[] = this.readyFrames.concat(resultFrames(activated.frames));
    this.readyFrames = [];
    return output;
  }

  reset(): void {
    this.readyFrames = [];
    if (this.handle !== null) sc.coreUdpVideoReassemblerReset(this.handle);
  }

  /** Explicitly release the Rust owner before a socket/worker is stopped. Idempotent. */
  close(): void {
    this.readyFrames = [];
    const handle: CoreUdpVideoReassemblerHandle | null = this.handle;
    this.handle = null;
    if (handle !== null) sc.coreUdpVideoReassemblerFree(handle);
  }

  ingest(packet: Uint8Array): ReassemblyResult {
    if (this.handle === null) { return new ReassemblyResult(ReassemblyKind.Malformed); }
    const result: CoreUdpVideoIngestResult = sc.coreUdpVideoReassemblerIngest(this.handle, packet);
    this.readyFrames.push(...resultFrames(result.frames));
    if (this.readyFrames.length > 0) { return this.readyFrames.shift() as ReassemblyResult; }
    return new ReassemblyResult(result.kind as ReassemblyKind);
  }

  /** Drain copied frames that were released together with a prior ingest. */
  drainReadyFrames(): ReassemblyResult[] {
    const output = this.readyFrames;
    this.readyFrames = [];
    return output;
  }

  private state(): CoreUdpVideoState {
    if (this.handle === null) {
      return { needsKeyframe: false, shouldRequestKeyframe: false, hasPendingEpoch: false };
    }
    return sc.coreUdpVideoReassemblerState(this.handle);
  }
}
