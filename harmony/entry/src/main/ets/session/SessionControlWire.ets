import sc from 'libsuperconnect.so';

export enum SessionControlKind { Bye = 1, Ping = 2, Pong = 3 }
export const SESSION_CONTROL_T0: number = 1;
export const SESSION_CONTROL_T1: number = 2;
export const SESSION_CONTROL_T2: number = 4;

export interface SessionControlMessage {
  kind: SessionControlKind;
  presence: number;
  sequence: number;
  t0: number;
  t1: number;
  t2: number;
}

function writeU64(view: DataView, offset: number, value: number): void {
  view.setUint32(offset, value % 0x100000000, true);
  view.setUint32(offset + 4, Math.floor(value / 0x100000000), true);
}

function readU64(view: DataView, offset: number): number {
  return view.getUint32(offset, true) + view.getUint32(offset + 4, true) * 0x100000000;
}

export function encodeSessionControl(value: SessionControlMessage): Uint8Array | null {
  const record: Uint8Array = new Uint8Array(56);
  const view: DataView = new DataView(record.buffer);
  view.setUint32(0, 56, true); view.setUint32(4, 1, true);
  view.setUint32(8, value.kind, true); view.setUint32(12, value.presence, true);
  writeU64(view, 16, value.sequence); writeU64(view, 24, value.t0);
  writeU64(view, 32, value.t1); writeU64(view, 40, value.t2);
  try { return sc.coreSessionControlWireEncode(record); } catch (e) { return null; }
}

export function decodeSessionControl(source: Uint8Array): SessionControlMessage | null {
  let record: Uint8Array | null = null;
  try { record = sc.coreSessionControlWireDecode(source); } catch (e) { return null; }
  if (record === null || record.length !== 56) { return null; }
  const view: DataView = new DataView(record.buffer, record.byteOffset, record.byteLength);
  return { kind: view.getUint32(8, true), presence: view.getUint32(12, true),
    sequence: readU64(view, 16), t0: readU64(view, 24), t1: readU64(view, 32),
    t2: readU64(view, 40) } as SessionControlMessage;
}
