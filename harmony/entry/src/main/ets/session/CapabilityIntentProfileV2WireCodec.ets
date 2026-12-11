import sc from 'libsuperconnect.so';
import {
  CAPABILITY_INTENT_V2_VERSION, INTENT_INPUT_MASK, INTENT_KNOWN_MASK, INTENT_ROLE_MASK,
  INTENT_ROLE_RELAY_BIT, INTENT_ROLE_SINK_BIT, INTENT_ROLE_SOURCE_BIT, INTENT_SINK_MASK,
  INTENT_SOURCE_MASK, INTENT_TOPOLOGY_MASK, INTENT_TRANSPORT_MASK, CoreIntentV2Role,
} from './CoreCapabilityIntentV2Contract';

export interface CapabilityIntentProfileV2Axes {
  localRoleBits: number;
  sourceTopologyBits: number;
  sinkPresentationBits: number;
  inputPolicyBits: number;
  transportPreferenceBits: number;
  topologyBits: number;
}

export class CapabilityIntentProfileV2AxisContract {
  static valid(axes: CapabilityIntentProfileV2Axes): boolean {
    return CapabilityIntentProfileV2AxisContract.validAxis(axes.localRoleBits, INTENT_ROLE_MASK) &&
      CapabilityIntentProfileV2AxisContract.validAxis(axes.sourceTopologyBits, INTENT_SOURCE_MASK) &&
      CapabilityIntentProfileV2AxisContract.validAxis(axes.sinkPresentationBits, INTENT_SINK_MASK) &&
      CapabilityIntentProfileV2AxisContract.validAxis(axes.inputPolicyBits, INTENT_INPUT_MASK) &&
      CapabilityIntentProfileV2AxisContract.validAxis(
        axes.transportPreferenceBits, INTENT_TRANSPORT_MASK) &&
      CapabilityIntentProfileV2AxisContract.validAxis(axes.topologyBits, INTENT_TOPOLOGY_MASK);
  }

  static project(bits: bigint): CapabilityIntentProfileV2Axes | null {
    if (bits <= 0n || (bits & BigInt(INTENT_KNOWN_MASK)) !== bits) { return null; }
    const axes: CapabilityIntentProfileV2Axes = {
      localRoleBits: Number(bits & BigInt(INTENT_ROLE_MASK)),
      sourceTopologyBits: Number(bits & BigInt(INTENT_SOURCE_MASK)),
      sinkPresentationBits: Number(bits & BigInt(INTENT_SINK_MASK)),
      inputPolicyBits: Number(bits & BigInt(INTENT_INPUT_MASK)),
      transportPreferenceBits: Number(bits & BigInt(INTENT_TRANSPORT_MASK)),
      topologyBits: Number(bits & BigInt(INTENT_TOPOLOGY_MASK)),
    };
    return CapabilityIntentProfileV2AxisContract.valid(axes) ? axes : null;
  }

  static capabilityBits(axes: CapabilityIntentProfileV2Axes): number {
    return axes.localRoleBits + axes.sourceTopologyBits + axes.sinkPresentationBits +
      axes.inputPolicyBits + axes.transportPreferenceBits + axes.topologyBits;
  }

  static supportsRole(axes: CapabilityIntentProfileV2Axes, role: CoreIntentV2Role): boolean {
    let bit: number = 0;
    if (role === CoreIntentV2Role.Source) { bit = INTENT_ROLE_SOURCE_BIT; }
    else if (role === CoreIntentV2Role.Sink) { bit = INTENT_ROLE_SINK_BIT; }
    else if (role === CoreIntentV2Role.Relay) { bit = INTENT_ROLE_RELAY_BIT; }
    return bit !== 0 && Math.floor(axes.localRoleBits / bit) % 2 === 1;
  }

  private static validAxis(value: number, mask: number): boolean {
    return Number.isSafeInteger(value) && value > 0 &&
      (BigInt(value) & BigInt(mask)) === BigInt(value);
  }
}

export class ProductCapabilityProfileV2 {
  readonly axes: CapabilityIntentProfileV2Axes;
  private constructor(axes: CapabilityIntentProfileV2Axes) { this.axes = axes; }
  static create(axes: CapabilityIntentProfileV2Axes): ProductCapabilityProfileV2 | null {
    return CapabilityIntentProfileV2AxisContract.valid(axes)
      ? new ProductCapabilityProfileV2(axes) : null;
  }
  capabilityBits(): number { return CapabilityIntentProfileV2AxisContract.capabilityBits(this.axes); }
}

export class PeerCapabilityProfileV2 {
  readonly axes: CapabilityIntentProfileV2Axes;
  private constructor(axes: CapabilityIntentProfileV2Axes) { this.axes = axes; }
  static project(axes: CapabilityIntentProfileV2Axes): PeerCapabilityProfileV2 | null {
    return CapabilityIntentProfileV2AxisContract.valid(axes)
      ? new PeerCapabilityProfileV2(axes) : null;
  }
  capabilityBits(): number { return CapabilityIntentProfileV2AxisContract.capabilityBits(this.axes); }
}

export interface CapabilityIntentProfileV2ProductAdvertisement {
  generation: bigint;
  schemaVersion: number;
  senderRole: CoreIntentV2Role;
  productProfile: ProductCapabilityProfileV2;
}

export interface CapabilityIntentProfileV2PeerAdvertisement {
  generation: bigint;
  schemaVersion: number;
  senderRole: CoreIntentV2Role;
  peerProfile: PeerCapabilityProfileV2;
}

const RECORD_SIZE: number = 32;
const U64_MAX: bigint = 0xffffffffffffffffn;

function writeU64(view: DataView, offset: number, value: bigint): boolean {
  if (value <= 0n || value > U64_MAX) { return false; }
  view.setUint32(offset, Number(value & 0xffffffffn), true);
  view.setUint32(offset + 4, Number(value >> 32n), true);
  return true;
}

function readU64(view: DataView, offset: number): bigint | null {
  const value: bigint = BigInt(view.getUint32(offset, true)) |
    (BigInt(view.getUint32(offset + 4, true)) << 32n);
  return value === 0n ? null : value;
}

export function encodeCapabilityIntentProfileV2(
  message: CapabilityIntentProfileV2ProductAdvertisement,
): Uint8Array | null {
  const axes: CapabilityIntentProfileV2Axes = message.productProfile.axes;
  if (message.schemaVersion !== CAPABILITY_INTENT_V2_VERSION ||
      !CapabilityIntentProfileV2AxisContract.valid(axes) ||
      !CapabilityIntentProfileV2AxisContract.supportsRole(axes, message.senderRole)) {
    return null;
  }
  const raw: Uint8Array = new Uint8Array(RECORD_SIZE);
  const view: DataView = new DataView(raw.buffer, raw.byteOffset, raw.byteLength);
  if (!writeU64(view, 8, message.generation) ||
      !writeU64(view, 16, BigInt(CapabilityIntentProfileV2AxisContract.capabilityBits(axes)))) {
    return null;
  }
  view.setUint32(0, RECORD_SIZE, true);
  view.setUint32(4, CAPABILITY_INTENT_V2_VERSION, true);
  view.setUint8(24, message.senderRole);
  return sc.coreCapabilityIntentV2ProfileWireEncode(raw);
}

export function decodeCapabilityIntentProfileV2(
  input: Uint8Array,
): CapabilityIntentProfileV2PeerAdvertisement | null {
  const raw: Uint8Array | null = sc.coreCapabilityIntentV2ProfileWireDecode(input);
  if (raw === null || raw.length !== RECORD_SIZE) { return null; }
  const view: DataView = new DataView(raw.buffer, raw.byteOffset, raw.byteLength);
  const generation: bigint | null = readU64(view, 8);
  const capabilities: bigint | null = readU64(view, 16);
  const role: CoreIntentV2Role = view.getUint8(24) as CoreIntentV2Role;
  if (view.getUint32(0, true) !== RECORD_SIZE ||
      view.getUint32(4, true) !== CAPABILITY_INTENT_V2_VERSION || generation === null ||
      capabilities === null || view.getUint8(25) !== 0 || view.getUint16(26, true) !== 0 ||
      view.getUint32(28, true) !== 0) {
    return null;
  }
  const axes: CapabilityIntentProfileV2Axes | null =
    CapabilityIntentProfileV2AxisContract.project(capabilities);
  const peer: PeerCapabilityProfileV2 | null = axes === null ? null : PeerCapabilityProfileV2.project(axes);
  if (axes === null || peer === null ||
      !CapabilityIntentProfileV2AxisContract.supportsRole(axes, role)) {
    return null;
  }
  return { generation: generation, schemaVersion: CAPABILITY_INTENT_V2_VERSION,
    senderRole: role, peerProfile: peer };
}
