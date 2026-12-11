import { util } from '@kit.ArkTS';
import sc from 'libsuperconnect.so';

const controlEncoder: util.TextEncoder = new util.TextEncoder();
const controlDecoder: util.TextDecoder = util.TextDecoder.create('utf-8');

export interface RecoveryAnchorIdentity {
  generationHi: number;
  generationLo: number;
  recoveryIdHi: number;
  recoveryIdLo: number;
  sourceFrameId: number;
}

export enum RecoveryAnchorStage { DecoderSubmitted = 1, DecoderOutput = 2 }
export enum RecoveryAnchorEffectKind { Accepted = 1, Output = 2 }
export enum RecoveryAnchorWireKind { Anchor = 1, Accepted = 2, Output = 3 }
export enum KeyframeRequestReason {
  Unspecified = 0, UdpGap = 1, UdpReassemblyOverflow = 2, UdpAuth = 3,
  DecoderBacklog = 4, DecoderInputFailure = 5, DecoderNotReady = 6,
  DecoderError = 7, ConfigRearm = 8,
}

export interface RecoveryAnchorEffect {
  kind: RecoveryAnchorEffectKind;
  identity: RecoveryAnchorIdentity;
}

/** Strict receiver transaction cache. It never infers generation or identity from arrival order. */
export class RecoveryAnchorTracker {
  private pending: RecoveryAnchorIdentity | null = null;
  private completed: RecoveryAnchorIdentity | null = null;
  private progressFrameId: number = 0;
  private progressGeneration: number = 0;
  private accepted: boolean = false;

  prepare(identity: RecoveryAnchorIdentity): boolean {
    if (!validIdentity(identity)) { return false; }
    const reference: RecoveryAnchorIdentity | null = this.pending ?? this.completed;
    if (reference !== null && sameGeneration(reference, identity)) {
      const order: number = comparePair(
        identity.recoveryIdHi, identity.recoveryIdLo,
        reference.recoveryIdHi, reference.recoveryIdLo);
      if (order < 0 || (order === 0 && identity.sourceFrameId <= reference.sourceFrameId)) {
        return this.pending !== null && sameIdentity(reference, identity);
      }
    }
    this.pending = copyIdentity(identity);
    this.progressFrameId = 0;
    this.progressGeneration = 0;
    this.accepted = false;
    return true;
  }

  bind(epochHi: number, epochLo: number, sourceFrameId: number,
       progressFrameId: number, progressGeneration: number): boolean {
    const current: RecoveryAnchorIdentity | null = this.pending;
    if (current === null || !exactU32(progressFrameId) || progressFrameId === 0 ||
        !exactU32(progressGeneration) || progressGeneration === 0 ||
        current.generationHi !== epochHi || current.generationLo !== epochLo ||
        current.sourceFrameId !== sourceFrameId) { return false; }
    this.progressFrameId = progressFrameId;
    this.progressGeneration = progressGeneration;
    this.accepted = false;
    return true;
  }

  unbind(progressFrameId: number): void {
    if (this.progressFrameId === progressFrameId) {
      this.progressFrameId = 0;
      this.progressGeneration = 0;
      this.accepted = false;
    }
  }

  stage(stage: RecoveryAnchorStage, progressFrameId: number,
        progressGeneration: number): RecoveryAnchorEffect[] {
    const current: RecoveryAnchorIdentity | null = this.pending;
    if (current === null || this.progressFrameId === 0 || this.progressFrameId !== progressFrameId ||
        this.progressGeneration !== progressGeneration) {
      return [];
    }
    const effects: RecoveryAnchorEffect[] = [];
    if (stage === RecoveryAnchorStage.DecoderSubmitted && !this.accepted) {
      this.accepted = true;
      effects.push({ kind: RecoveryAnchorEffectKind.Accepted, identity: copyIdentity(current) });
    } else if (stage === RecoveryAnchorStage.DecoderOutput) {
      // DecoderOutput implies a prior successful submit. Preserve control ordering even if a platform
      // callback was dropped/reordered: acceptance is still emitted only after that stronger fact.
      if (!this.accepted) {
        this.accepted = true;
        effects.push({ kind: RecoveryAnchorEffectKind.Accepted, identity: copyIdentity(current) });
      }
      effects.push({ kind: RecoveryAnchorEffectKind.Output, identity: copyIdentity(current) });
      this.completed = copyIdentity(current);
      this.pending = null;
      this.progressFrameId = 0;
      this.progressGeneration = 0;
      this.accepted = false;
    }
    return effects;
  }

  reset(): void {
    this.pending = null; this.completed = null; this.progressFrameId = 0;
    this.progressGeneration = 0; this.accepted = false;
  }

}

export function encodeRecoveryControl(kind: RecoveryAnchorWireKind,
                                      identity: RecoveryAnchorIdentity): Uint8Array | null {
  if (!validIdentity(identity)) { return null; }
  const bytes: Uint8Array = new Uint8Array(56);
  const view: DataView = new DataView(bytes.buffer);
  view.setUint32(0, 56, true); view.setUint32(4, 1, true); view.setUint32(8, kind, true);
  view.setUint32(16, identity.generationLo, true);
  view.setUint32(20, identity.generationHi, true);
  view.setUint32(24, identity.recoveryIdLo, true);
  view.setUint32(28, identity.recoveryIdHi, true);
  view.setUint32(32, identity.sourceFrameId, true);
  try { return sc.coreMediaRecoveryWireEncode(bytes); } catch (e) { return null; }
}

export function decodeRecoveryControl(source: Uint8Array,
                                      expected: RecoveryAnchorWireKind): RecoveryAnchorIdentity | null {
  let bytes: Uint8Array | null = null;
  try { bytes = sc.coreMediaRecoveryWireDecode(source); } catch (e) { return null; }
  if (bytes === null || bytes.length !== 56) { return null; }
  const view: DataView = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
  if (view.getUint32(0, true) !== 56 || view.getUint32(4, true) !== 1 ||
      view.getUint32(8, true) !== expected) { return null; }
  const identity: RecoveryAnchorIdentity = {
    generationLo: view.getUint32(16, true), generationHi: view.getUint32(20, true),
    recoveryIdLo: view.getUint32(24, true), recoveryIdHi: view.getUint32(28, true),
    sourceFrameId: view.getUint32(32, true),
  };
  return validIdentity(identity) ? identity : null;
}

export function encodeKeyframeRequest(reason: string | null): Uint8Array | null {
  const kind: KeyframeRequestReason | null = keyframeReason(reason);
  if (kind === null) { return null; }
  const bytes: Uint8Array = new Uint8Array(24);
  const view: DataView = new DataView(bytes.buffer);
  view.setUint32(0, 24, true); view.setUint32(4, 1, true); view.setUint32(8, kind, true);
  try { return sc.coreKeyframeRequestWireEncode(bytes); } catch (e) { return null; }
}

export function decodeKeyframeRequest(source: Uint8Array): KeyframeRequestReason | null {
  let bytes: Uint8Array | null = null;
  try { bytes = sc.coreKeyframeRequestWireDecode(source); } catch (e) { return null; }
  if (bytes === null || bytes.length !== 24) { return null; }
  const view: DataView = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
  const reason: number = view.getUint32(8, true);
  return view.getUint32(0, true) === 24 && view.getUint32(4, true) === 1 && reason <= 8
    ? reason as KeyframeRequestReason : null;
}

export function encodeInputReset(reason: string): Uint8Array | null {
  const value: Uint8Array = controlEncoder.encodeInto(reason);
  if (value.length === 0 || value.length > 64) { return null; }
  for (let index: number = 0; index < value.length; index += 1) {
    const byte: number = value[index];
    if ((index === 0 && (byte < 97 || byte > 122)) ||
        !((byte >= 97 && byte <= 122) || (byte >= 48 && byte <= 57) || byte === 95)) return null;
  }
  const record: Uint8Array = new Uint8Array(88);
  const view: DataView = new DataView(record.buffer);
  view.setUint32(0, 88, true); view.setUint32(4, 1, true); view.setUint32(8, value.length, true);
  record.set(value, 16);
  try { return sc.coreInputResetWireEncode(record); } catch (e) { return null; }
}

export function decodeInputReset(source: Uint8Array): string | null {
  let record: Uint8Array | null = null;
  try { record = sc.coreInputResetWireDecode(source); } catch (e) { return null; }
  if (record === null || record.length !== 88) { return null; }
  const view: DataView = new DataView(record.buffer, record.byteOffset, record.byteLength);
  const length: number = view.getUint32(8, true);
  return view.getUint32(0, true) === 88 && view.getUint32(4, true) === 1 && length > 0 && length <= 64
    ? controlDecoder.decodeToString(record.slice(16, 16 + length)) : null;
}

function keyframeReason(reason: string | null): KeyframeRequestReason | null {
  switch (reason) {
    case null: return KeyframeRequestReason.Unspecified;
    case 'udp_gap': return KeyframeRequestReason.UdpGap;
    case 'udp_reassembly_overflow': return KeyframeRequestReason.UdpReassemblyOverflow;
    case 'udp_auth': return KeyframeRequestReason.UdpAuth;
    case 'decoder_backlog': return KeyframeRequestReason.DecoderBacklog;
    case 'decoder_input_failure': return KeyframeRequestReason.DecoderInputFailure;
    case 'decoder_not_ready': return KeyframeRequestReason.DecoderNotReady;
    case 'decoder_error': return KeyframeRequestReason.DecoderError;
    case 'config_rearm': return KeyframeRequestReason.ConfigRearm;
    default: return null;
  }
}

function validIdentity(value: RecoveryAnchorIdentity): boolean {
  return exactU32(value.generationHi) && exactU32(value.generationLo) &&
    (value.generationHi !== 0 || value.generationLo !== 0) &&
    exactU32(value.recoveryIdHi) && exactU32(value.recoveryIdLo) &&
    (value.recoveryIdHi !== 0 || value.recoveryIdLo !== 0) &&
    exactU32(value.sourceFrameId) && value.sourceFrameId !== 0;
}

function exactU32(value: number): boolean {
  return Number.isFinite(value) && Math.floor(value) === value && value >= 0 && value <= 0xffffffff;
}

function sameGeneration(a: RecoveryAnchorIdentity, b: RecoveryAnchorIdentity): boolean {
  return a.generationHi === b.generationHi && a.generationLo === b.generationLo;
}

function sameIdentity(a: RecoveryAnchorIdentity, b: RecoveryAnchorIdentity): boolean {
  return sameGeneration(a, b) && a.recoveryIdHi === b.recoveryIdHi &&
    a.recoveryIdLo === b.recoveryIdLo && a.sourceFrameId === b.sourceFrameId;
}

function comparePair(aHi: number, aLo: number, bHi: number, bLo: number): number {
  if (aHi !== bHi) { return aHi < bHi ? -1 : 1; }
  if (aLo === bLo) { return 0; }
  return aLo < bLo ? -1 : 1;
}

function copyIdentity(value: RecoveryAnchorIdentity): RecoveryAnchorIdentity {
  return {
    generationHi: value.generationHi, generationLo: value.generationLo,
    recoveryIdHi: value.recoveryIdHi, recoveryIdLo: value.recoveryIdLo,
    sourceFrameId: value.sourceFrameId,
  };
}
