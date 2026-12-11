import sc from 'libsuperconnect.so';
import type {
  CoreConnectionRecoveryHandle,
  CoreMediaRecoveryHandle,
} from 'libsuperconnect.so';
import type { RecoveryAnchorIdentity } from '../services/connection/RecoveryAnchorTransaction';

const API_VERSION: number = 1;
const U32_BASE: number = 4294967296;
const MAX_SAFE_INTEGER: number = 9007199254740991;
const CONNECTION_CONFIG_SIZE: number = 96;
const CONNECTION_EVENT_SIZE: number = 64;
const CONNECTION_EFFECT_SIZE: number = 72;
const CONNECTION_SNAPSHOT_SIZE: number = 80;
const MEDIA_CONFIG_SIZE: number = 48;
const MEDIA_EVENT_SIZE: number = 56;
const MEDIA_EFFECT_SIZE: number = 56;
const MEDIA_SNAPSHOT_SIZE: number = 56;

function exactU64(value: number, allowZero: boolean = false): boolean {
  return Number.isFinite(value) && Number.isSafeInteger(value) &&
    value >= (allowZero ? 0 : 1) && value <= MAX_SAFE_INTEGER;
}

function writeU64(view: DataView, offset: number, value: number): void {
  if (!exactU64(value, true)) { throw new Error('invalid source recovery u64'); }
  const high: number = Math.floor(value / U32_BASE);
  view.setUint32(offset, value - high * U32_BASE, true);
  view.setUint32(offset + 4, high, true);
}

function readU64(view: DataView, offset: number): number {
  const value: number = view.getUint32(offset, true) + view.getUint32(offset + 4, true) * U32_BASE;
  if (!exactU64(value, true)) { throw new Error('source recovery u64 exceeds exact range'); }
  return value;
}

export enum SourceConnectionFailure {
  NetworkDown = 1, NetworkUnreachable = 2, PathLost = 3, AddressChanged = 4,
  Timeout = 5, AuthenticationRejected = 6, ProtocolIncompatible = 7, UserCancelled = 8,
}

export enum SourceConnectionEffectKind {
  RefreshDiscovery = 1, WaitForPath = 2, Dial = 3, CancelAttempt = 4,
  ArmTimer = 5, CancelTimer = 6, CloseSession = 7, NotifyRecovering = 8,
  NotifyConnected = 9, NotifyTerminal = 10,
}

export interface SourceConnectionEffect {
  kind: SourceConnectionEffectKind;
  value: number;
  generation: number;
  endpoint: number;
  attempt: number;
  timer: number;
  session: number;
  delayMs: number;
}

export interface SourceConnectionSnapshot {
  phase: number;
  pathState: number;
  pathGeneration: number;
  discoveryGeneration: number;
  endpoint: number;
  attempt: number;
  retryTimer: number;
  recoveryTimer: number;
  session: number;
  backoffStep: number;
}

export interface SourceMediaRecoverySnapshot {
  state: number;
  auxiliaryActive: boolean;
  generation: number;
  recoveryId: number;
  timerId: number;
  sourceFrameId: number;
  attempt: number;
}

export interface RecoveryU64Parts {
  hi: number;
  lo: number;
}

export class SourceConnectionRecoveryRuntime {
  private handle: CoreConnectionRecoveryHandle | null = null;

  constructor(firstRequestId: number = 1) {
    if (sc.coreConnectionRecoveryAbiVersion() !== API_VERSION || !exactU64(firstRequestId)) {
      throw new Error('source connection recovery ABI unavailable');
    }
    const raw: Uint8Array = new Uint8Array(CONNECTION_CONFIG_SIZE);
    const view: DataView = new DataView(raw.buffer);
    view.setUint32(0, CONNECTION_CONFIG_SIZE, true); view.setUint32(4, API_VERSION, true);
    view.setUint32(8, 6, true); writeU64(view, 16, 120000); writeU64(view, 24, firstRequestId);
    [250, 500, 1000, 2000, 5000, 10000].forEach((delay: number, index: number): void => {
      writeU64(view, 32 + index * 8, delay);
    });
    this.handle = sc.coreConnectionRecoveryNew(raw);
  }

  start(): SourceConnectionEffect[] { return this.apply(1); }
  pathChanged(generation: number, available: boolean, defaultRouteReady: boolean): SourceConnectionEffect[] {
    return this.apply(2, available ? (defaultRouteReady ? 3 : 2) : 1, generation);
  }
  endpointObserved(generation: number, endpoint: number): SourceConnectionEffect[] {
    return this.apply(3, 0, generation, endpoint);
  }
  discoveryUnavailable(generation: number): SourceConnectionEffect[] {
    return this.apply(4, 0, generation);
  }
  dialFailed(attempt: number, failure: SourceConnectionFailure): SourceConnectionEffect[] {
    return this.apply(6, failure, 0, 0, attempt);
  }
  dialSucceeded(attempt: number): SourceConnectionEffect[] { return this.apply(7, 0, 0, 0, attempt); }
  timerFired(timer: number): SourceConnectionEffect[] { return this.apply(8, 0, 0, 0, 0, timer); }
  connectionLost(session: number, failure: SourceConnectionFailure): SourceConnectionEffect[] {
    return this.apply(10, failure, 0, 0, 0, 0, session);
  }
  userDisconnected(): SourceConnectionEffect[] { return this.apply(11); }

  snapshot(): SourceConnectionSnapshot {
    const handle: CoreConnectionRecoveryHandle = this.requireHandle();
    const raw: Uint8Array = sc.coreConnectionRecoverySnapshot(handle);
    if (raw.length !== CONNECTION_SNAPSHOT_SIZE) { throw new Error('invalid source recovery snapshot'); }
    const view: DataView = new DataView(raw.buffer, raw.byteOffset, raw.byteLength);
    if (view.getUint32(0, true) !== CONNECTION_SNAPSHOT_SIZE ||
        view.getUint32(4, true) !== API_VERSION || view.getUint32(76, true) !== 0) {
      throw new Error('invalid source recovery snapshot header');
    }
    return {
      phase: view.getUint32(8, true), pathState: view.getUint32(12, true),
      pathGeneration: readU64(view, 16), discoveryGeneration: readU64(view, 24),
      endpoint: readU64(view, 32), attempt: readU64(view, 40),
      retryTimer: readU64(view, 48), recoveryTimer: readU64(view, 56),
      session: readU64(view, 64), backoffStep: view.getUint32(72, true),
    };
  }

  close(): void {
    const handle: CoreConnectionRecoveryHandle | null = this.handle;
    this.handle = null;
    if (handle !== null) { sc.coreConnectionRecoveryFree(handle); }
  }

  private apply(type: number, value: number = 0, generation: number = 0,
               endpoint: number = 0, attempt: number = 0, timer: number = 0,
               session: number = 0): SourceConnectionEffect[] {
    const raw: Uint8Array = new Uint8Array(CONNECTION_EVENT_SIZE);
    const view: DataView = new DataView(raw.buffer);
    view.setUint32(0, CONNECTION_EVENT_SIZE, true); view.setUint32(4, API_VERSION, true);
    view.setUint32(8, type, true); view.setUint32(12, value, true);
    writeU64(view, 16, generation); writeU64(view, 24, endpoint); writeU64(view, 32, attempt);
    writeU64(view, 40, timer); writeU64(view, 48, session);
    const bytes: Uint8Array = sc.coreConnectionRecoveryApply(this.requireHandle(), raw);
    if (bytes.length % CONNECTION_EFFECT_SIZE !== 0) { throw new Error('invalid source recovery effects'); }
    const result: SourceConnectionEffect[] = [];
    for (let offset: number = 0; offset < bytes.length; offset += CONNECTION_EFFECT_SIZE) {
      const effect: DataView = new DataView(bytes.buffer, bytes.byteOffset + offset, CONNECTION_EFFECT_SIZE);
      if (effect.getUint32(0, true) !== CONNECTION_EFFECT_SIZE || effect.getUint32(4, true) !== API_VERSION ||
          readU64(effect, 64) !== 0) throw new Error('invalid source recovery effect header');
      result.push({
        kind: effect.getUint32(8, true) as SourceConnectionEffectKind,
        value: effect.getUint32(12, true), generation: readU64(effect, 16),
        endpoint: readU64(effect, 24), attempt: readU64(effect, 32),
        timer: readU64(effect, 40), session: readU64(effect, 48), delayMs: readU64(effect, 56),
      });
    }
    return result;
  }

  private requireHandle(): CoreConnectionRecoveryHandle {
    if (this.handle === null) { throw new Error('source connection recovery is closed'); }
    return this.handle;
  }
}

export enum SourceMediaRecoveryEffectKind {
  PauseAuxiliary = 1, RequestReliableAnchor = 2, SubmitReliableAnchor = 3,
  ArmTimeout = 4, CancelTimeout = 5, ResumeAuxiliary = 6,
  FallbackReliable = 7, NotifyRecovered = 8,
}

export interface SourceMediaRecoveryEffect {
  kind: SourceMediaRecoveryEffectKind;
  value: number;
  generation: number;
  recoveryId: number;
  timerId: number;
  sourceFrameId: number;
}

export class SourceMediaRecoveryRuntime {
  private handle: CoreMediaRecoveryHandle | null = null;

  constructor(generation: number, firstRecoveryId: number = 1, firstTimerId: number = 1) {
    if (sc.coreMediaRecoveryAbiVersion() !== API_VERSION || !exactU64(generation) ||
        !exactU64(firstRecoveryId) || !exactU64(firstTimerId)) {
      throw new Error('source media recovery ABI unavailable');
    }
    const raw: Uint8Array = new Uint8Array(MEDIA_CONFIG_SIZE);
    const view: DataView = new DataView(raw.buffer);
    view.setUint32(0, MEDIA_CONFIG_SIZE, true); view.setUint32(4, API_VERSION, true);
    view.setUint32(8, 2, true); view.setUint32(12, 3, true);
    writeU64(view, 16, generation); writeU64(view, 24, firstRecoveryId);
    writeU64(view, 32, firstTimerId);
    this.handle = sc.coreMediaRecoveryNew(raw);
  }

  lossDetected(generation: number): SourceMediaRecoveryEffect[] { return this.apply(1, generation); }
  anchorPrepared(generation: number, recoveryId: number, sourceFrameId: number): SourceMediaRecoveryEffect[] {
    return this.apply(2, generation, recoveryId, 0, sourceFrameId);
  }
  localSubmitted(generation: number, recoveryId: number, sourceFrameId: number): SourceMediaRecoveryEffect[] {
    return this.apply(3, generation, recoveryId, 0, sourceFrameId);
  }
  receiverAccepted(generation: number, recoveryId: number, sourceFrameId: number): SourceMediaRecoveryEffect[] {
    return this.apply(4, generation, recoveryId, 0, sourceFrameId);
  }
  receiverOutput(generation: number, recoveryId: number, sourceFrameId: number): SourceMediaRecoveryEffect[] {
    return this.apply(5, generation, recoveryId, 0, sourceFrameId);
  }
  timeout(generation: number, recoveryId: number, timerId: number): SourceMediaRecoveryEffect[] {
    return this.apply(6, generation, recoveryId, timerId);
  }
  generationChanged(generation: number): SourceMediaRecoveryEffect[] { return this.apply(7, generation); }
  routeUnavailable(generation: number): SourceMediaRecoveryEffect[] { return this.apply(8, generation); }

  snapshot(): SourceMediaRecoverySnapshot {
    const raw: Uint8Array = sc.coreMediaRecoverySnapshot(this.requireHandle());
    if (raw.length !== MEDIA_SNAPSHOT_SIZE) { throw new Error('invalid source media snapshot'); }
    const view: DataView = new DataView(raw.buffer, raw.byteOffset, raw.byteLength);
    if (view.getUint32(0, true) !== MEDIA_SNAPSHOT_SIZE || view.getUint32(4, true) !== API_VERSION ||
        view.getUint32(52, true) !== 0) throw new Error('invalid source media snapshot header');
    return { state: view.getUint32(8, true), auxiliaryActive: view.getUint32(12, true) === 1,
      generation: readU64(view, 16), recoveryId: readU64(view, 24), timerId: readU64(view, 32),
      sourceFrameId: readU64(view, 40), attempt: view.getUint32(48, true) };
  }

  close(): void {
    const handle: CoreMediaRecoveryHandle | null = this.handle;
    this.handle = null;
    if (handle !== null) { sc.coreMediaRecoveryFree(handle); }
  }

  private apply(type: number, generation: number, recoveryId: number = 0,
               timerId: number = 0, sourceFrameId: number = 0): SourceMediaRecoveryEffect[] {
    const raw: Uint8Array = new Uint8Array(MEDIA_EVENT_SIZE);
    const view: DataView = new DataView(raw.buffer);
    view.setUint32(0, MEDIA_EVENT_SIZE, true); view.setUint32(4, API_VERSION, true);
    view.setUint32(8, type, true); writeU64(view, 16, generation); writeU64(view, 24, recoveryId);
    writeU64(view, 32, timerId); writeU64(view, 40, sourceFrameId);
    const bytes: Uint8Array = sc.coreMediaRecoveryApply(this.requireHandle(), raw);
    if (bytes.length % MEDIA_EFFECT_SIZE !== 0) { throw new Error('invalid source media effects'); }
    const result: SourceMediaRecoveryEffect[] = [];
    for (let offset: number = 0; offset < bytes.length; offset += MEDIA_EFFECT_SIZE) {
      const effect: DataView = new DataView(bytes.buffer, bytes.byteOffset + offset, MEDIA_EFFECT_SIZE);
      if (effect.getUint32(0, true) !== MEDIA_EFFECT_SIZE || effect.getUint32(4, true) !== API_VERSION ||
          readU64(effect, 48) !== 0) throw new Error('invalid source media effect header');
      result.push({ kind: effect.getUint32(8, true) as SourceMediaRecoveryEffectKind,
        value: effect.getUint32(12, true), generation: readU64(effect, 16),
        recoveryId: readU64(effect, 24), timerId: readU64(effect, 32),
        sourceFrameId: readU64(effect, 40) });
    }
    return result;
  }

  private requireHandle(): CoreMediaRecoveryHandle {
    if (this.handle === null) { throw new Error('source media recovery is closed'); }
    return this.handle;
  }
}

export function splitRecoveryU64(value: number): RecoveryU64Parts {
  if (!exactU64(value)) { throw new Error('invalid recovery identity'); }
  const hi: number = Math.floor(value / U32_BASE);
  return { hi: hi, lo: value - hi * U32_BASE };
}

export function recoveryIdentity(generation: number, recoveryId: number,
                                 sourceFrameId: number): RecoveryAnchorIdentity {
  const g = splitRecoveryU64(generation); const r = splitRecoveryU64(recoveryId);
  if (!Number.isSafeInteger(sourceFrameId) || sourceFrameId <= 0 || sourceFrameId > 0xffffffff) {
    throw new Error('invalid source frame identity');
  }
  return { generationHi: g.hi, generationLo: g.lo, recoveryIdHi: r.hi,
    recoveryIdLo: r.lo, sourceFrameId: sourceFrameId };
}
