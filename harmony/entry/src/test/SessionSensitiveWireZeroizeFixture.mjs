#!/usr/bin/env node
import assert from 'node:assert/strict';
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));
const source = join(here, '..', 'main', 'ets', 'session');
const main = join(here, '..', 'main');
const work = mkdtempSync(join(tmpdir(), 'sc-harmony-wire-zeroize-'));
const zero = (bytes) => bytes.every((value) => value === 0);

try {
  writeFileSync(join(work, 'Native.ts'), `
export const state = {
  authEncodeInput: null as Uint8Array | null, authDecodeOutput: null as Uint8Array | null,
  authDecodeTemplate: null as Uint8Array | null,
  helloEncodeInput: null as Uint8Array | null, helloDecodeOutput: null as Uint8Array | null,
  helloDecodeTemplate: null as Uint8Array | null,
};
const api = {
  coreAuthWireEncode(raw: Uint8Array): Uint8Array {
    state.authEncodeInput = raw; return raw.slice();
  },
  coreAuthWireDecode(_wire: Uint8Array): Uint8Array | null {
    state.authDecodeOutput = state.authDecodeTemplate?.slice() ?? null;
    return state.authDecodeOutput;
  },
  coreSessionHelloWireEncode(raw: Uint8Array): Uint8Array {
    state.helloEncodeInput = raw; return raw.slice();
  },
  coreSessionHelloWireDecode(_wire: Uint8Array): Uint8Array | null {
    state.helloDecodeOutput = state.helloDecodeTemplate?.slice() ?? null;
    return state.helloDecodeOutput;
  },
};
export default api;
`);
  writeFileSync(join(work, 'Util.ts'), `
export class TextEncoder {
  encodeInto(value: string): Uint8Array { return new globalThis.TextEncoder().encode(value); }
}
export class TextDecoder {
  static create(_name: string): TextDecoder { return new TextDecoder(); }
  decodeToString(value: Uint8Array): string { return new globalThis.TextDecoder().decode(value); }
}
export default { TextEncoder, TextDecoder };
`);
  const authText = readFileSync(join(source, 'AuthWireRuntime.ets'), 'utf8')
    .replaceAll("'libsuperconnect.so'", "'./Native.ts'");
  const helloText = readFileSync(join(source, 'SessionHelloWireRuntime.ets'), 'utf8')
    .replaceAll("'libsuperconnect.so'", "'./Native.ts'")
    .replaceAll("'@ohos.util'", "'./Util.ts'");
  writeFileSync(join(work, 'AuthWireRuntime.ts'), authText);
  writeFileSync(join(work, 'SessionHelloWireRuntime.ts'), helloText);
  const native = await import(join(work, 'Native.ts'));
  const auth = await import(join(work, 'AuthWireRuntime.ts'));
  const hello = await import(join(work, 'SessionHelloWireRuntime.ts'));

  const authProof = new Uint8Array(32).fill(1);
  const authChallenge = new Uint8Array(32).fill(2);
  const authWire = auth.encodeAuthWire({ kind: auth.AuthWireKind.Auth,
    proof: authProof, challenge: authChallenge, sealedSecret: new Uint8Array(),
    pairingSalt: new Uint8Array(), aeadNonce: new Uint8Array() });
  assert.equal(zero(native.state.authEncodeInput), true);
  assert.equal(zero(authProof), false);
  assert.equal(zero(authChallenge), false);
  assert.equal(zero(authWire), false);

  const pairSecret = new Uint8Array(48).fill(3);
  const pairSalt = new Uint8Array(16).fill(4);
  const pairNonce = new Uint8Array(12).fill(5);
  auth.encodeAuthWire({ kind: auth.AuthWireKind.PairSecret,
    proof: new Uint8Array(), challenge: new Uint8Array(), sealedSecret: pairSecret,
    pairingSalt: pairSalt, aeadNonce: pairNonce });
  assert.equal(zero(native.state.authEncodeInput), true);
  assert.equal(zero(pairSecret), false);

  const authRecord = new Uint8Array(160);
  const authView = new DataView(authRecord.buffer);
  authView.setUint32(0, 160, true); authView.setUint32(4, 1, true);
  authView.setUint8(8, auth.AuthWireKind.Auth);
  authRecord.fill(6, 16, 48); authRecord.fill(7, 48, 80);
  native.state.authDecodeTemplate = authRecord;
  const decodedAuth = auth.decodeAuthWire(new Uint8Array([1]));
  assert.equal(zero(native.state.authDecodeOutput), true);
  assert.equal(zero(decodedAuth.proof), false);
  assert.equal(zero(decodedAuth.challenge), false);
  const malformedAuth = new Uint8Array(17).fill(8);
  native.state.authDecodeTemplate = malformedAuth;
  assert.equal(auth.decodeAuthWire(new Uint8Array([2])), null);
  assert.equal(zero(native.state.authDecodeOutput), true);

  const helloChallenge = new Uint8Array(32).fill(9);
  const enrollmentKey = new Uint8Array(65).fill(10);
  const helloWire = hello.encodeSessionHello({ kind: hello.SessionHelloKind.HelloAck,
    legacyRole: 'pad', peerId: 'tablet-peer', protocolVersion: 2,
    supportedRoles: ['receiver'], challenge: helloChallenge,
    enrollmentKey: enrollmentKey, needsPairing: true });
  assert.equal(zero(native.state.helloEncodeInput), true);
  assert.equal(zero(helloChallenge), false);
  assert.equal(zero(enrollmentKey), false);
  assert.equal(zero(helloWire), false);

  const helloRecord = new Uint8Array(1008);
  const helloView = new DataView(helloRecord.buffer);
  helloView.setUint32(0, 1008, true); helloView.setUint32(4, 1, true);
  helloView.setUint32(8, hello.SessionHelloKind.HelloAck, true);
  helloView.setUint32(12, 2, true); helloView.setUint32(16, 2 | 4 | 8, true);
  helloView.setUint16(24, 2, true);
  const role = new TextEncoder().encode('pad');
  const peer = new TextEncoder().encode('tablet-peer');
  helloView.setUint32(104, role.length, true); helloRecord.set(role, 108);
  helloView.setUint32(236, peer.length, true); helloRecord.set(peer, 240);
  helloRecord.fill(11, 896, 961); helloRecord.fill(12, 961, 993); helloRecord[993] = 1;
  native.state.helloDecodeTemplate = helloRecord;
  const decodedHello = hello.decodeSessionHello(new Uint8Array([3]));
  assert.equal(zero(native.state.helloDecodeOutput), true);
  assert.equal(zero(decodedHello.enrollmentKey), false);
  assert.equal(zero(decodedHello.challenge), false);
  const malformedHello = new Uint8Array(23).fill(13);
  native.state.helloDecodeTemplate = malformedHello;
  assert.equal(hello.decodeSessionHello(new Uint8Array([4])), null);
  assert.equal(zero(native.state.helloDecodeOutput), true);

  const authNapi = readFileSync(join(main, 'cpp', 'CoreAuthNapi.cpp'), 'utf8');
  const wireNapi = readFileSync(join(main, 'cpp', 'CoreWireNapi.cpp'), 'utf8');
  const sessionNapi = readFileSync(join(main, 'cpp', 'CoreSessionNapi.cpp'), 'utf8');
  const session = readFileSync(join(source, 'Session.ets'), 'utf8');
  const barrier = readFileSync(join(source, 'FinalAckOutboundBarrier.ets'), 'utf8');
  assert.match(authNapi, /ScopedZero raw_zero\(raw\)/);
  assert.match(authNapi, /ScopedZero value_zero\(value\)/);
  assert.match(authNapi, /ScopedVectorZero output_zero\(output\)/);
  assert.match(wireNapi, /ScopedByteVectorZero encoded_zero\(encoded\)/);
  assert.match(wireNapi, /ScopedDecodedFramesZero frames_zero\(frames\)/);
  assert.match(wireNapi, /ScopedCreatedBuffersZero created_payloads/);
  assert.match(wireNapi, /created_payloads\.Commit\(\)/);
  assert.match(sessionNapi,
    /CoreSessionHelloWireEncode[\s\S]{0,900}ScopedZero value_zero\(value\)/);
  assert.match(sessionNapi,
    /CoreSessionHelloWireEncode[\s\S]{0,1400}ScopedZero output_zero\(output\)/);
  assert.match(sessionNapi,
    /CoreSessionHelloWireDecode[\s\S]{0,900}ScopedZero output_zero\(output\)/);
  assert.match(sessionNapi, /SecureZeroBytes\(destination, length\)/);
  assert.match(session, /finally \{\s*data\.fill\(0\)/);
  assert.match(session,
    /if \(frame\.channel === Channel\.CONTROL\)[\s\S]{0,1800}payload\.fill\(0\)/);
  assert.match(barrier, /finally \{ payload\.fill\(0\); \}/);

  process.stdout.write('Session sensitive wire fixture: encode/decode scratch zeroize passed\n');
} finally {
  rmSync(work, { recursive: true, force: true });
}
