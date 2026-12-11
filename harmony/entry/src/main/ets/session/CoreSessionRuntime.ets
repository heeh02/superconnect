import util from '@ohos.util';
import sc from 'libsuperconnect.so';
import type { CoreSessionHandle } from 'libsuperconnect.so';
import {
  CoreSessionEffectKind, CoreSessionFatalReason, CoreSessionMediaRole, CoreSessionPhase,
} from './CoreSessionContract';
import type {
  CoreSessionConfig, CoreSessionEffect, CoreSessionEvent, CoreSessionSnapshot,
} from './CoreSessionContract';

const API_VERSION: number = 1;
const CONFIG_SIZE: number = 192;
const EVENT_SIZE: number = 280;
const EFFECT_SIZE: number = 280;
const SNAPSHOT_SIZE: number = 208;
const MAX_EFFECTS: number = 8;
const MAX_IDENTITY_BYTES: number = 128;
const U32_BASE: number = 4294967296;
const MAX_SAFE_INTEGER: number = 9007199254740991;

const FIELD_GENERATION: number = 1 << 0;
const FIELD_OPERATION: number = 1 << 1;
const FIELD_TIMER: number = 1 << 2;
const FIELD_ADMISSION: number = 1 << 3;
const FIELD_CREDENTIAL: number = 1 << 4;
const FIELD_CANDIDATE: number = 1 << 5;
const FIELD_CHALLENGE: number = 1 << 6;
const FIELD_LOCAL_CHALLENGE: number = 1 << 7;
const FIELD_PEER_CHALLENGE: number = 1 << 8;
const FIELD_PROOF: number = 1 << 9;
const FIELD_ENVELOPE: number = 1 << 10;
const FIELD_LOCAL_KEY: number = 1 << 11;
const FIELD_PEER_KEY: number = 1 << 12;
const FIELD_IDENTITY: number = 1 << 13;
const FIELD_AUTH_VERSION: number = 1 << 14;

function isExactId(value: number, allowZero: boolean = false): boolean {
  return Number.isFinite(value) && Math.floor(value) === value &&
    value >= (allowZero ? 0 : 1) && value <= MAX_SAFE_INTEGER;
}

function writeU64(view: DataView, offset: number, value: number): void {
  if (!isExactId(value, true)) { throw new Error('invalid session u64'); }
  const high: number = Math.floor(value / U32_BASE);
  view.setUint32(offset, value - high * U32_BASE, true);
  view.setUint32(offset + 4, high, true);
}

function readU64(view: DataView, offset: number): number {
  const low: number = view.getUint32(offset, true);
  const high: number = view.getUint32(offset + 4, true);
  const value: number = high * U32_BASE + low;
  if (!isExactId(value, true)) { throw new Error('session u64 exceeds exact range'); }
  return value;
}

const encoder: util.TextEncoder = new util.TextEncoder();
const decoder: util.TextDecoder = util.TextDecoder.create('utf-8');

function writeIdentity(bytes: Uint8Array, offset: number, value: string): void {
  const encoded: Uint8Array = encoder.encodeInto(value);
  if (encoded.length === 0 || encoded.length > MAX_IDENTITY_BYTES) {
    throw new Error('invalid session identity');
  }
  const view: DataView = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
  view.setUint32(offset, encoded.length, true);
  bytes.set(encoded, offset + 4);
}

function readIdentity(bytes: Uint8Array, offset: number): string {
  const view: DataView = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
  const length: number = view.getUint32(offset, true);
  if (length === 0) { return ''; }
  if (length > MAX_IDENTITY_BYTES) { throw new Error('invalid Rust session identity'); }
  for (let index: number = length; index < MAX_IDENTITY_BYTES; index++) {
    if (bytes[offset + 4 + index] !== 0) { throw new Error('noncanonical Rust session identity'); }
  }
  return decoder.decodeToString(bytes.slice(offset + 4, offset + 4 + length));
}

function setOptional(view: DataView, offset: number, value: number | undefined,
                     field: number, presence: number): number {
  if (value === undefined) { return presence; }
  writeU64(view, offset, value);
  return presence | field;
}

/** Active single-owner adapter. It contains no protocol state beyond the opaque Rust handle. */
export class CoreSessionRuntime {
  private handle: CoreSessionHandle | null = null;
  private readonly generation: number;

  constructor(config: CoreSessionConfig) {
    this.generation = config.generation;
    try {
      if (sc.coreSessionAbiVersion() !== API_VERSION) { return; }
      this.handle = sc.coreSessionNew(CoreSessionRuntime.encodeConfig(config));
    } catch (e) {
      this.handle = null;
    }
  }

  isAvailable(): boolean { return this.handle !== null; }

  apply(event: CoreSessionEvent): CoreSessionEffect[] {
    const handle: CoreSessionHandle | null = this.handle;
    if (handle === null) { throw new Error('Rust session unavailable'); }
    const raw: Uint8Array = sc.coreSessionApply(
      handle, CoreSessionRuntime.encodeEvent(event, this.generation));
    return CoreSessionRuntime.decodeEffects(raw);
  }

  snapshot(): CoreSessionSnapshot {
    const handle: CoreSessionHandle | null = this.handle;
    if (handle === null) { throw new Error('Rust session unavailable'); }
    const raw: Uint8Array = sc.coreSessionSnapshot(handle);
    if (raw.length !== SNAPSHOT_SIZE) { throw new Error('invalid Rust session snapshot size'); }
    const view: DataView = new DataView(raw.buffer, raw.byteOffset, raw.byteLength);
    if (view.getUint32(0, true) !== SNAPSHOT_SIZE || view.getUint32(4, true) !== API_VERSION ||
        view.getUint32(60, true) !== 0 || readU64(view, 200) !== 0) {
      throw new Error('invalid Rust session snapshot');
    }
    const phase: number = view.getUint32(32, true);
    if (phase < CoreSessionPhase.Idle || phase > CoreSessionPhase.Fatal) {
      throw new Error('invalid Rust session phase');
    }
    return {
      generation: readU64(view, 8), phase: phase as CoreSessionPhase,
      pendingTimerCount: view.getUint32(48, true),
      pendingOperationCount: view.getUint32(52, true),
      invariantsHold: view.getUint32(56, true) === 1,
    };
  }

  dispose(): void {
    const handle: CoreSessionHandle | null = this.handle;
    this.handle = null;
    if (handle === null) { return; }
    try { sc.coreSessionFree(handle); } catch (e) {}
  }

  static encodeConfig(config: CoreSessionConfig): Uint8Array {
    if (!isExactId(config.generation) || !isExactId(config.firstOperationId) ||
        !isExactId(config.localEnrollmentKey)) {
      throw new Error('invalid Rust session configuration');
    }
    const raw: Uint8Array = new Uint8Array(CONFIG_SIZE);
    const view: DataView = new DataView(raw.buffer);
    view.setUint32(0, CONFIG_SIZE, true);
    view.setUint32(4, API_VERSION, true);
    writeU64(view, 8, config.generation);
    writeU64(view, 16, config.firstOperationId);
    writeU64(view, 24, config.localEnrollmentKey);
    view.setUint32(32, config.side, true);
    view.setUint32(36, config.mediaRole, true);
    view.setUint32(40, config.origin, true);
    writeIdentity(raw, 48, config.localIdentity);
    return raw;
  }

  static encodeEvent(event: CoreSessionEvent, generation: number): Uint8Array {
    const raw: Uint8Array = new Uint8Array(EVENT_SIZE);
    const view: DataView = new DataView(raw.buffer);
    view.setUint32(0, EVENT_SIZE, true);
    view.setUint32(4, API_VERSION, true);
    view.setUint32(8, event.kind, true);
    view.setUint32(12, event.credentialState ?? 0, true);
    let presence: number = FIELD_GENERATION;
    writeU64(view, 24, event.generation ?? generation);
    presence = setOptional(view, 32, event.operation, FIELD_OPERATION, presence);
    presence = setOptional(view, 40, event.timerToken, FIELD_TIMER, presence);
    presence = setOptional(view, 48, event.admissionClaim, FIELD_ADMISSION, presence);
    presence = setOptional(view, 56, event.credential, FIELD_CREDENTIAL, presence);
    presence = setOptional(view, 64, event.candidateCredential, FIELD_CANDIDATE, presence);
    presence = setOptional(view, 72, event.challenge, FIELD_CHALLENGE, presence);
    presence = setOptional(view, 80, event.localChallenge, FIELD_LOCAL_CHALLENGE, presence);
    presence = setOptional(view, 88, event.peerChallenge, FIELD_PEER_CHALLENGE, presence);
    presence = setOptional(view, 96, event.proof, FIELD_PROOF, presence);
    presence = setOptional(view, 104, event.envelope, FIELD_ENVELOPE, presence);
    presence = setOptional(view, 112, event.localEnrollmentKey, FIELD_LOCAL_KEY, presence);
    presence = setOptional(view, 120, event.peerEnrollmentKey, FIELD_PEER_KEY, presence);
    if (event.authVersion !== undefined) {
      if (event.authVersion < 0 || event.authVersion > 0xffff ||
          Math.floor(event.authVersion) !== event.authVersion) {
        throw new Error('invalid auth version');
      }
      view.setUint16(128, event.authVersion, true);
      presence |= FIELD_AUTH_VERSION;
    }
    view.setUint8(130, event.enrollment === true ? 1 : 0);
    view.setUint8(131, event.approved === true ? 1 : 0);
    view.setUint8(132, event.valid === true ? 1 : 0);
    view.setUint8(133, event.success === true ? 1 : 0);
    if (event.peerIdentity !== undefined) {
      writeIdentity(raw, 136, event.peerIdentity);
      presence |= FIELD_IDENTITY;
    }
    writeU64(view, 16, presence);
    return raw;
  }

  static decodeEffects(raw: Uint8Array): CoreSessionEffect[] {
    if (raw.length % EFFECT_SIZE !== 0 || raw.length > EFFECT_SIZE * MAX_EFFECTS) {
      throw new Error('invalid Rust session effect batch');
    }
    const effects: CoreSessionEffect[] = [];
    for (let offset: number = 0; offset < raw.length; offset += EFFECT_SIZE) {
      const record: Uint8Array = raw.slice(offset, offset + EFFECT_SIZE);
      const view: DataView = new DataView(record.buffer, record.byteOffset, record.byteLength);
      const kind: number = view.getUint32(8, true);
      const fatal: number = view.getUint32(12, true);
      if (view.getUint32(0, true) !== EFFECT_SIZE || view.getUint32(4, true) !== API_VERSION ||
          kind < CoreSessionEffectKind.OpenTransport || kind > CoreSessionEffectKind.NotifyFatal ||
          fatal < CoreSessionFatalReason.None || fatal > CoreSessionFatalReason.PairingRejected ||
          view.getUint32(132, true) !== 0 || view.getUint32(268, true) !== 0 ||
          readU64(view, 272) !== 0) {
        throw new Error('invalid Rust session effect');
      }
      const presence: number = readU64(view, 16);
      effects.push({
        kind: kind as CoreSessionEffectKind, fatalReason: fatal as CoreSessionFatalReason,
        presence: presence, generation: readU64(view, 24), operation: readU64(view, 32),
        timerToken: readU64(view, 40), admissionClaim: readU64(view, 48),
        credential: readU64(view, 56), candidateCredential: readU64(view, 64),
        challenge: readU64(view, 72), localChallenge: readU64(view, 80),
        peerChallenge: readU64(view, 88), proof: readU64(view, 96),
        envelope: readU64(view, 104), localEnrollmentKey: readU64(view, 112),
        peerEnrollmentKey: readU64(view, 120), authVersion: view.getUint16(128, true),
        mediaRole: view.getUint8(130) as CoreSessionMediaRole,
        enrollment: view.getUint8(131) === 1, identity: readIdentity(record, 136),
      });
    }
    return effects;
  }
}
