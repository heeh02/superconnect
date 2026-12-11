import util from '@ohos.util';
import sc from 'libsuperconnect.so';
import {
  ControlCapsField,
  ControlCapsValue,
  ControlEnvelopeField,
  ControlEnvelopeKind,
} from './ControlEnvelopeKinds.generated';

export { ControlEnvelopeKind } from './ControlEnvelopeKinds.generated';

export interface ControlEnvelopeEvent {
  kind: ControlEnvelopeKind;
  presence: number;
  generationLo: number;
  generationHi: number;
  operationLo: number;
  operationHi: number;
  value0Lo: number;
  value0Hi: number;
  value1Lo: number;
  value1Hi: number;
  detail: number;
}

export interface ControlCapsUpdate {
  codecs: number;
  screenWidth: number;
  screenHeight: number;
  scale?: number;
  refreshRate?: number;
  refreshRateMax?: number;
  pen?: boolean;
  hdrHlg?: boolean;
  hdrPq?: boolean;
}

const encoder: util.TextEncoder = new util.TextEncoder();

export function decodeControlEnvelope(source: Uint8Array): ControlEnvelopeEvent | null {
  let record: Uint8Array | null = null;
  try { record = sc.coreControlEnvelopeDecode(source); } catch (e) { return null; }
  return record === null ? null : decodeControlEnvelopeRecord(record);
}

/** Decode an already classified ScControlEnvelopeV1 record without re-reading wire JSON. */
export function decodeControlEnvelopeRecord(record: Uint8Array): ControlEnvelopeEvent | null {
  if (record.length !== 64) { return null; }
  const view: DataView = new DataView(record.buffer, record.byteOffset, record.byteLength);
  const presence: number = view.getUint32(12, true);
  const event: ControlEnvelopeEvent = {
    kind: view.getUint32(8, true) as ControlEnvelopeKind,
    presence: presence,
    generationLo: view.getUint32(16, true), generationHi: view.getUint32(20, true),
    operationLo: view.getUint32(24, true), operationHi: view.getUint32(28, true),
    value0Lo: view.getUint32(32, true), value0Hi: view.getUint32(36, true),
    value1Lo: view.getUint32(40, true), value1Hi: view.getUint32(44, true),
    detail: view.getUint32(48, true),
  };
  if (view.getUint32(0, true) !== 64 || view.getUint32(4, true) !== 1 ||
      event.kind < ControlEnvelopeKind.Hello || event.kind > ControlEnvelopeKind.UdpUnavailable ||
      (presence & ~(ControlEnvelopeField.Generation | ControlEnvelopeField.Operation |
        ControlEnvelopeField.Value0 | ControlEnvelopeField.Value1 | ControlEnvelopeField.Detail)) !== 0 ||
      (!hasControlField(event, ControlEnvelopeField.Generation) && readU64Nonzero(view, 16)) ||
      (!hasControlField(event, ControlEnvelopeField.Operation) && readU64Nonzero(view, 24)) ||
      (!hasControlField(event, ControlEnvelopeField.Value0) && readU64Nonzero(view, 32)) ||
      (!hasControlField(event, ControlEnvelopeField.Value1) && readU64Nonzero(view, 40)) ||
      (!hasControlField(event, ControlEnvelopeField.Detail) && event.detail !== 0) ||
      view.getUint32(52, true) !== 0 || readU64Nonzero(view, 56)) return null;
  return event;
}

export function hasControlField(event: ControlEnvelopeEvent, field: ControlEnvelopeField): boolean {
  return (event.presence & field) !== 0;
}

export function encodeControlCapsUpdate(value: ControlCapsUpdate): Uint8Array | null {
  const record: Uint8Array = new Uint8Array(64);
  const view: DataView = new DataView(record.buffer);
  view.setUint32(0, 64, true); view.setUint32(4, 1, true);
  let presence: number = 0; let values: number = 0;
  if (value.scale !== undefined) { presence |= ControlCapsField.Scale; view.setFloat64(40, value.scale, true); }
  if (value.refreshRate !== undefined) { presence |= ControlCapsField.RefreshRate; view.setUint32(28, value.refreshRate, true); }
  if (value.refreshRateMax !== undefined) { presence |= ControlCapsField.RefreshRateMax; view.setUint32(32, value.refreshRateMax, true); }
  if (value.pen !== undefined) { presence |= ControlCapsField.Pen; if (value.pen) values |= ControlCapsValue.Pen; }
  if (value.hdrHlg !== undefined) { presence |= ControlCapsField.HdrHlg; if (value.hdrHlg) values |= ControlCapsValue.HdrHlg; }
  if (value.hdrPq !== undefined) { presence |= ControlCapsField.HdrPq; if (value.hdrPq) values |= ControlCapsValue.HdrPq; }
  view.setUint32(8, presence, true); view.setUint32(12, value.codecs, true);
  view.setUint32(16, values, true); view.setUint32(20, value.screenWidth, true);
  view.setUint32(24, value.screenHeight, true);
  try { return sc.coreControlCapsUpdateEncode(record); } catch (e) { return null; }
}

export function encodeControlText(text: string): Uint8Array | null {
  if (text.length === 0) return null;
  const bytes: Uint8Array = encoder.encodeInto(text);
  try { return sc.coreControlTextEncode(bytes); } catch (e) { return null; }
}

export function encodeControlError(reason: number): Uint8Array | null {
  try { return sc.coreControlErrorEncode(reason); } catch (e) { return null; }
}

export function encodeSessionFatalError(reason: number): Uint8Array | null {
  try { return sc.coreControlSessionFatalErrorEncode(reason); } catch (e) { return null; }
}

export function encodeControlUdpAux(kind: ControlEnvelopeKind, token: number): Uint8Array | null {
  try { return sc.coreControlUdpAuxEncode(kind, token); } catch (e) { return null; }
}

export function encodeControlAuxAnchorAccepted(
  generationHi: number, generationLo: number, sourceFrameId: number,
): Uint8Array | null {
  try {
    return sc.coreControlAuxAnchorAcceptedEncode(generationHi, generationLo, sourceFrameId);
  } catch (e) { return null; }
}

function readU64Nonzero(view: DataView, offset: number): boolean {
  return view.getUint32(offset, true) !== 0 || view.getUint32(offset + 4, true) !== 0;
}
