import sc from 'libsuperconnect.so';
import type { CoreSecureConnectionHandle, CoreSecureInboundFrame as NativeInbound } from 'libsuperconnect.so';
import {
  CoreSecureConnectionEffectKind,
} from './CoreSecureConnectionContract';
import type {
  CoreSecureConnectionEffect, CoreSecureConnectionSnapshot, CoreSecureInboundFrame,
} from './CoreSecureConnectionContract';
import type { CoreSessionConfig, CoreSessionEvent } from './CoreSessionContract';
import { CoreSessionPhase } from './CoreSessionContract';
import { CoreSessionRuntime } from './CoreSessionRuntime';
import { decodeControlEnvelopeRecord } from './ControlEnvelopeRuntime';
import type { ControlEnvelopeEvent } from './ControlEnvelopeRuntime';

const API_VERSION: number = 1;
const CONFIG_SIZE: number = 224;
const MATERIAL_SIZE: number = 136;
const EFFECT_SIZE: number = 328;
const SNAPSHOT_SIZE: number = 64;
const SESSION_EFFECT_SIZE: number = 280;
const MAX_EFFECTS: number = 10;
const U32_BASE: number = 4294967296;
const MAX_SAFE_INTEGER: number = 9007199254740991;

function exactU64(value: number): boolean {
  return Number.isFinite(value) && Math.floor(value) === value &&
    value > 0 && value <= MAX_SAFE_INTEGER;
}

function writeU64(view: DataView, offset: number, value: number): void {
  if (!exactU64(value)) { throw new Error('invalid secure connection u64'); }
  const high: number = Math.floor(value / U32_BASE);
  view.setUint32(offset, value - high * U32_BASE, true);
  view.setUint32(offset + 4, high, true);
}

function readU64(view: DataView, offset: number, allowZero: boolean = false): number {
  const value: number = view.getUint32(offset + 4, true) * U32_BASE +
    view.getUint32(offset, true);
  if ((!allowZero && value === 0) || value > MAX_SAFE_INTEGER) {
    throw new Error('secure connection u64 exceeds exact range');
  }
  return value;
}

export class CoreSecureConnectionRuntime {
  private handle: CoreSecureConnectionHandle | null = null;
  private readonly generation: number;
  private awaitingAdvance: boolean = false;

  constructor(config: CoreSessionConfig) {
    this.generation = config.generation;
    if (sc.coreSecureConnectionAbiVersion() !== API_VERSION) { return; }
    const raw: Uint8Array = new Uint8Array(CONFIG_SIZE);
    const view: DataView = new DataView(raw.buffer);
    view.setUint32(0, CONFIG_SIZE, true);
    view.setUint32(4, API_VERSION, true);
    raw.set(CoreSessionRuntime.encodeConfig(config), 8);
    this.handle = sc.coreSecureConnectionNew(raw);
  }

  isAvailable(): boolean { return this.handle !== null; }

  apply(event: CoreSessionEvent): CoreSecureConnectionEffect[] {
    const handle: CoreSecureConnectionHandle = this.requireHandle();
    return this.decodeEffects(sc.coreSecureConnectionApplySession(
      handle, CoreSessionRuntime.encodeEvent(event, this.generation)));
  }

  observeRecordVersion(version: number | undefined): CoreSecureConnectionEffect[] {
    const value: number = version ?? 0;
    if (value < 0 || value > 0xffff || Math.floor(value) !== value) {
      throw new Error('invalid peer record version');
    }
    return this.decodeEffects(sc.coreSecureConnectionObserveRecordVersion(
      this.requireHandle(), this.generation, value));
  }

  recordMaterialPrepared(operation: number, pairSecret: Uint8Array | null,
                         responderChallenge: Uint8Array | null,
                         initiatorChallenge: Uint8Array | null): CoreSecureConnectionEffect[] {
    const success: boolean = pairSecret !== null || responderChallenge !== null ||
      initiatorChallenge !== null;
    if (success && (pairSecret?.length !== 32 || responderChallenge?.length !== 32 ||
        initiatorChallenge?.length !== 32)) {
      throw new Error('invalid secure record material');
    }
    const raw: Uint8Array = new Uint8Array(MATERIAL_SIZE);
    const view: DataView = new DataView(raw.buffer);
    view.setUint32(0, MATERIAL_SIZE, true); view.setUint32(4, API_VERSION, true);
    writeU64(view, 8, this.generation); writeU64(view, 16, operation);
    view.setUint8(24, success ? 1 : 0);
    if (pairSecret !== null && responderChallenge !== null && initiatorChallenge !== null) {
      raw.set(pairSecret, 32); raw.set(responderChallenge, 64); raw.set(initiatorChallenge, 96);
    }
    try {
      return this.decodeEffects(sc.coreSecureConnectionRecordMaterialPrepared(
        this.requireHandle(), raw));
    } finally { raw.fill(0); }
  }

  recordsActivated(operation: number, success: boolean): CoreSecureConnectionEffect[] {
    return this.decodeEffects(sc.coreSecureConnectionRecordsActivated(
      this.requireHandle(), this.generation, operation, success));
  }

  snapshot(): CoreSecureConnectionSnapshot {
    const raw: Uint8Array = sc.coreSecureConnectionSnapshot(this.requireHandle());
    if (raw.length !== SNAPSHOT_SIZE) { throw new Error('invalid secure snapshot size'); }
    const view: DataView = new DataView(raw.buffer, raw.byteOffset, raw.byteLength);
    const sessionPhase: number = view.getUint32(16, true);
    const active: number = view.getUint32(24, true);
    const required: number = view.getUint32(28, true);
    const invariants: number = view.getUint32(32, true);
    const borrowed: number = view.getUint32(44, true);
    if (view.getUint32(0, true) !== SNAPSHOT_SIZE || view.getUint32(4, true) !== API_VERSION ||
        sessionPhase < CoreSessionPhase.Idle || sessionPhase > CoreSessionPhase.Fatal ||
        active > 1 || required > 1 || invariants !== 1 || borrowed > 1 ||
        readU64(view, 48, true) !== 0 || readU64(view, 56, true) !== 0) {
      throw new Error('invalid secure connection snapshot');
    }
    return {
      generation: readU64(view, 8), sessionPhase: sessionPhase,
      recordPhase: view.getUint32(20, true), recordsActive: active === 1,
      recordsRequired: required === 1, invariantsHold: true,
      pendingEffectCount: view.getUint32(36, true),
      pendingInboundCount: view.getUint32(40, true), inboundViewOutstanding: borrowed === 1,
    };
  }

  sealFrame(channel: number, flags: number, payload: Uint8Array): Uint8Array {
    return sc.coreSecureConnectionSealFrame(this.requireHandle(), channel, flags, payload);
  }

  /** Native worker owns canonical metadata + SC-RECORD sealing; ArkTS receives only sealed bytes. */
  sealVideoFrame(fields: Uint32Array, payload: Uint8Array): Promise<Uint8Array> {
    // Keep the canonical Rust metadata bridge part of the product ABI. The source hot path does
    // not call this synchronous encoder: the native async worker invokes the same bridge together
    // with SC-RECORD sealing, after this cheap availability check.
    if (typeof sc.coreEncodeVideoMeta !== 'function') {
      return Promise.reject(new Error('canonical video metadata bridge unavailable'));
    }
    return sc.coreSecureConnectionSealVideoAsync(this.requireHandle(), fields, payload);
  }

  push(bytes: Uint8Array): CoreSecureInboundFrame[] {
    if (this.awaitingAdvance && bytes.length !== 0) {
      throw new Error('secure push requires empty advance before new socket bytes');
    }
    const native: NativeInbound[] = sc.coreSecureConnectionPush(this.requireHandle(), bytes);
    if (native.length > 1) {
      throw new Error('secure inbound frame bound exceeded');
    }
    const result: CoreSecureInboundFrame[] = [];
    for (const frame of native) {
      let control: ControlEnvelopeEvent | null = null;
      if (frame.control !== null) {
        control = decodeControlEnvelopeRecord(frame.control);
        if (control === null) { throw new Error('invalid secure CONTROL classification'); }
      }
      if ((frame.channel === 0) !== (control !== null)) {
        throw new Error('secure CONTROL classification mismatch');
      }
      result.push({ channel: frame.channel, flags: frame.flags,
        payload: frame.payload, control: control });
    }
    this.awaitingAdvance = native.length === 1;
    return result;
  }

  /**
   * Advance the Core decoder after the caller has routed the currently exposed
   * inbound frame and completed every resulting typed platform effect. The
   * empty input is intentional: coalesced socket bytes remain in Rust until
   * this state barrier is crossed.
   */
  advanceBuffered(): CoreSecureInboundFrame[] {
    return this.push(new Uint8Array(0));
  }

  takeEffects(): CoreSecureConnectionEffect[] {
    return this.decodeEffects(sc.coreSecureConnectionDrainEffects(this.requireHandle()));
  }

  dispose(): void {
    const handle: CoreSecureConnectionHandle | null = this.handle;
    this.handle = null;
    this.awaitingAdvance = false;
    if (handle !== null) sc.coreSecureConnectionFree(handle);
  }

  private decodeEffects(raw: Uint8Array): CoreSecureConnectionEffect[] {
    if (raw.length % EFFECT_SIZE !== 0 || raw.length > EFFECT_SIZE * MAX_EFFECTS) {
      throw new Error('invalid secure effect batch');
    }
    const result: CoreSecureConnectionEffect[] = [];
    for (let offset: number = 0; offset < raw.length; offset += EFFECT_SIZE) {
      const record: Uint8Array = raw.slice(offset, offset + EFFECT_SIZE);
      const view: DataView = new DataView(record.buffer, record.byteOffset, record.byteLength);
      const kind: number = view.getUint32(8, true);
      const generation: number = readU64(view, 16, true);
      const operation: number = readU64(view, 24, true);
      if (view.getUint32(0, true) !== EFFECT_SIZE || view.getUint32(4, true) !== API_VERSION ||
          kind < CoreSecureConnectionEffectKind.Session ||
          kind > CoreSecureConnectionEffectKind.DisposeRecords ||
          view.getUint32(12, true) !== 0 || readU64(view, 312, true) !== 0 ||
          readU64(view, 320, true) !== 0) throw new Error('invalid secure effect');
      if (kind === CoreSecureConnectionEffectKind.Session) {
        if (generation !== 0 || operation !== 0) throw new Error('invalid secure session effect');
        const session = CoreSessionRuntime.decodeEffects(
          record.slice(32, 32 + SESSION_EFFECT_SIZE));
        if (session.length !== 1) throw new Error('invalid nested session effect');
        result.push({ kind: kind, generation: 0, operation: 0, session: session[0] });
      } else {
        for (let index: number = 32; index < 32 + SESSION_EFFECT_SIZE; index++) {
          if (record[index] !== 0) throw new Error('nonzero nested session effect');
        }
        if (generation === 0 ||
            (kind !== CoreSecureConnectionEffectKind.DisposeRecords && operation === 0) ||
            (kind === CoreSecureConnectionEffectKind.DisposeRecords && operation !== 0)) {
          throw new Error('invalid secure effect identity');
        }
        result.push({ kind: kind, generation: generation, operation: operation });
      }
    }
    return result;
  }

  private requireHandle(): CoreSecureConnectionHandle {
    const handle: CoreSecureConnectionHandle | null = this.handle;
    if (handle === null) { throw new Error('Rust secure connection unavailable'); }
    return handle;
  }
}
