const ABI_VERSION: number = 1;
const CONFIG_SIZE: number = 32;
const EVENT_SIZE: number = 56;
const EFFECT_SIZE: number = 72;
const SNAPSHOT_SIZE: number = 384;
const WIRE_RECORD_SIZE: number = 72;
const MAX_EXACT_INTEGER: number = 9007199254740991;
const U32_FACTOR: number = 4294967296;

export enum ReceiverProgressPhase {
  Unavailable = 0,
  AwaitingAnchor = 1,
  Active = 2,
  Recovering = 3,
  Fatal = 4,
}

export enum ReceiverBottleneckStage {
  None = 0,
  AwaitingAnchor = 1,
  DecoderSubmit = 2,
  DecoderOutput = 3,
  RenderCalled = 4,
  Presented = 5,
  Fatal = 6,
}

export enum ReceiverFatalReason {
  Decoder = 1,
  Renderer = 2,
  Surface = 3,
  Internal = 4,
}

enum ReceiverProgressEventKind {
  ReceiverComplete = 1,
  AwaitingAnchor = 6,
  RecoveryStarted = 7,
  Fatal = 8,
  Reset = 9,
}

export interface ReceiverProgressNative {
  coreReceiverProgressAbiVersion: () => number;
  coreReceiverProgressNowUs: () => number;
  coreReceiverProgressBegin: (config: Uint8Array) => void;
  coreReceiverProgressApply: (event: Uint8Array) => Uint8Array;
  coreReceiverProgressSnapshot: (observedAtUs: number) => Uint8Array;
  coreReceiverProgressWireEncode: (record: Uint8Array) => Uint8Array | null;
  coreReceiverProgressWireDecode: (source: Uint8Array) => Uint8Array | null;
  coreReceiverProgressClose: () => void;
}

/** Direct projection of ScReceiverProgressSnapshotV1. Presented is never inferred from renderCalled. */
export interface ReceiverProgressSnapshot {
  phase: ReceiverProgressPhase;
  fatalReason: ReceiverFatalReason | number;
  bottleneckStage: ReceiverBottleneckStage;
  trackedFrames: number;
  inFlightFrames: number;
  sessionGeneration: number;
  phaseAgeUs: number;
  latestEventAtUs: number;
  stageCounts: number[];
  latestSourceFrameIds: number[];
  lastStageLatencyUs: number[];
  maxStageLatencyUs: number[];
  ignoredCounts: number[];
  bottleneckSourceFrameId: number;
  bottleneckAgeUs: number;
  resetCount: number;
  recoveryCount: number;
  fatalCount: number;
}

/**
 * ArkTS lifecycle adapter for the one native/Rust receiver-progress owner.
 * It performs record encoding and effect execution only; native codec callbacks own decoder facts.
 */
export class CoreReceiverProgressRuntime {
  private native: ReceiverProgressNative;
  private active: boolean = false;
  private generation: number = 0;
  private nextGeneration: number = 1;
  private lastProgressFrameId: number = 0;

  constructor(native: ReceiverProgressNative) { this.native = native; }

  isAvailable(): boolean {
    try {
      return typeof this.native.coreReceiverProgressAbiVersion === 'function' &&
        typeof this.native.coreReceiverProgressNowUs === 'function' &&
        typeof this.native.coreReceiverProgressBegin === 'function' &&
        typeof this.native.coreReceiverProgressApply === 'function' &&
        typeof this.native.coreReceiverProgressSnapshot === 'function' &&
        typeof this.native.coreReceiverProgressWireEncode === 'function' &&
        typeof this.native.coreReceiverProgressWireDecode === 'function' &&
        typeof this.native.coreReceiverProgressClose === 'function' &&
        this.native.coreReceiverProgressAbiVersion() === ABI_VERSION;
    } catch (e) { return false; }
  }

  beginSession(): boolean {
    if (!this.isAvailable()) { return false; }
    return this.beginGeneration(this.allocateGeneration());
  }

  /** Exact native/Rust generation carried by decoder-stage callbacks. */
  generationValue(): number {
    return this.active ? this.generation : 0;
  }

  resetAfterFatal(): boolean {
    if (!this.active) { return false; }
    return this.beginGeneration(this.allocateGeneration());
  }

  endSession(): void {
    this.active = false;
    this.lastProgressFrameId = 0;
  }

  close(): void {
    this.active = false;
    this.generation = 0;
    this.lastProgressFrameId = 0;
    try { this.native.coreReceiverProgressClose(); } catch (e) {}
  }

  recordReceiverComplete(sourceFrameId: number, anchor: boolean): number {
    if (!this.active) { return 0; }
    const progressFrameId: number = this.progressFrameId(sourceFrameId);
    const effect: Uint8Array | null = this.apply(ReceiverProgressEventKind.ReceiverComplete,
      progressFrameId, anchor, 0);
    // Progress is observability, never media admission. Native retires RenderCalled frames with
    // ObservationEnded while no trustworthy DisplaySync proof exists; Presented remains zero.
    // Any diagnostics failure must not stop otherwise-valid AUs from reaching OH_AVCodec.
    return effect === null ? 0 : progressFrameId;
  }

  awaitingAnchor(): boolean {
    return this.applyLifecycle(ReceiverProgressEventKind.AwaitingAnchor, 0);
  }

  recoveryStarted(): boolean {
    return this.applyLifecycle(ReceiverProgressEventKind.RecoveryStarted, 0);
  }

  fatal(reason: ReceiverFatalReason): boolean {
    return this.applyLifecycle(ReceiverProgressEventKind.Fatal, reason);
  }

  snapshot(): ReceiverProgressSnapshot | null {
    if (!this.active) { return null; }
    try {
      const bytes: Uint8Array = this.native.coreReceiverProgressSnapshot(this.nowUs());
      return ReceiverProgressRecordCodec.decodeSnapshot(bytes);
    } catch (e) { return null; }
  }

  wire(snapshot: ReceiverProgressSnapshot, decoderGeneration: number,
       awaitingKeyframe: boolean): Uint8Array | null {
    try {
      return this.native.coreReceiverProgressWireEncode(
        ReceiverProgressRecordCodec.wire(snapshot, decoderGeneration, awaitingKeyframe));
    } catch (e) { return null; }
  }

  private beginGeneration(generation: number): boolean {
    try {
      this.native.coreReceiverProgressBegin(
        ReceiverProgressRecordCodec.config(generation, this.nowUs()));
      this.generation = generation;
      this.active = true;
      this.lastProgressFrameId = 0;
      return true;
    } catch (e) {
      this.active = false;
      return false;
    }
  }

  private allocateGeneration(): number {
    const value: number = this.nextGeneration;
    this.nextGeneration = value >= 0xffffffff ? 1 : value + 1;
    return value;
  }

  private progressFrameId(sourceFrameId: number): number {
    const valid: boolean = exactUInt(sourceFrameId) && sourceFrameId > this.lastProgressFrameId;
    const value: number = valid ? sourceFrameId : this.lastProgressFrameId + 1;
    this.lastProgressFrameId = value;
    return value;
  }

  private applyLifecycle(kind: ReceiverProgressEventKind, fatalReason: number): boolean {
    const effect: Uint8Array | null = this.apply(kind, 0, false, fatalReason);
    return effect !== null && !this.effectIgnored(effect);
  }

  private apply(kind: ReceiverProgressEventKind, sourceFrameId: number,
                anchor: boolean, fatalReason: number): Uint8Array | null {
    if (!this.active || this.generation <= 0) { return null; }
    try {
      const effect: Uint8Array = this.native.coreReceiverProgressApply(
        ReceiverProgressRecordCodec.event(kind, this.generation, sourceFrameId,
          this.nowUs(), anchor, fatalReason));
      return effect.length === EFFECT_SIZE ? effect : null;
    } catch (e) { return null; }
  }

  private effectIgnored(effect: Uint8Array): boolean {
    return new DataView(effect.buffer, effect.byteOffset, effect.byteLength).getUint32(8, true) === 4;
  }

  private nowUs(): number {
    const value: number = this.native.coreReceiverProgressNowUs();
    if (!exactUInt(value) || value <= 0) { throw new Error('invalid receiver progress clock'); }
    return value;
  }
}

export class ReceiverProgressRecordCodec {
  static wire(snapshot: ReceiverProgressSnapshot, decoderGeneration: number,
              awaitingKeyframe: boolean): Uint8Array {
    if (!exactUInt(snapshot.sessionGeneration) || snapshot.sessionGeneration <= 0 ||
        snapshot.sessionGeneration > 0xffffffff || !exactUInt(decoderGeneration) ||
        decoderGeneration <= 0 || snapshot.stageCounts.length < 4 ||
        snapshot.latestSourceFrameIds.length < 4) {
      throw new Error('invalid receiver progress wire record');
    }
    const bytes: Uint8Array = new Uint8Array(WIRE_RECORD_SIZE);
    const view: DataView = byteView(bytes);
    view.setUint32(0, WIRE_RECORD_SIZE, true); view.setUint32(4, ABI_VERSION, true);
    view.setUint32(8, snapshot.sessionGeneration, true);
    view.setUint32(12, awaitingKeyframe ? 1 : 0, true);
    writeU64(view, 16, decoderGeneration);
    for (let index: number = 0; index < 4; index += 1) {
      writeU64(view, 24 + index * 8, snapshot.stageCounts[index]);
      const frameId: number = snapshot.latestSourceFrameIds[index];
      if (!exactUInt(frameId) || frameId > 0xffffffff) {
        throw new Error('invalid receiver progress frame identity');
      }
      view.setUint32(56 + index * 4, frameId, true);
    }
    return bytes;
  }

  static config(generation: number, startedAtUs: number): Uint8Array {
    const bytes: Uint8Array = new Uint8Array(CONFIG_SIZE);
    const view: DataView = byteView(bytes);
    view.setUint32(0, CONFIG_SIZE, true); view.setUint32(4, ABI_VERSION, true);
    view.setUint32(8, 64, true); writeU64(view, 16, generation); writeU64(view, 24, startedAtUs);
    return bytes;
  }

  static event(kind: number, generation: number, sourceFrameId: number, observedAtUs: number,
               anchor: boolean = false, fatalReason: number = 0): Uint8Array {
    const bytes: Uint8Array = new Uint8Array(EVENT_SIZE);
    const view: DataView = byteView(bytes);
    view.setUint32(0, EVENT_SIZE, true); view.setUint32(4, ABI_VERSION, true);
    view.setUint32(8, kind, true); view.setUint32(12, anchor ? 1 : 0, true);
    view.setUint32(16, fatalReason, true); writeU64(view, 24, generation);
    writeU64(view, 32, sourceFrameId); writeU64(view, 40, observedAtUs);
    return bytes;
  }

  static decodeSnapshot(bytes: Uint8Array): ReceiverProgressSnapshot | null {
    if (bytes.length !== SNAPSHOT_SIZE) { return null; }
    const view: DataView = byteView(bytes);
    if (view.getUint32(0, true) !== SNAPSHOT_SIZE || view.getUint32(4, true) !== ABI_VERSION) {
      return null;
    }
    return {
      phase: view.getUint32(8, true) as ReceiverProgressPhase,
      fatalReason: view.getUint32(12, true),
      bottleneckStage: view.getUint32(16, true) as ReceiverBottleneckStage,
      trackedFrames: view.getUint32(20, true), inFlightFrames: view.getUint32(24, true),
      sessionGeneration: readU64(view, 32), phaseAgeUs: readU64(view, 48),
      latestEventAtUs: readU64(view, 56), stageCounts: readU64s(view, 64, 5),
      latestSourceFrameIds: readU64s(view, 104, 5),
      lastStageLatencyUs: readU64s(view, 184, 4), maxStageLatencyUs: readU64s(view, 216, 4),
      ignoredCounts: readU64s(view, 248, 9), bottleneckSourceFrameId: readU64(view, 320),
      bottleneckAgeUs: readU64(view, 336), resetCount: readU64(view, 344),
      recoveryCount: readU64(view, 352), fatalCount: readU64(view, 360),
    };
  }
}

function byteView(bytes: Uint8Array): DataView {
  return new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
}

function writeU64(view: DataView, offset: number, value: number): void {
  if (!exactUInt(value)) { throw new Error('non-exact receiver progress integer'); }
  view.setUint32(offset, value % U32_FACTOR, true);
  view.setUint32(offset + 4, Math.floor(value / U32_FACTOR), true);
}

function readU64(view: DataView, offset: number): number {
  return view.getUint32(offset, true) + view.getUint32(offset + 4, true) * U32_FACTOR;
}

function readU64s(view: DataView, offset: number, count: number): number[] {
  const values: number[] = [];
  for (let index: number = 0; index < count; index += 1) {
    values.push(readU64(view, offset + index * 8));
  }
  return values;
}

function exactUInt(value: number): boolean {
  return Number.isFinite(value) && Math.floor(value) === value && value >= 0 &&
    value <= MAX_EXACT_INTEGER;
}
