import util from '@ohos.util';
import sc from 'libsuperconnect.so';

export enum SessionHelloKind { Hello = 1, HelloAck = 2 }

export interface SessionHelloCaps {
  codecs: number;
  maxWidth?: number;
  maxHeight?: number;
  screenWidth?: number;
  screenHeight?: number;
  scale?: number;
  refreshRate?: number;
  refreshRateMax?: number;
  hidpi?: boolean;
  pen?: boolean;
  hdrHlg?: boolean;
  hdrPq?: boolean;
}

export interface SessionHelloMessage {
  kind: SessionHelloKind;
  legacyRole: string;
  peerId: string;
  protocolVersion: number;
  authVersion?: number;
  recordVersion?: number;
  capabilityVersion?: number;
  capabilityIntentVersion?: number;
  frameMetaVersion?: number;
  mediaRecoveryVersion?: number;
  udpVideoVersion?: number;
  udpVideoPort?: number;
  platform?: string;
  deviceName?: string;
  appVersion?: string;
  pairingToken?: string;
  supportedRoles: string[];
  desiredRole?: string;
  acceptedRole?: string;
  projectionMode?: string;
  caps?: SessionHelloCaps;
  enrollmentKey?: Uint8Array;
  challenge?: Uint8Array;
  needsPairing?: boolean;
}

const RECORD_SIZE: number = 1008;
const ROLE_SOURCE: number = 1;
const ROLE_RECEIVER: number = 2;
const FIELD_CAPS: number = 1;
const FIELD_KEY: number = 2;
const FIELD_CHALLENGE: number = 4;
const FIELD_PAIRING: number = 8;
const CAP_MAX_WIDTH: number = 1;
const CAP_MAX_HEIGHT: number = 2;
const CAP_SCREEN_WIDTH: number = 4;
const CAP_SCREEN_HEIGHT: number = 8;
const CAP_SCALE: number = 16;
const CAP_REFRESH: number = 32;
const CAP_REFRESH_MAX: number = 64;
const CAP_HIDPI: number = 128;
const CAP_PEN: number = 256;
const CAP_HDR_HLG: number = 512;
const CAP_HDR_PQ: number = 1024;
const VALUE_HIDPI: number = 1;
const VALUE_PEN: number = 2;
const VALUE_HDR_HLG: number = 4;
const VALUE_HDR_PQ: number = 8;
const encoder: util.TextEncoder = new util.TextEncoder();
const decoder: util.TextDecoder = util.TextDecoder.create('utf-8');

function roleValue(value: string | undefined): number {
  if (value === 'host' || value === 'source') return ROLE_SOURCE;
  if (value === 'receiver' || value === 'sink') return ROLE_RECEIVER;
  return 0;
}

function roleName(value: number): string | undefined {
  if (value === ROLE_SOURCE) return 'host';
  if (value === ROLE_RECEIVER) return 'receiver';
  return undefined;
}

function projectionValue(value: string | undefined): number {
  if (value === 'extend') return 1;
  if (value === 'mirror') return 2;
  if (value === 'primary') return 3;
  return 0;
}

function projectionName(value: number): string | undefined {
  if (value === 1) return 'extend';
  if (value === 2) return 'mirror';
  if (value === 3) return 'primary';
  return undefined;
}

function optional16(value: DataView, offset: number): number | undefined {
  const item: number = value.getUint16(offset, true);
  return item === 0 ? undefined : item;
}

function write16(value: DataView, offset: number, item: number | undefined): void {
  value.setUint16(offset, item === undefined ? 0 : item, true);
}

function writeText(bytes: Uint8Array, view: DataView, offset: number,
                   input: string | undefined): boolean {
  if (input === undefined) return true;
  const value: Uint8Array = encoder.encodeInto(input);
  try {
    if (value.length === 0 || value.length > 128) return false;
    view.setUint32(offset, value.length, true);
    bytes.set(value, offset + 4);
    return true;
  } finally {
    value.fill(0);
  }
}

function readText(bytes: Uint8Array, view: DataView, offset: number): string | undefined {
  const length: number = view.getUint32(offset, true);
  if (length === 0) return undefined;
  if (length > 128) return undefined;
  const encoded: Uint8Array = bytes.slice(offset + 4, offset + 4 + length);
  try { return decoder.decodeToString(encoded); }
  finally { encoded.fill(0); }
}

function optionalNumber(presence: number, bit: number, value: number): number | undefined {
  return (presence & bit) === 0 ? undefined : value;
}

function optionalFlag(presence: number, bit: number, values: number,
                      valueBit: number): boolean | undefined {
  return (presence & bit) === 0 ? undefined : (values & valueBit) !== 0;
}

function writeCaps(record: Uint8Array, view: DataView, caps: SessionHelloCaps): void {
  view.setUint32(56, caps.codecs, true);
  let presence: number = 0;
  let values: number = 0;
  const numbers: Array<number | undefined> = [caps.maxWidth, caps.maxHeight, caps.screenWidth,
    caps.screenHeight, caps.refreshRate, caps.refreshRateMax];
  const bits: number[] = [CAP_MAX_WIDTH, CAP_MAX_HEIGHT, CAP_SCREEN_WIDTH, CAP_SCREEN_HEIGHT,
    CAP_REFRESH, CAP_REFRESH_MAX];
  const offsets: number[] = [68, 72, 76, 80, 84, 88];
  for (let index: number = 0; index < numbers.length; index++) {
    const item: number | undefined = numbers[index];
    if (item !== undefined) { presence |= bits[index]; view.setUint32(offsets[index], item, true); }
  }
  if (caps.scale !== undefined) { presence |= CAP_SCALE; view.setFloat64(96, caps.scale, true); }
  const flags: Array<boolean | undefined> = [caps.hidpi, caps.pen, caps.hdrHlg, caps.hdrPq];
  const flagBits: number[] = [CAP_HIDPI, CAP_PEN, CAP_HDR_HLG, CAP_HDR_PQ];
  const valueBits: number[] = [VALUE_HIDPI, VALUE_PEN, VALUE_HDR_HLG, VALUE_HDR_PQ];
  for (let index: number = 0; index < flags.length; index++) {
    const item: boolean | undefined = flags[index];
    if (item !== undefined) { presence |= flagBits[index]; if (item) values |= valueBits[index]; }
  }
  view.setUint32(60, presence, true);
  view.setUint32(64, values, true);
}

function readCaps(view: DataView): SessionHelloCaps {
  const presence: number = view.getUint32(60, true);
  const values: number = view.getUint32(64, true);
  return {
    codecs: view.getUint32(56, true),
    maxWidth: optionalNumber(presence, CAP_MAX_WIDTH, view.getUint32(68, true)),
    maxHeight: optionalNumber(presence, CAP_MAX_HEIGHT, view.getUint32(72, true)),
    screenWidth: optionalNumber(presence, CAP_SCREEN_WIDTH, view.getUint32(76, true)),
    screenHeight: optionalNumber(presence, CAP_SCREEN_HEIGHT, view.getUint32(80, true)),
    refreshRate: optionalNumber(presence, CAP_REFRESH, view.getUint32(84, true)),
    refreshRateMax: optionalNumber(presence, CAP_REFRESH_MAX, view.getUint32(88, true)),
    scale: optionalNumber(presence, CAP_SCALE, view.getFloat64(96, true)),
    hidpi: optionalFlag(presence, CAP_HIDPI, values, VALUE_HIDPI),
    pen: optionalFlag(presence, CAP_PEN, values, VALUE_PEN),
    hdrHlg: optionalFlag(presence, CAP_HDR_HLG, values, VALUE_HDR_HLG),
    hdrPq: optionalFlag(presence, CAP_HDR_PQ, values, VALUE_HDR_PQ),
  };
}

export function encodeSessionHello(message: SessionHelloMessage): Uint8Array | null {
  if ((message.enrollmentKey !== undefined && message.enrollmentKey.length !== 65) ||
      (message.challenge !== undefined && message.challenge.length !== 32)) return null;
  const record: Uint8Array = new Uint8Array(RECORD_SIZE);
  try {
    const view: DataView = new DataView(record.buffer);
    view.setUint32(0, RECORD_SIZE, true); view.setUint32(4, 1, true);
    view.setUint32(8, message.kind, true);
    let roles: number = 0;
    for (const role of message.supportedRoles) roles |= roleValue(role);
    view.setUint32(12, roles, true);
    let fields: number = 0;
    if (message.caps !== undefined) fields |= FIELD_CAPS;
    if (message.enrollmentKey !== undefined) fields |= FIELD_KEY;
    if (message.challenge !== undefined) fields |= FIELD_CHALLENGE;
    if (message.needsPairing !== undefined) fields |= FIELD_PAIRING;
    view.setUint32(16, fields, true);
    write16(view, 24, message.protocolVersion); write16(view, 26, message.authVersion);
    write16(view, 28, message.recordVersion); write16(view, 30, message.capabilityVersion);
    write16(view, 32, message.capabilityIntentVersion); write16(view, 34, message.frameMetaVersion);
    write16(view, 36, message.mediaRecoveryVersion); write16(view, 38, message.udpVideoVersion);
    write16(view, 40, message.udpVideoPort);
    view.setUint32(44, roleValue(message.desiredRole), true);
    view.setUint32(48, roleValue(message.acceptedRole), true);
    view.setUint32(52, projectionValue(message.projectionMode), true);
    if (message.caps !== undefined) writeCaps(record, view, message.caps);
    if (!writeText(record, view, 104, message.legacyRole) ||
        !writeText(record, view, 236, message.peerId) ||
        !writeText(record, view, 368, message.platform) ||
        !writeText(record, view, 500, message.deviceName) ||
        !writeText(record, view, 632, message.appVersion) ||
        !writeText(record, view, 764, message.pairingToken)) return null;
    if (message.enrollmentKey !== undefined) record.set(message.enrollmentKey, 896);
    if (message.challenge !== undefined) record.set(message.challenge, 961);
    record[993] = message.needsPairing === true ? 1 : 0;
    return sc.coreSessionHelloWireEncode(record);
  } catch (e) { return null; }
  finally { record.fill(0); }
}

export function decodeSessionHello(wire: Uint8Array): SessionHelloMessage | null {
  let record: Uint8Array | null = null;
  try { record = sc.coreSessionHelloWireDecode(wire); } catch (e) { return null; }
  if (record === null) return null;
  if (record.length !== RECORD_SIZE) { record.fill(0); return null; }
  try {
    const view: DataView = new DataView(record.buffer, record.byteOffset, record.byteLength);
    if (view.getUint32(0, true) !== RECORD_SIZE || view.getUint32(4, true) !== 1) return null;
    const legacyRole: string | undefined = readText(record, view, 104);
    const peerId: string | undefined = readText(record, view, 236);
    if (legacyRole === undefined || peerId === undefined) return null;
    const fields: number = view.getUint32(16, true);
    const supported: number = view.getUint32(12, true);
    const roles: string[] = [];
    if ((supported & ROLE_SOURCE) !== 0) roles.push('host');
    if ((supported & ROLE_RECEIVER) !== 0) roles.push('receiver');
    return {
      kind: view.getUint32(8, true) as SessionHelloKind,
      legacyRole: legacyRole, peerId: peerId, protocolVersion: view.getUint16(24, true),
      authVersion: optional16(view, 26), recordVersion: optional16(view, 28),
      capabilityVersion: optional16(view, 30), capabilityIntentVersion: optional16(view, 32),
      frameMetaVersion: optional16(view, 34), mediaRecoveryVersion: optional16(view, 36),
      udpVideoVersion: optional16(view, 38), udpVideoPort: optional16(view, 40),
      desiredRole: roleName(view.getUint32(44, true)), acceptedRole: roleName(view.getUint32(48, true)),
      projectionMode: projectionName(view.getUint32(52, true)),
      platform: readText(record, view, 368), deviceName: readText(record, view, 500),
      appVersion: readText(record, view, 632), pairingToken: readText(record, view, 764),
      supportedRoles: roles,
      caps: (fields & FIELD_CAPS) === 0 ? undefined : readCaps(view),
      enrollmentKey: (fields & FIELD_KEY) === 0 ? undefined : record.slice(896, 961),
      challenge: (fields & FIELD_CHALLENGE) === 0 ? undefined : record.slice(961, 993),
      needsPairing: (fields & FIELD_PAIRING) === 0 ? undefined : record[993] === 1,
    };
  } finally {
    record.fill(0);
  }
}
