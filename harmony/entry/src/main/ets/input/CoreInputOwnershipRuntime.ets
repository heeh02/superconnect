import sc from 'libsuperconnect.so';
import type { CoreInputOwnershipHandle } from 'libsuperconnect.so';
import {
  CoreInputKind,
  CoreInputOwnershipEffectKind,
  CoreInputOwnershipEventKind,
  CoreInputOwnershipState,
  CoreInputResetOutcome,
} from './CoreInputOwnershipContract';
import type {
  CoreInputOwnershipEffect,
  CoreInputOwnershipEvent,
  CoreInputOwnershipSnapshot,
} from './CoreInputOwnershipContract';

const API_VERSION: number = 1;
const CONFIG_SIZE: number = 24;
const EVENT_SIZE: number = 56;
const EFFECT_SIZE: number = 56;
const SNAPSHOT_SIZE: number = 24;
const MAX_EFFECTS: number = 4;
const U32_FACTOR: number = 4294967296;
const MAX_EXACT_INTEGER: number = 9007199254740991;

function exactUInt(value: number, allowZero: boolean = true): boolean {
  return Number.isFinite(value) && Math.floor(value) === value &&
    value >= (allowZero ? 0 : 1) && value <= MAX_EXACT_INTEGER;
}

function writeU64(view: DataView, offset: number, value: number): void {
  if (!exactUInt(value)) { throw new Error('non-exact input ownership integer'); }
  const high: number = Math.floor(value / U32_FACTOR);
  view.setUint32(offset, value - high * U32_FACTOR, true);
  view.setUint32(offset + 4, high, true);
}

function readU64(view: DataView, offset: number): number {
  const value: number = view.getUint32(offset, true) +
    view.getUint32(offset + 4, true) * U32_FACTOR;
  if (!exactUInt(value)) { throw new Error('input ownership integer exceeds exact range'); }
  return value;
}

function isKind(value: number): boolean {
  return value === CoreInputKind.Key || value === CoreInputKind.Pointer;
}

/** Exact-record adapter; the opaque Rust handle remains the only ownership state machine. */
export class CoreInputOwnershipRuntime {
  private handle: CoreInputOwnershipHandle | null = null;

  constructor(firstActionId: number = 1) {
    if (!exactUInt(firstActionId, false)) { return; }
    try {
      if (typeof sc.coreInputOwnershipAbiVersion !== 'function' ||
          typeof sc.coreInputOwnershipNew !== 'function' ||
          typeof sc.coreInputOwnershipApply !== 'function' ||
          typeof sc.coreInputOwnershipSnapshot !== 'function' ||
          typeof sc.coreInputOwnershipFree !== 'function' ||
          sc.coreInputOwnershipAbiVersion() !== API_VERSION) {
        return;
      }
      const config: Uint8Array = new Uint8Array(CONFIG_SIZE);
      const view: DataView = new DataView(config.buffer);
      view.setUint32(0, CONFIG_SIZE, true);
      view.setUint32(4, API_VERSION, true);
      writeU64(view, 8, firstActionId);
      this.handle = sc.coreInputOwnershipNew(config);
    } catch (e) {
      this.handle = null;
    }
  }

  isAvailable(): boolean { return this.handle !== null; }

  apply(event: CoreInputOwnershipEvent): CoreInputOwnershipEffect[] {
    const handle: CoreInputOwnershipHandle | null = this.handle;
    if (handle === null) { throw new Error('Rust input ownership unavailable'); }
    const raw: Uint8Array = sc.coreInputOwnershipApply(handle, this.encodeEvent(event));
    return this.decodeEffects(raw);
  }

  snapshot(): CoreInputOwnershipSnapshot {
    const handle: CoreInputOwnershipHandle | null = this.handle;
    if (handle === null) { throw new Error('Rust input ownership unavailable'); }
    const raw: Uint8Array = sc.coreInputOwnershipSnapshot(handle);
    if (raw.length !== SNAPSHOT_SIZE) { throw new Error('invalid Rust input ownership snapshot'); }
    const view: DataView = new DataView(raw.buffer, raw.byteOffset, raw.byteLength);
    if (view.getUint32(0, true) !== SNAPSHOT_SIZE ||
        view.getUint32(4, true) !== API_VERSION || view.getUint32(12, true) !== 0) {
      throw new Error('invalid Rust input ownership snapshot header');
    }
    const state: number = view.getUint32(8, true);
    const generation: number = readU64(view, 16);
    if (state < CoreInputOwnershipState.Local || state > CoreInputOwnershipState.Releasing ||
        (state === CoreInputOwnershipState.Local && generation !== 0) ||
        (state !== CoreInputOwnershipState.Local && generation === 0)) {
      throw new Error('invalid Rust input ownership snapshot fields');
    }
    return { state: state as CoreInputOwnershipState, activeGeneration: generation };
  }

  dispose(): void {
    const handle: CoreInputOwnershipHandle | null = this.handle;
    this.handle = null;
    if (handle === null) { return; }
    try { sc.coreInputOwnershipFree(handle); } catch (e) {}
  }

  private encodeEvent(event: CoreInputOwnershipEvent): Uint8Array {
    if (!exactUInt(event.generation, false)) { throw new Error('invalid input ownership generation'); }
    const raw: Uint8Array = new Uint8Array(EVENT_SIZE);
    const view: DataView = new DataView(raw.buffer);
    view.setUint32(0, EVENT_SIZE, true);
    view.setUint32(4, API_VERSION, true);
    view.setUint32(8, event.kind, true);
    writeU64(view, 16, event.generation);
    if (event.kind === CoreInputOwnershipEventKind.Input) {
      if (event.inputKind === undefined || !isKind(event.inputKind) ||
          event.sequence === undefined || !exactUInt(event.sequence, false)) {
        throw new Error('invalid input ownership input fact');
      }
      view.setUint32(12, event.inputKind, true);
      writeU64(view, 24, event.sequence);
    } else if (event.kind === CoreInputOwnershipEventKind.DriverReady ||
               event.kind === CoreInputOwnershipEventKind.DriverFailed ||
               event.kind === CoreInputOwnershipEventKind.DriverReleased) {
      if (event.driverOperationId === undefined || !exactUInt(event.driverOperationId, false)) {
        throw new Error('invalid input ownership driver fact');
      }
      writeU64(view, 32, event.driverOperationId);
    } else if (event.kind === CoreInputOwnershipEventKind.ResetSendSettled) {
      if ((event.resetOutcome !== CoreInputResetOutcome.Sent &&
           event.resetOutcome !== CoreInputResetOutcome.TransportUnavailable) ||
          event.remoteResetId === undefined || !exactUInt(event.remoteResetId, false)) {
        throw new Error('invalid input ownership reset fact');
      }
      view.setUint32(12, event.resetOutcome, true);
      writeU64(view, 40, event.remoteResetId);
    } else if (event.kind < CoreInputOwnershipEventKind.Begin ||
               event.kind > CoreInputOwnershipEventKind.ConnectionLost) {
      throw new Error('invalid input ownership event kind');
    }
    return raw;
  }

  private decodeEffects(raw: Uint8Array): CoreInputOwnershipEffect[] {
    if (raw.length % EFFECT_SIZE !== 0 || raw.length > EFFECT_SIZE * MAX_EFFECTS) {
      throw new Error('invalid Rust input ownership effect batch');
    }
    const effects: CoreInputOwnershipEffect[] = [];
    for (let offset: number = 0; offset < raw.length; offset += EFFECT_SIZE) {
      const view: DataView = new DataView(raw.buffer, raw.byteOffset + offset, EFFECT_SIZE);
      if (view.getUint32(0, true) !== EFFECT_SIZE || view.getUint32(4, true) !== API_VERSION ||
          readU64(view, 48) !== 0) {
        throw new Error('invalid Rust input ownership effect header');
      }
      const effect: CoreInputOwnershipEffect = {
        kind: view.getUint32(8, true) as CoreInputOwnershipEffectKind,
        value: view.getUint32(12, true),
        generation: readU64(view, 16),
        sequence: readU64(view, 24),
        driverOperationId: readU64(view, 32),
        remoteResetId: readU64(view, 40),
      };
      this.validateEffect(effect);
      effects.push(effect);
    }
    return effects;
  }

  private validateEffect(effect: CoreInputOwnershipEffect): void {
    const noSequence: boolean = effect.sequence === 0;
    const noDriver: boolean = effect.driverOperationId === 0;
    const noReset: boolean = effect.remoteResetId === 0;
    if (effect.kind === CoreInputOwnershipEffectKind.InstallDriver ||
        effect.kind === CoreInputOwnershipEffectKind.ReleaseDriver) {
      if (effect.value !== 0 || effect.generation === 0 || !noSequence ||
          effect.driverOperationId === 0 || !noReset) throw new Error('invalid driver effect');
    } else if (effect.kind === CoreInputOwnershipEffectKind.ForwardInput) {
      if (!isKind(effect.value) || effect.generation === 0 || effect.sequence === 0 ||
          !noDriver || !noReset) throw new Error('invalid forward effect');
    } else if (effect.kind === CoreInputOwnershipEffectKind.SendRemoteReset) {
      if (effect.value !== 0 || effect.generation === 0 || !noSequence || !noDriver ||
          effect.remoteResetId === 0) throw new Error('invalid reset effect');
    } else if (effect.kind === CoreInputOwnershipEffectKind.OwnershipChanged) {
      if (effect.value < CoreInputOwnershipState.Local ||
          effect.value > CoreInputOwnershipState.Releasing || effect.generation === 0 ||
          !noSequence || !noDriver || !noReset) throw new Error('invalid ownership effect');
    } else if (effect.kind === CoreInputOwnershipEffectKind.Fatal) {
      if (effect.value < 1 || effect.value > 3 || !noSequence || !noDriver || !noReset) {
        throw new Error('invalid fatal effect');
      }
    } else {
      throw new Error('unknown Rust input ownership effect');
    }
  }
}
