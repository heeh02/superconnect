import sc from 'libsuperconnect.so';
import {
  CAPABILITY_INTENT_V2_VERSION, CoreIntentV2Input, CoreIntentV2MessageKind, CoreIntentV2Role,
  CoreIntentV2Sink, CoreIntentV2Source, CoreIntentV2Topology, CoreIntentV2Transport,
} from './CoreCapabilityIntentV2Contract';

export interface CapabilityIntentV2Message {
  kind: CoreIntentV2MessageKind;
  generation: bigint;
  negotiationVersion: number;
  offererRole: CoreIntentV2Role;
  selectorRole: CoreIntentV2Role;
  projection: CoreIntentV2Source;
  transport: CoreIntentV2Transport;
  localRole: CoreIntentV2Role;
  sourceTopology: CoreIntentV2Source;
  sinkPresentation: CoreIntentV2Sink;
  inputPolicy: CoreIntentV2Input;
  transportPreference: CoreIntentV2Transport;
  topology: CoreIntentV2Topology;
}

const RECORD_SIZE: number = 40;
const U64_MAX: bigint = 0xffffffffffffffffn;

function between(value: number, low: number, high: number): boolean {
  return Number.isInteger(value) && value >= low && value <= high;
}

function writeGeneration(view: DataView, value: bigint): boolean {
  if (value <= 0n || value > U64_MAX) { return false; }
  view.setUint32(8, Number(value & 0xffffffffn), true);
  view.setUint32(12, Number(value >> 32n), true);
  return true;
}

function readGeneration(view: DataView): bigint | null {
  const value: bigint = BigInt(view.getUint32(8, true)) |
    (BigInt(view.getUint32(12, true)) << 32n);
  return value === 0n ? null : value;
}

function eventType(kind: CoreIntentV2MessageKind): number {
  if (kind === CoreIntentV2MessageKind.Offer) { return 2; }
  if (kind === CoreIntentV2MessageKind.Selection) { return 3; }
  if (kind === CoreIntentV2MessageKind.Commit) { return 4; }
  return 0;
}

function messageKind(type: number): CoreIntentV2MessageKind | null {
  if (type === 2) { return CoreIntentV2MessageKind.Offer; }
  if (type === 3) { return CoreIntentV2MessageKind.Selection; }
  if (type === 4) { return CoreIntentV2MessageKind.Commit; }
  return null;
}

function validFields(value: CapabilityIntentV2Message): boolean {
  return between(value.negotiationVersion, 0, 0xffff) &&
    between(value.offererRole, CoreIntentV2Role.Source, CoreIntentV2Role.Relay) &&
    between(value.selectorRole, CoreIntentV2Role.Source, CoreIntentV2Role.Relay) &&
    between(value.projection, CoreIntentV2Source.Extend, CoreIntentV2Source.Application) &&
    between(value.transport, CoreIntentV2Transport.Reliable, CoreIntentV2Transport.Automatic) &&
    between(value.localRole, CoreIntentV2Role.Source, CoreIntentV2Role.Relay) &&
    between(value.sourceTopology, CoreIntentV2Source.Extend, CoreIntentV2Source.Application) &&
    between(value.sinkPresentation, CoreIntentV2Sink.Windowed, CoreIntentV2Sink.PictureInPicture) &&
    between(value.inputPolicy, CoreIntentV2Input.ViewOnly, CoreIntentV2Input.RequestControl) &&
    between(value.transportPreference, CoreIntentV2Transport.Reliable,
      CoreIntentV2Transport.Automatic) &&
    between(value.topology, CoreIntentV2Topology.Direct, CoreIntentV2Topology.Relayed);
}

export function encodeCapabilityIntentV2(message: CapabilityIntentV2Message): Uint8Array | null {
  const raw: Uint8Array = new Uint8Array(RECORD_SIZE);
  const view: DataView = new DataView(raw.buffer, raw.byteOffset, raw.byteLength);
  const type: number = eventType(message.kind);
  if (type === 0 || !writeGeneration(view, message.generation) || !validFields(message)) {
    return null;
  }
  view.setUint32(0, RECORD_SIZE, true);
  view.setUint32(4, CAPABILITY_INTENT_V2_VERSION, true);
  view.setUint16(16, message.negotiationVersion, true);
  view.setUint8(18, type); view.setUint8(19, 1);
  view.setUint8(20, message.offererRole); view.setUint8(21, message.selectorRole);
  view.setUint8(22, message.projection); view.setUint8(23, message.transport);
  view.setUint8(24, message.localRole); view.setUint8(25, message.sourceTopology);
  view.setUint8(26, message.sinkPresentation); view.setUint8(27, message.inputPolicy);
  view.setUint8(28, message.transportPreference); view.setUint8(29, message.topology);
  return sc.coreCapabilityIntentV2WireEncode(raw);
}

export function decodeCapabilityIntentV2(input: Uint8Array): CapabilityIntentV2Message | null {
  const raw: Uint8Array | null = sc.coreCapabilityIntentV2WireDecode(input);
  if (raw === null || raw.length !== RECORD_SIZE) { return null; }
  const view: DataView = new DataView(raw.buffer, raw.byteOffset, raw.byteLength);
  const generation: bigint | null = readGeneration(view);
  const kind: CoreIntentV2MessageKind | null = messageKind(view.getUint8(18));
  if (view.getUint32(0, true) !== RECORD_SIZE ||
      view.getUint32(4, true) !== CAPABILITY_INTENT_V2_VERSION || generation === null ||
      view.getUint8(19) !== 1 || view.getUint16(30, true) !== 0 ||
      view.getUint32(32, true) !== 0 || view.getUint32(36, true) !== 0 || kind === null) {
    return null;
  }
  const message: CapabilityIntentV2Message = {
    kind: kind, generation: generation, negotiationVersion: view.getUint16(16, true),
    offererRole: view.getUint8(20) as CoreIntentV2Role,
    selectorRole: view.getUint8(21) as CoreIntentV2Role,
    projection: view.getUint8(22) as CoreIntentV2Source,
    transport: view.getUint8(23) as CoreIntentV2Transport,
    localRole: view.getUint8(24) as CoreIntentV2Role,
    sourceTopology: view.getUint8(25) as CoreIntentV2Source,
    sinkPresentation: view.getUint8(26) as CoreIntentV2Sink,
    inputPolicy: view.getUint8(27) as CoreIntentV2Input,
    transportPreference: view.getUint8(28) as CoreIntentV2Transport,
    topology: view.getUint8(29) as CoreIntentV2Topology,
  };
  return validFields(message) ? message : null;
}
