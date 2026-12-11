import sc from 'libsuperconnect.so';
import type { CoreCapabilityHandle } from 'libsuperconnect.so';
import {
  CoreCapabilityEffectKind, CoreCapabilityEventKind, CoreCapabilityMessageKind,
  CoreCapabilityProjection, CoreCapabilityReason, CoreCapabilityRole,
  CoreCapabilityTransport,
} from './CoreCapabilityContract';
import type {
  CoreCapabilityBinding, CoreCapabilityConfig, CoreCapabilityEffect,
  CoreCapabilityEvent, CoreCapabilityMessage, CoreCapabilitySnapshot,
} from './CoreCapabilityContract';

const API_VERSION: number = 1;
const CONFIG_SIZE: number = 40;
const EVENT_SIZE: number = 40;
const EFFECT_SIZE: number = 64;
const SNAPSHOT_SIZE: number = 48;
const MAX_EFFECTS: number = 3;
const U32_BASE: number = 4294967296;
const MAX_SAFE_INTEGER: number = 9007199254740991;

function isExactU64(value: number, allowZero: boolean = false): boolean {
  return Number.isFinite(value) && Math.floor(value) === value && Number.isSafeInteger(value) &&
    value >= (allowZero ? 0 : 1) && value <= MAX_SAFE_INTEGER;
}

function writeU64(view: DataView, offset: number, value: number): void {
  if (!isExactU64(value, true)) { throw new Error('invalid capability u64'); }
  const high: number = Math.floor(value / U32_BASE);
  view.setUint32(offset, value - high * U32_BASE, true);
  view.setUint32(offset + 4, high, true);
}

function readU64(view: DataView, offset: number): number {
  const value: number = view.getUint32(offset, true) + view.getUint32(offset + 4, true) * U32_BASE;
  if (!isExactU64(value, true)) { throw new Error('capability u64 exceeds exact range'); }
  return value;
}

function isRole(value: number): boolean {
  return value === CoreCapabilityRole.Host || value === CoreCapabilityRole.Receiver;
}

function isProjection(value: number): boolean {
  return value >= CoreCapabilityProjection.Extend && value <= CoreCapabilityProjection.Primary;
}

/** Active single-owner adapter; all protocol state remains behind the opaque Rust handle. */
export class CoreCapabilityRuntime {
  private handle: CoreCapabilityHandle | null = null;
  private readonly generation: number;

  constructor(config: CoreCapabilityConfig) {
    this.generation = config.generation;
    try {
      if (sc.coreCapabilityAbiVersion() !== API_VERSION) { return; }
      this.handle = sc.coreCapabilityNew(this.encodeConfig(config));
    } catch (e) { this.handle = null; }
  }

  isAvailable(): boolean { return this.handle !== null; }

  apply(event: CoreCapabilityEvent): CoreCapabilityEffect[] {
    const handle: CoreCapabilityHandle | null = this.handle;
    if (handle === null) { throw new Error('Rust capability unavailable'); }
    return this.decodeEffects(sc.coreCapabilityApply(handle, this.encodeEvent(event)));
  }

  snapshot(): CoreCapabilitySnapshot {
    const handle: CoreCapabilityHandle | null = this.handle;
    if (handle === null) { throw new Error('Rust capability unavailable'); }
    const raw: Uint8Array = sc.coreCapabilitySnapshot(handle);
    if (raw.length !== SNAPSHOT_SIZE) { throw new Error('invalid capability snapshot size'); }
    const view: DataView = new DataView(raw.buffer, raw.byteOffset, raw.byteLength);
    if (view.getUint32(0, true) !== SNAPSHOT_SIZE || view.getUint32(4, true) !== API_VERSION ||
        readU64(view, 40) !== 0) { throw new Error('invalid capability snapshot'); }
    const hasBinding: number = view.getUint8(29);
    if (hasBinding !== 0 && hasBinding !== 1) { throw new Error('invalid capability binding flag'); }
    const result: CoreCapabilitySnapshot = {
      generation: readU64(view, 8), authorizedCapabilities: readU64(view, 16),
      hasBinding: hasBinding === 1,
    };
    if (hasBinding === 1) {
      const local: number = view.getUint8(30); const peer: number = view.getUint8(31);
      const projection: number = view.getUint8(32); const transport: number = view.getUint8(33);
      const negotiated: number = view.getUint8(34);
      if (!isRole(local) || !isRole(peer) || !isProjection(projection) ||
          transport !== CoreCapabilityTransport.Tcp || (negotiated !== 0 && negotiated !== 1)) {
        throw new Error('invalid capability snapshot binding');
      }
      result.binding = { localRole: local as CoreCapabilityRole, peerRole: peer as CoreCapabilityRole,
        projection: projection as CoreCapabilityProjection,
        transport: transport as CoreCapabilityTransport, negotiated: negotiated === 1 };
    }
    return result;
  }

  dispose(): void {
    const handle: CoreCapabilityHandle | null = this.handle;
    this.handle = null;
    if (handle !== null) { try { sc.coreCapabilityFree(handle); } catch (e) {} }
  }

  private encodeConfig(config: CoreCapabilityConfig): Uint8Array {
    if (!isExactU64(config.generation) || !isExactU64(config.authorizedCapabilities, true)) {
      throw new Error('invalid capability configuration');
    }
    const raw: Uint8Array = new Uint8Array(CONFIG_SIZE);
    const view: DataView = new DataView(raw.buffer);
    view.setUint32(0, CONFIG_SIZE, true); view.setUint32(4, API_VERSION, true);
    writeU64(view, 8, config.generation); writeU64(view, 16, config.authorizedCapabilities);
    view.setUint8(24, config.side); view.setUint8(25, config.localRole);
    view.setUint8(26, config.desiredPeerRole); view.setUint8(27, config.projection);
    view.setUint8(28, config.transport);
    return raw;
  }

  private encodeEvent(event: CoreCapabilityEvent): Uint8Array {
    const raw: Uint8Array = new Uint8Array(EVENT_SIZE);
    const view: DataView = new DataView(raw.buffer);
    view.setUint32(0, EVENT_SIZE, true); view.setUint32(4, API_VERSION, true);
    writeU64(view, 8, this.generation); view.setUint8(26, event.kind);
    if (event.kind === CoreCapabilityEventKind.PeerHello) {
      if (event.peerVersion !== undefined) {
        if (Math.floor(event.peerVersion) !== event.peerVersion ||
            event.peerVersion < 0 || event.peerVersion > 0xffff) {
          throw new Error('invalid peer capability version');
        }
        view.setUint16(24, event.peerVersion, true); view.setUint8(27, 1);
      }
      return raw;
    }
    const message: CoreCapabilityMessage | undefined = event.message;
    if (message === undefined || message.kind + 1 !== event.kind ||
        !isExactU64(message.generation) || !isExactU64(message.capabilities, true)) {
      throw new Error('invalid capability message event');
    }
    writeU64(view, 8, message.generation); writeU64(view, 16, message.capabilities);
    view.setUint16(24, message.version, true); view.setUint8(27, 1);
    view.setUint8(28, message.offererRole); view.setUint8(29, message.selectorRole);
    view.setUint8(30, message.projection); view.setUint8(31, message.transport);
    return raw;
  }

  private decodeEffects(raw: Uint8Array): CoreCapabilityEffect[] {
    if (raw.length % EFFECT_SIZE !== 0 || raw.length > EFFECT_SIZE * MAX_EFFECTS) {
      throw new Error('invalid capability effect batch');
    }
    const effects: CoreCapabilityEffect[] = [];
    for (let offset: number = 0; offset < raw.length; offset += EFFECT_SIZE) {
      const view: DataView = new DataView(raw.buffer, raw.byteOffset + offset, EFFECT_SIZE);
      const kind: number = view.getUint8(46); const reason: number = view.getUint8(47);
      if (view.getUint32(0, true) !== EFFECT_SIZE || view.getUint32(4, true) !== API_VERSION ||
          readU64(view, 8) !== this.generation || view.getUint32(60, true) !== 0 ||
          kind < CoreCapabilityEffectKind.SendOffer || kind > CoreCapabilityEffectKind.Fatal ||
          reason < CoreCapabilityReason.None || reason > CoreCapabilityReason.CommitMismatch) {
        throw new Error('invalid capability effect');
      }
      const effect: CoreCapabilityEffect = {
        kind: kind as CoreCapabilityEffectKind, reason: reason as CoreCapabilityReason,
      };
      if (kind <= CoreCapabilityEffectKind.SendCommit) { effect.message = this.message(view, kind); }
      if (kind === CoreCapabilityEffectKind.Committed || kind === CoreCapabilityEffectKind.Connected) {
        effect.binding = this.binding(view, 51);
      }
      effects.push(effect);
    }
    return effects;
  }

  private message(view: DataView, effectKind: number): CoreCapabilityMessage {
    const offerer: number = view.getUint8(49); const selector: number = view.getUint8(50);
    const projection: number = view.getUint8(55); const transport: number = view.getUint8(58);
    if (!isRole(offerer) || !isRole(selector) || !isProjection(projection) ||
        transport !== CoreCapabilityTransport.Tcp) { throw new Error('invalid outbound capability'); }
    return {
      kind: effectKind as CoreCapabilityMessageKind, generation: readU64(view, 8),
      version: view.getUint16(40, true), capabilities: readU64(view, 16),
      offererRole: offerer as CoreCapabilityRole, selectorRole: selector as CoreCapabilityRole,
      projection: projection as CoreCapabilityProjection,
      transport: transport as CoreCapabilityTransport,
    };
  }

  private binding(view: DataView, offset: number): CoreCapabilityBinding {
    const local: number = view.getUint8(offset); const peer: number = view.getUint8(offset + 1);
    const projection: number = view.getUint8(offset + 4);
    const transport: number = view.getUint8(offset + 7); const negotiated: number = view.getUint8(offset + 8);
    if (!isRole(local) || !isRole(peer) || !isProjection(projection) ||
        transport !== CoreCapabilityTransport.Tcp || (negotiated !== 0 && negotiated !== 1)) {
      throw new Error('invalid capability binding');
    }
    return { localRole: local as CoreCapabilityRole, peerRole: peer as CoreCapabilityRole,
      projection: projection as CoreCapabilityProjection,
      transport: transport as CoreCapabilityTransport, negotiated: negotiated === 1 };
  }
}
