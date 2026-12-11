import sc from 'libsuperconnect.so';

export enum AuthWireKind { Auth = 1, AuthAck = 2, PairSecret = 3 }
export interface AuthWireMessage {
  kind: AuthWireKind;
  proof: Uint8Array;
  challenge: Uint8Array;
  sealedSecret: Uint8Array;
  pairingSalt: Uint8Array;
  aeadNonce: Uint8Array;
}
const RECORD_SIZE: number = 160;
const EMPTY: Uint8Array = new Uint8Array();

export function encodeAuthWire(message: AuthWireMessage): Uint8Array | null {
  if ((message.kind === AuthWireKind.Auth &&
      (message.proof.length !== 32 || message.challenge.length !== 32)) ||
      (message.kind === AuthWireKind.AuthAck && message.proof.length !== 32) ||
      (message.kind === AuthWireKind.PairSecret &&
      (message.sealedSecret.length !== 48 || message.pairingSalt.length !== 16 ||
       message.aeadNonce.length !== 12))) return null;
  const raw: Uint8Array = new Uint8Array(RECORD_SIZE); const view: DataView = new DataView(raw.buffer);
  view.setUint32(0, RECORD_SIZE, true); view.setUint32(4, 1, true); view.setUint8(8, message.kind);
  if (message.kind === AuthWireKind.Auth || message.kind === AuthWireKind.AuthAck) raw.set(message.proof, 16);
  if (message.kind === AuthWireKind.Auth) raw.set(message.challenge, 48);
  if (message.kind === AuthWireKind.PairSecret) {
    raw.set(message.sealedSecret, 80); raw.set(message.pairingSalt, 128); raw.set(message.aeadNonce, 144); }
  try { return sc.coreAuthWireEncode(raw); }
  catch (e) { return null; }
  finally { raw.fill(0); }
}

export function decodeAuthWire(wire: Uint8Array): AuthWireMessage | null {
  let raw: Uint8Array | null;
  try { raw = sc.coreAuthWireDecode(wire); } catch (e) { return null; }
  if (raw === null) return null;
  if (raw.length !== RECORD_SIZE) { raw.fill(0); return null; }
  try {
    const view: DataView = new DataView(raw.buffer, raw.byteOffset, raw.byteLength);
    const kind: number = view.getUint8(8);
    if (view.getUint32(0, true) !== RECORD_SIZE || view.getUint32(4, true) !== 1 ||
        kind < AuthWireKind.Auth || kind > AuthWireKind.PairSecret) return null;
    return { kind: kind as AuthWireKind,
      proof: kind === AuthWireKind.PairSecret ? EMPTY : raw.slice(16, 48),
      challenge: kind === AuthWireKind.Auth ? raw.slice(48, 80) : EMPTY,
      sealedSecret: kind === AuthWireKind.PairSecret ? raw.slice(80, 128) : EMPTY,
      pairingSalt: kind === AuthWireKind.PairSecret ? raw.slice(128, 144) : EMPTY,
      aeadNonce: kind === AuthWireKind.PairSecret ? raw.slice(144, 156) : EMPTY };
  } finally {
    raw.fill(0);
  }
}
