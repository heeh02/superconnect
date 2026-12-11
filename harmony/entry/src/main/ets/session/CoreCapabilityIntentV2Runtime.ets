import sc from 'libsuperconnect.so';
import type { CoreCapabilityIntentV2Handle } from 'libsuperconnect.so';
import {
  CAPABILITY_INTENT_V2_VERSION, INTENT_INPUT_MASK, INTENT_KNOWN_MASK, INTENT_ROLE_MASK,
  INTENT_SINK_MASK, INTENT_SOURCE_MASK, INTENT_TOPOLOGY_MASK, INTENT_TRANSPORT_MASK,
  CoreIntentV2EffectKind, CoreIntentV2EventKind, CoreIntentV2Input, CoreIntentV2Reason,
  CoreIntentV2MessageKind, CoreIntentV2Role, CoreIntentV2Side, CoreIntentV2Sink, CoreIntentV2Source,
  CoreIntentV2Topology, CoreIntentV2Transport,
} from './CoreCapabilityIntentV2Contract';
import type {
  CoreIntentV2Binding, CoreIntentV2Config, CoreIntentV2Effect, CoreIntentV2Event,
  CoreIntentV2Message, CoreIntentV2Resolved, CoreIntentV2Snapshot,
} from './CoreCapabilityIntentV2Contract';

const CONFIG_SIZE: number = 48;
const EVENT_SIZE: number = 40;
const EFFECT_SIZE: number = 72;
const SNAPSHOT_SIZE: number = 64;
const MAX_EFFECTS: number = 3;
const U32_BASE: number = 4294967296;
const MAX_SAFE_INTEGER: number = 9007199254740991;

function isU64(value: number, allowZero: boolean = false): boolean {
  return Number.isFinite(value) && Number.isSafeInteger(value) &&
    value >= (allowZero ? 0 : 1) && value <= MAX_SAFE_INTEGER;
}

function writeU64(view: DataView, offset: number, value: number): void {
  if (!isU64(value, true)) { throw new Error('invalid capability intent v2 u64'); }
  const high: number = Math.floor(value / U32_BASE);
  view.setUint32(offset, value - high * U32_BASE, true);
  view.setUint32(offset + 4, high, true);
}

function readU64(view: DataView, offset: number): number {
  const value: number = view.getUint32(offset, true) + view.getUint32(offset + 4, true) * U32_BASE;
  if (!isU64(value, true)) { throw new Error('capability intent v2 u64 exceeds exact range'); }
  return value;
}

function between(value: number, low: number, high: number): boolean {
  return Number.isInteger(value) && value >= low && value <= high;
}

function validResolved(value: CoreIntentV2Resolved): boolean {
  return between(value.localRole, CoreIntentV2Role.Source, CoreIntentV2Role.Relay) &&
    between(value.sourceTopology, CoreIntentV2Source.Extend, CoreIntentV2Source.Application) &&
    between(value.sinkPresentation, CoreIntentV2Sink.Windowed,
      CoreIntentV2Sink.PictureInPicture) &&
    between(value.inputPolicy, CoreIntentV2Input.ViewOnly, CoreIntentV2Input.RequestControl) &&
    between(value.transportPreference, CoreIntentV2Transport.Reliable,
      CoreIntentV2Transport.Automatic) &&
    between(value.topology, CoreIntentV2Topology.Direct, CoreIntentV2Topology.Relayed) &&
    (value.localRole !== CoreIntentV2Role.Relay || value.topology === CoreIntentV2Topology.Relayed);
}

function validProfile(bits: number): boolean {
  if (!isU64(bits, true) || bits > INTENT_KNOWN_MASK) { return false; }
  const known: number[] = [1, 2, 4, 2 ** 8, 2 ** 9, 2 ** 10, 2 ** 11,
    2 ** 16, 2 ** 17, 2 ** 18, 2 ** 24, 2 ** 25, 2 ** 26,
    2 ** 32, 2 ** 33, 2 ** 34, 2 ** 40, 2 ** 41, 2 ** 42];
  let remainder: number = bits;
  for (const bit of known) {
    if (Math.floor(remainder / bit) % 2 === 1) { remainder -= bit; }
  }
  const any = (mask: number): boolean => {
    for (const bit of known) {
      if (bit <= mask && Math.floor(mask / bit) % 2 === 1 &&
          Math.floor(bits / bit) % 2 === 1) { return true; }
    }
    return false;
  };
  return remainder === 0 && any(INTENT_ROLE_MASK) && any(INTENT_SOURCE_MASK) &&
    any(INTENT_SINK_MASK) && any(INTENT_INPUT_MASK) && any(INTENT_TRANSPORT_MASK) &&
    any(INTENT_TOPOLOGY_MASK);
}

function resolved(view: DataView, offset: number): CoreIntentV2Resolved {
  const value: CoreIntentV2Resolved = {
    localRole: view.getUint8(offset) as CoreIntentV2Role,
    sourceTopology: view.getUint8(offset + 1) as CoreIntentV2Source,
    sinkPresentation: view.getUint8(offset + 2) as CoreIntentV2Sink,
    inputPolicy: view.getUint8(offset + 3) as CoreIntentV2Input,
    transportPreference: view.getUint8(offset + 4) as CoreIntentV2Transport,
    topology: view.getUint8(offset + 5) as CoreIntentV2Topology,
  };
  if (!validResolved(value)) { throw new Error('invalid capability intent v2 axes'); }
  return value;
}

function sameResolved(left: CoreIntentV2Resolved, right: CoreIntentV2Resolved): boolean {
  return left.localRole === right.localRole && left.sourceTopology === right.sourceTopology &&
    left.sinkPresentation === right.sinkPresentation && left.inputPolicy === right.inputPolicy &&
    left.transportPreference === right.transportPreference && left.topology === right.topology;
}

/** Exact C-ABI codec for the active v2 reducer. */
export class CoreCapabilityIntentV2Runtime {
  private handle: CoreCapabilityIntentV2Handle | null = null;
  private readonly config: CoreIntentV2Config;

  constructor(config: CoreIntentV2Config) {
    this.config = config;
    try {
      if (sc.coreCapabilityIntentV2AbiVersion() !== CAPABILITY_INTENT_V2_VERSION) { return; }
      this.handle = sc.coreCapabilityIntentV2New(this.encodeConfig(config));
    } catch (e) { this.handle = null; }
  }

  isAvailable(): boolean { return this.handle !== null; }

  apply(event: CoreIntentV2Event): CoreIntentV2Effect[] {
    const handle: CoreCapabilityIntentV2Handle | null = this.handle;
    if (handle === null) { throw new Error('Rust capability intent v2 unavailable'); }
    return this.decodeEffects(sc.coreCapabilityIntentV2Apply(handle, this.encodeEvent(event)));
  }

  snapshot(): CoreIntentV2Snapshot {
    const handle: CoreCapabilityIntentV2Handle | null = this.handle;
    if (handle === null) { throw new Error('Rust capability intent v2 unavailable'); }
    const raw: Uint8Array = sc.coreCapabilityIntentV2Snapshot(handle);
    if (raw.length !== SNAPSHOT_SIZE) { throw new Error('invalid capability intent v2 snapshot size'); }
    const view: DataView = new DataView(raw.buffer, raw.byteOffset, raw.byteLength);
    if (view.getUint32(0, true) !== SNAPSHOT_SIZE ||
        view.getUint32(4, true) !== CAPABILITY_INTENT_V2_VERSION ||
        readU64(view, 8) !== this.config.generation ||
        readU64(view, 16) !== this.config.productCapabilities ||
        readU64(view, 24) !== this.config.peerCapabilities ||
        readU64(view, 56) !== 0) {
      throw new Error('invalid capability intent v2 snapshot');
    }
    for (let offset: number = 49; offset <= 55; offset += 1) {
      if (view.getUint8(offset) !== 0) { throw new Error('invalid capability intent v2 snapshot'); }
    }
    const hasBinding: number = view.getUint8(34); const negotiated: number = view.getUint8(35);
    if (view.getUint8(32) !== this.config.side ||
        view.getUint8(33) !== this.config.desiredPeerRole ||
        (hasBinding !== 0 && hasBinding !== 1) || (negotiated !== 0 && negotiated !== 1) ||
        (hasBinding === 0 && negotiated !== 0)) {
      throw new Error('invalid capability intent v2 snapshot flags');
    }
    const snapshotAxes: CoreIntentV2Resolved = resolved(view, 36);
    if (!sameResolved(snapshotAxes, this.config)) {
      throw new Error('capability intent v2 snapshot changed resolved intent');
    }
    const result: CoreIntentV2Snapshot = {
      generation: this.config.generation, productCapabilities: this.config.productCapabilities,
      peerCapabilities: this.config.peerCapabilities, side: view.getUint8(32) as CoreIntentV2Side,
      desiredPeerRole: view.getUint8(33) as CoreIntentV2Role, hasBinding: hasBinding === 1,
      localRole: snapshotAxes.localRole, sourceTopology: snapshotAxes.sourceTopology,
      sinkPresentation: snapshotAxes.sinkPresentation, inputPolicy: snapshotAxes.inputPolicy,
      transportPreference: snapshotAxes.transportPreference, topology: snapshotAxes.topology,
    };
    if (hasBinding === 1) {
      const bindingAxes: CoreIntentV2Resolved = resolved(view, 42);
      result.binding = this.binding(bindingAxes, view.getUint8(48), negotiated);
      if (!between(result.binding.peerRole, CoreIntentV2Role.Source, CoreIntentV2Role.Relay)) {
        throw new Error('invalid capability intent v2 binding peer');
      }
    } else {
      for (let offset: number = 42; offset <= 48; offset += 1) {
        if (view.getUint8(offset) !== 0) { throw new Error('invalid empty v2 binding'); }
      }
    }
    return result;
  }

  dispose(): void {
    const handle: CoreCapabilityIntentV2Handle | null = this.handle;
    this.handle = null;
    if (handle !== null) { try { sc.coreCapabilityIntentV2Free(handle); } catch (e) {} }
  }

  private encodeConfig(config: CoreIntentV2Config): Uint8Array {
    if (!isU64(config.generation) || !validProfile(config.productCapabilities) ||
        !validProfile(config.peerCapabilities) || !validResolved(config) ||
        !between(config.side, CoreIntentV2Side.Offerer, CoreIntentV2Side.Selector) ||
        !between(config.desiredPeerRole, CoreIntentV2Role.Source, CoreIntentV2Role.Relay)) {
      throw new Error('invalid capability intent v2 configuration');
    }
    const raw: Uint8Array = new Uint8Array(CONFIG_SIZE); const view: DataView = new DataView(raw.buffer);
    view.setUint32(0, CONFIG_SIZE, true); view.setUint32(4, CAPABILITY_INTENT_V2_VERSION, true);
    writeU64(view, 8, config.generation); writeU64(view, 16, config.productCapabilities);
    writeU64(view, 24, config.peerCapabilities); view.setUint8(32, config.side);
    view.setUint8(33, config.desiredPeerRole); this.writeResolved(view, 34, config);
    return raw;
  }

  private encodeEvent(event: CoreIntentV2Event): Uint8Array {
    const raw: Uint8Array = new Uint8Array(EVENT_SIZE); const view: DataView = new DataView(raw.buffer);
    view.setUint32(0, EVENT_SIZE, true); view.setUint32(4, CAPABILITY_INTENT_V2_VERSION, true);
    writeU64(view, 8, this.config.generation); view.setUint8(18, event.kind);
    if (event.kind === CoreIntentV2EventKind.PeerHello) {
      if (event.peerVersion !== undefined) {
        if (!between(event.peerVersion, 0, 0xffff)) { throw new Error('invalid v2 peer version'); }
        view.setUint16(16, event.peerVersion, true); view.setUint8(19, 1);
      }
      return raw;
    }
    const message: CoreIntentV2Message | undefined = event.message;
    if (message === undefined || message.kind + 1 !== event.kind ||
        message.generation !== this.config.generation ||
        !between(message.version, 0, 0xffff) || !validResolved(message) ||
        !between(message.offererRole, CoreIntentV2Role.Source, CoreIntentV2Role.Relay) ||
        !between(message.selectorRole, CoreIntentV2Role.Source, CoreIntentV2Role.Relay) ||
        message.projection !== message.sourceTopology ||
        message.transport !== message.transportPreference) {
      throw new Error('invalid capability intent v2 message event');
    }
    view.setUint16(16, message.version, true); view.setUint8(19, 1);
    view.setUint8(20, message.offererRole); view.setUint8(21, message.selectorRole);
    view.setUint8(22, message.projection); view.setUint8(23, message.transport);
    this.writeResolved(view, 24, message); return raw;
  }

  private decodeEffects(raw: Uint8Array): CoreIntentV2Effect[] {
    if (raw.length % EFFECT_SIZE !== 0 || raw.length > EFFECT_SIZE * MAX_EFFECTS) {
      throw new Error('invalid capability intent v2 effect batch');
    }
    const output: CoreIntentV2Effect[] = [];
    for (let offset: number = 0; offset < raw.length; offset += EFFECT_SIZE) {
      const view: DataView = new DataView(raw.buffer, raw.byteOffset + offset, EFFECT_SIZE);
      const kind: number = view.getUint8(38); const reason: number = view.getUint8(39);
      const reasonValid: boolean = kind <= CoreIntentV2EffectKind.Connected ?
        reason === CoreIntentV2Reason.None :
        (kind === CoreIntentV2EffectKind.Rejected ?
          between(reason, CoreIntentV2Reason.OutOfOrder, CoreIntentV2Reason.StaleGeneration) :
          between(reason, CoreIntentV2Reason.UnsupportedVersion,
            CoreIntentV2Reason.LegacyIntentMismatch));
      if (view.getUint32(0, true) !== EFFECT_SIZE ||
          view.getUint32(4, true) !== CAPABILITY_INTENT_V2_VERSION ||
          readU64(view, 8) !== this.config.generation || view.getUint8(47) !== 0 ||
          view.getUint32(60, true) !== 0 || readU64(view, 64) !== 0 ||
          !between(kind, CoreIntentV2EffectKind.SendOffer, CoreIntentV2EffectKind.Fatal) ||
          !between(reason, CoreIntentV2Reason.None, CoreIntentV2Reason.LegacyIntentMismatch) ||
          !reasonValid) {
        throw new Error('invalid capability intent v2 effect');
      }
      const effect: CoreIntentV2Effect = {
        kind: kind as CoreIntentV2EffectKind, reason: reason as CoreIntentV2Reason,
      };
      if (kind <= CoreIntentV2EffectKind.SendCommit) { effect.message = this.decodeMessage(view, kind); }
      if (kind === CoreIntentV2EffectKind.Committed || kind === CoreIntentV2EffectKind.Connected) {
        const axes: CoreIntentV2Resolved = resolved(view, 48);
        const peerRole: number = view.getUint8(43); const negotiated: number = view.getUint8(46);
        if (view.getUint8(42) !== axes.localRole || view.getUint8(44) !== axes.sourceTopology ||
            view.getUint8(45) !== axes.transportPreference ||
            !between(peerRole, CoreIntentV2Role.Source, CoreIntentV2Role.Relay) ||
            (negotiated !== 0 && negotiated !== 1)) {
          throw new Error('invalid capability intent v2 binding');
        }
        effect.binding = this.binding(axes, peerRole, negotiated);
      }
      output.push(effect);
    }
    return output;
  }

  private decodeMessage(view: DataView, effectKind: number): CoreIntentV2Message {
    const axes: CoreIntentV2Resolved = resolved(view, 48);
    const version: number = view.getUint16(32, true); const offerer: number = view.getUint8(40);
    const selector: number = view.getUint8(41); const projection: number = view.getUint8(44);
    const transport: number = view.getUint8(45);
    if (version !== CAPABILITY_INTENT_V2_VERSION ||
        !between(offerer, CoreIntentV2Role.Source, CoreIntentV2Role.Relay) ||
        !between(selector, CoreIntentV2Role.Source, CoreIntentV2Role.Relay) ||
        projection !== axes.sourceTopology || transport !== axes.transportPreference) {
      throw new Error('invalid capability intent v2 outbound message');
    }
    return { kind: effectKind as CoreIntentV2MessageKind, generation: this.config.generation,
      version: version, offererRole: offerer as CoreIntentV2Role,
      selectorRole: selector as CoreIntentV2Role, projection: projection as CoreIntentV2Source,
      transport: transport as CoreIntentV2Transport, localRole: axes.localRole,
      sourceTopology: axes.sourceTopology, sinkPresentation: axes.sinkPresentation,
      inputPolicy: axes.inputPolicy, transportPreference: axes.transportPreference,
      topology: axes.topology };
  }

  private binding(axes: CoreIntentV2Resolved, peerRole: number,
                  negotiated: number): CoreIntentV2Binding {
    return { localRole: axes.localRole, sourceTopology: axes.sourceTopology,
      sinkPresentation: axes.sinkPresentation, inputPolicy: axes.inputPolicy,
      transportPreference: axes.transportPreference, topology: axes.topology,
      peerRole: peerRole as CoreIntentV2Role, negotiated: negotiated === 1 };
  }

  private writeResolved(view: DataView, offset: number, value: CoreIntentV2Resolved): void {
    view.setUint8(offset, value.localRole); view.setUint8(offset + 1, value.sourceTopology);
    view.setUint8(offset + 2, value.sinkPresentation); view.setUint8(offset + 3, value.inputPolicy);
    view.setUint8(offset + 4, value.transportPreference); view.setUint8(offset + 5, value.topology);
  }
}
