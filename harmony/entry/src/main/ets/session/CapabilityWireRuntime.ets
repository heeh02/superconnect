import sc from 'libsuperconnect.so';
import {
  CoreCapabilityMessageKind, CoreCapabilityProjection, CoreCapabilityRole,
  CoreCapabilityTransport,
} from './CoreCapabilityContract';
import type { CoreCapabilityMessage } from './CoreCapabilityContract';

const API_VERSION: number = 1;
const EVENT_SIZE: number = 40;
const U32_BASE: number = 4294967296;
const MAX_SAFE_INTEGER: number = 9007199254740991;

function exactU64(value: number, allowZero: boolean): boolean {
  return Number.isSafeInteger(value) && value >= (allowZero ? 0 : 1) && value <= MAX_SAFE_INTEGER;
}

function writeU64(view: DataView, offset: number, value: number): void {
  if (!exactU64(value, true)) { throw new Error('invalid capability u64'); }
  const high: number = Math.floor(value / U32_BASE);
  view.setUint32(offset, value - high * U32_BASE, true);
  view.setUint32(offset + 4, high, true);
}

function readU64(view: DataView, offset: number): number {
  const value: number = view.getUint32(offset, true) + view.getUint32(offset + 4, true) * U32_BASE;
  if (!exactU64(value, true)) { throw new Error('capability u64 exceeds exact range'); }
  return value;
}

function validRole(value: number): boolean {
  return value === CoreCapabilityRole.Host || value === CoreCapabilityRole.Receiver;
}

export function encodeCapabilityWire(message: CoreCapabilityMessage): Uint8Array | null {
  if (message.kind < CoreCapabilityMessageKind.Offer ||
      message.kind > CoreCapabilityMessageKind.Commit || !exactU64(message.generation, false) ||
      !exactU64(message.capabilities, true)) return null;
  const raw: Uint8Array = new Uint8Array(EVENT_SIZE);
  const view: DataView = new DataView(raw.buffer);
  view.setUint32(0, EVENT_SIZE, true); view.setUint32(4, API_VERSION, true);
  writeU64(view, 8, message.generation); writeU64(view, 16, message.capabilities);
  view.setUint16(24, message.version, true); view.setUint8(26, message.kind + 1);
  view.setUint8(27, 1); view.setUint8(28, message.offererRole);
  view.setUint8(29, message.selectorRole); view.setUint8(30, message.projection);
  view.setUint8(31, message.transport);
  try { return sc.coreCapabilityWireEncode(raw); } catch (e) { return null; }
}

export function decodeCapabilityWire(wire: Uint8Array): CoreCapabilityMessage | null {
  let raw: Uint8Array | null;
  try { raw = sc.coreCapabilityWireDecode(wire); } catch (e) { return null; }
  if (raw === null || raw.length !== EVENT_SIZE) return null;
  try {
    const view: DataView = new DataView(raw.buffer, raw.byteOffset, raw.byteLength);
    const kind: number = view.getUint8(26) - 1;
    const offerer: number = view.getUint8(28); const selector: number = view.getUint8(29);
    const projection: number = view.getUint8(30); const transport: number = view.getUint8(31);
    if (view.getUint32(0, true) !== EVENT_SIZE || view.getUint32(4, true) !== API_VERSION ||
        kind < CoreCapabilityMessageKind.Offer || kind > CoreCapabilityMessageKind.Commit ||
        view.getUint8(27) !== 1 || !validRole(offerer) || !validRole(selector) ||
        projection < CoreCapabilityProjection.Extend || projection > CoreCapabilityProjection.Primary ||
        transport !== CoreCapabilityTransport.Tcp) return null;
    return { kind: kind as CoreCapabilityMessageKind, generation: readU64(view, 8),
      version: view.getUint16(24, true), capabilities: readU64(view, 16),
      offererRole: offerer as CoreCapabilityRole, selectorRole: selector as CoreCapabilityRole,
      projection: projection as CoreCapabilityProjection, transport: CoreCapabilityTransport.Tcp };
  } catch (e) { return null; }
}
