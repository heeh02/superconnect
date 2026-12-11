import sc from 'libsuperconnect.so';
import type { CoreReceiverPresentationHandle } from 'libsuperconnect.so';
import {
  ControlOwnership,
  PresentationFactKind,
  ReceiverMediaBottleneck,
  ReceiverMediaFatalReason,
  ReceiverMediaProgressPhase,
  ReceiverPhase,
  ReceiverProjectionMode,
  PresentationAutoAction,
  PresentationReason,
  PresentationTone,
} from './ReceiverPresentationTypes';
import type {
  ReceiverPresentationFact,
  ReceiverPresentationSnapshot,
  ReceiverPresentationUpdate,
} from './ReceiverPresentationTypes';

const API_VERSION: number = 1;
const CONFIG_SIZE: number = 24;
const EVENT_SIZE: number = 64;
const SNAPSHOT_SIZE: number = 112;
const UPDATE_SIZE: number = 136;
const U32_BASE: number = 4294967296;
const MAX_SAFE_INTEGER: number = 9007199254740991;
const SNAPSHOT_FLAGS: number = 0x7f;
const EVENT_FLAG_PRIMARY: number = 1;

export interface ReceiverPresentationNative {
  coreReceiverPresentationAbiVersion: () => number;
  coreReceiverPresentationNew: (config: Uint8Array) => CoreReceiverPresentationHandle;
  coreReceiverPresentationApply:
    (handle: CoreReceiverPresentationHandle, event: Uint8Array) => Uint8Array;
  coreReceiverPresentationSnapshot:
    (handle: CoreReceiverPresentationHandle) => Uint8Array;
  coreReceiverPresentationFree: (handle: CoreReceiverPresentationHandle) => void;
}

/** Thin record adapter. The opaque Rust handle is the only presentation decision owner. */
export class CoreReceiverPresentationRuntime {
  private native: ReceiverPresentationNative;
  private handle: CoreReceiverPresentationHandle | null = null;

  constructor(inputReturnSupported: boolean = true,
              native: ReceiverPresentationNative = sc) {
    this.native = native;
    try {
      if (native.coreReceiverPresentationAbiVersion() !== API_VERSION) { return; }
      this.handle = native.coreReceiverPresentationNew(this.config(inputReturnSupported));
    } catch (e) {
      this.handle = null;
    }
  }

  isAvailable(): boolean { return this.handle !== null; }

  apply(fact: ReceiverPresentationFact): ReceiverPresentationUpdate {
    const handle: CoreReceiverPresentationHandle | null = this.handle;
    if (handle === null) { throw new Error('Rust receiver presentation unavailable'); }
    return this.decodeUpdate(this.native.coreReceiverPresentationApply(handle, this.event(fact)));
  }

  snapshot(): ReceiverPresentationSnapshot {
    const handle: CoreReceiverPresentationHandle | null = this.handle;
    if (handle === null) { throw new Error('Rust receiver presentation unavailable'); }
    return this.decodeSnapshot(this.native.coreReceiverPresentationSnapshot(handle), 0);
  }

  dispose(): void {
    const handle: CoreReceiverPresentationHandle | null = this.handle;
    this.handle = null;
    if (handle === null) { return; }
    try { this.native.coreReceiverPresentationFree(handle); } catch (e) {}
  }

  private config(inputReturnSupported: boolean): Uint8Array {
    const raw: Uint8Array = new Uint8Array(CONFIG_SIZE);
    const view: DataView = byteView(raw);
    view.setUint32(0, CONFIG_SIZE, true);
    view.setUint32(4, API_VERSION, true);
    view.setUint32(8, inputReturnSupported ? 1 : 0, true);
    view.setUint32(12, ControlOwnership.Unavailable, true);
    return raw;
  }

  private event(fact: ReceiverPresentationFact): Uint8Array {
    if (!exactU32(fact.kind) || !exactU32(fact.reason) || !exactU32(fact.first) ||
        !exactU32(fact.second) || !exactU32(fact.third) || !exactId(fact.generation, true) ||
        !exactId(fact.revision, true)) {
      throw new Error('invalid receiver presentation fact');
    }
    let reason: number = fact.reason;
    let first: number = fact.first;
    let second: number = fact.second;
    let third: number = fact.third;
    let flags: number = fact.primary ? EVENT_FLAG_PRIMARY : 0;

    // These two listener facts retain the pre-core driver call shape at the adapter edge only.
    if (fact.kind === PresentationFactKind.ListenerRebinding) {
      flags = fact.primary || fact.first > 0 ? EVENT_FLAG_PRIMARY : 0;
      first = 0; second = 0; third = 0;
    } else if (fact.kind === PresentationFactKind.ListenerRetryScheduled) {
      flags = fact.primary || fact.first > 0 ? EVENT_FLAG_PRIMARY : 0;
      first = fact.second; second = 0; third = 0; reason = PresentationReason.None;
    } else if (fact.kind === PresentationFactKind.ListenerFailed) {
      reason = PresentationReason.None; first = 0; second = 0; third = 0;
    } else if (fact.kind === PresentationFactKind.MediaHealthy) {
      flags = fact.primary ? EVENT_FLAG_PRIMARY : 0;
    }

    const raw: Uint8Array = new Uint8Array(EVENT_SIZE);
    const view: DataView = byteView(raw);
    view.setUint32(0, EVENT_SIZE, true);
    view.setUint32(4, API_VERSION, true);
    view.setUint32(8, fact.kind, true);
    view.setUint32(12, reason, true);
    view.setUint32(16, first, true);
    view.setUint32(20, second, true);
    view.setUint32(24, third, true);
    view.setUint32(28, flags, true);
    writeU64(view, 32, fact.generation);
    writeU64(view, 40, fact.revision);
    return raw;
  }

  private decodeUpdate(raw: Uint8Array): ReceiverPresentationUpdate {
    if (raw.length !== UPDATE_SIZE) { throw new Error('invalid Rust presentation update size'); }
    const view: DataView = byteView(raw);
    const accepted: number = view.getUint32(8, true);
    const changed: number = view.getUint32(12, true);
    const rejection: number = view.getUint32(16, true);
    if (view.getUint32(0, true) !== UPDATE_SIZE || view.getUint32(4, true) !== API_VERSION ||
        accepted > 1 || changed > 1 || rejection > 6 || view.getUint32(20, true) !== 0) {
      throw new Error('invalid Rust presentation update');
    }
    return {
      accepted: accepted === 1,
      changed: changed === 1,
      rejection: rejection,
      snapshot: this.decodeSnapshot(raw, 24),
    };
  }

  private decodeSnapshot(raw: Uint8Array, offset: number): ReceiverPresentationSnapshot {
    if (raw.length < offset + SNAPSHOT_SIZE) {
      throw new Error('invalid Rust presentation snapshot size');
    }
    const view: DataView = byteView(raw);
    const phase: number = view.getUint32(offset + 8, true);
    const control: number = view.getUint32(offset + 12, true);
    const tone: number = view.getUint32(offset + 16, true);
    const reason: number = view.getUint32(offset + 20, true);
    const action: number = view.getUint32(offset + 24, true);
    const noticeReason: number = view.getUint32(offset + 28, true);
    const noticeAction: number = view.getUint32(offset + 32, true);
    const projection: number = view.getUint32(offset + 36, true);
    const mediaPhase: number = view.getUint32(offset + 40, true);
    const bottleneck: number = view.getUint32(offset + 44, true);
    const fatalReason: number = view.getUint32(offset + 48, true);
    const flags: number = view.getUint32(offset + 52, true);
    if (view.getUint32(offset, true) !== SNAPSHOT_SIZE ||
        view.getUint32(offset + 4, true) !== API_VERSION ||
        phase < ReceiverPhase.Idle || phase > ReceiverPhase.Failed ||
        control < ControlOwnership.Unavailable || control > ControlOwnership.Releasing ||
        tone < PresentationTone.Neutral || tone > PresentationTone.Failure ||
        reason < PresentationReason.None || reason > PresentationReason.ApprovalRejected ||
        action < PresentationAutoAction.None || action > PresentationAutoAction.ResumeListening ||
        noticeReason < PresentationReason.None ||
        noticeReason > PresentationReason.ApprovalRejected ||
        noticeAction < PresentationAutoAction.None ||
        noticeAction > PresentationAutoAction.ResumeListening ||
        projection < ReceiverProjectionMode.Extend || projection > ReceiverProjectionMode.Primary ||
        mediaPhase < ReceiverMediaProgressPhase.AwaitingAnchor ||
        mediaPhase > ReceiverMediaProgressPhase.Fatal ||
        bottleneck < ReceiverMediaBottleneck.None || bottleneck > ReceiverMediaBottleneck.Fatal ||
        fatalReason < ReceiverMediaFatalReason.None ||
        fatalReason > ReceiverMediaFatalReason.Internal ||
        (flags & ~SNAPSHOT_FLAGS) !== 0 || view.getUint32(offset + 84, true) !== 0 ||
        readU64(view, offset + 88) !== 0 || readU64(view, offset + 96) !== 0 ||
        readU64(view, offset + 104) !== 0) {
      throw new Error('invalid Rust presentation snapshot');
    }
    return {
      phase: phase as ReceiverPhase,
      control: control as ControlOwnership,
      tone: tone as PresentationTone,
      reason: reason as PresentationReason,
      autoAction: action as PresentationAutoAction,
      noticeReason: noticeReason as PresentationReason,
      noticeAction: noticeAction as PresentationAutoAction,
      projection: projection as ReceiverProjectionMode,
      mediaProgressPhase: mediaPhase as ReceiverMediaProgressPhase,
      mediaBottleneck: bottleneck as ReceiverMediaBottleneck,
      mediaFatalReason: fatalReason as ReceiverMediaFatalReason,
      generation: readU64(view, offset + 56),
      progressRevision: readU64(view, offset + 64),
      videoWidth: view.getUint32(offset + 72, true),
      videoHeight: view.getUint32(offset + 76, true),
      retryDelayMs: view.getUint32(offset + 80, true),
      listenerReady: (flags & 1) !== 0,
      anchorDecoded: (flags & 2) !== 0,
      anchorPresented: (flags & 4) !== 0,
      showsVideo: (flags & 8) !== 0,
      outputPathKnown: (flags & 16) !== 0,
      softwareVideoPath: (flags & 32) !== 0,
      inputReturnSupported: (flags & 64) !== 0,
    };
  }
}

function byteView(raw: Uint8Array): DataView {
  return new DataView(raw.buffer, raw.byteOffset, raw.byteLength);
}

function exactU32(value: number): boolean {
  return Number.isFinite(value) && Math.floor(value) === value && value >= 0 && value <= 0xffffffff;
}

function exactId(value: number, allowZero: boolean): boolean {
  return Number.isFinite(value) && Math.floor(value) === value &&
    value >= (allowZero ? 0 : 1) && value <= MAX_SAFE_INTEGER;
}

function writeU64(view: DataView, offset: number, value: number): void {
  if (!exactId(value, true)) { throw new Error('invalid presentation u64'); }
  const high: number = Math.floor(value / U32_BASE);
  view.setUint32(offset, value - high * U32_BASE, true);
  view.setUint32(offset + 4, high, true);
}

function readU64(view: DataView, offset: number): number {
  const value: number = view.getUint32(offset + 4, true) * U32_BASE +
    view.getUint32(offset, true);
  if (!exactId(value, true)) { throw new Error('presentation u64 exceeds exact range'); }
  return value;
}
