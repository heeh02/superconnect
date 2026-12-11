import sc from 'libsuperconnect.so';

const RECORD_SIZE: number = 48;
const API_VERSION: number = 1;
const CODEC_H264: number = 1;
const HDR_OFF: number = 1;

export interface CanonicalVideoConfig {
  width: number;
  height: number;
  refreshRate: number;
  lowLatency: boolean;
}

export function encodeVideoConfig(value: CanonicalVideoConfig): Uint8Array | null {
  const raw: Uint8Array = new Uint8Array(RECORD_SIZE);
  const view: DataView = new DataView(raw.buffer);
  view.setUint32(0, RECORD_SIZE, true); view.setUint32(4, API_VERSION, true);
  view.setUint32(8, CODEC_H264, true); view.setUint32(12, HDR_OFF, true);
  view.setUint32(16, value.width, true); view.setUint32(20, value.height, true);
  view.setUint32(24, value.refreshRate, true); view.setUint8(28, value.lowLatency ? 1 : 0);
  try { return sc.coreVideoConfigWireEncode(raw); } catch (e) { return null; }
}

export function decodeVideoConfig(wire: Uint8Array): CanonicalVideoConfig | null {
  let raw: Uint8Array | null = null;
  try { raw = sc.coreVideoConfigWireDecode(wire); } catch (e) { return null; }
  if (raw === null || raw.length !== RECORD_SIZE) return null;
  const view: DataView = new DataView(raw.buffer, raw.byteOffset, raw.byteLength);
  if (view.getUint32(0, true) !== RECORD_SIZE || view.getUint32(4, true) !== API_VERSION ||
      view.getUint32(8, true) !== CODEC_H264 || view.getUint32(12, true) !== HDR_OFF ||
      view.getUint8(28) > 1) return null;
  return { width: view.getUint32(16, true), height: view.getUint32(20, true),
    refreshRate: view.getUint32(24, true), lowLatency: view.getUint8(28) === 1 };
}
