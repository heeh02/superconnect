#!/usr/bin/env node
import assert from 'node:assert/strict';
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));
const source = join(here, '..', 'main', 'ets', 'session');
const work = mkdtempSync(join(tmpdir(), 'sc-harmony-artifact-owner-'));
const zero = (bytes) => bytes.every((value) => value === 0);
const filled = (length, value) => new Uint8Array(length).fill(value);

try {
  writeFileSync(join(work, 'CoreSessionContract.ts'), readFileSync(
    join(source, 'CoreSessionContract.ets'), 'utf8'));
  writeFileSync(join(work, 'SessionHandshakeTypes.ts'), readFileSync(
    join(source, 'SessionHandshakeTypes.ets'), 'utf8'));
  const ownerText = readFileSync(join(source, 'SessionArtifactOwner.ets'), 'utf8')
    .replaceAll("'./SessionHandshakeTypes'", "'./SessionHandshakeTypes.ts'");
  writeFileSync(join(work, 'SessionArtifactOwner.ts'), ownerText);
  writeFileSync(join(work, 'DeviceIdentity.ts'),
    "export function stablePeerId(): string { return 'tablet-peer'; }\n");
  writeFileSync(join(work, 'AuthCrypto.ts'), `
export interface EphemeralKeyPair { scalar32: Uint8Array; pubX963_65: Uint8Array; }
export class AuthCrypto {
  static generated: Uint8Array[] = [];
  static async newEphemeralPrivateScalar(): Promise<Uint8Array> {
    const value = new Uint8Array(32).fill(31); this.generated.push(value); return value;
  }
  static randomBytes(length: number): Uint8Array {
    const value = new Uint8Array(length).fill(length); this.generated.push(value); return value;
  }
}
`);
  writeFileSync(join(work, 'SessionAuthCryptography.ts'), `
export interface AuthProofDirection { proverId: string; verifierId: string; nonce: Uint8Array; }
export interface SessionAuthCryptography {}
export class AuthProofDirections {
  static macToTablet(macPeerId: string, tabletPeerId: string, nonce: Uint8Array) {
    return { proverId: macPeerId, verifierId: tabletPeerId, nonce };
  }
  static tabletToMac(macPeerId: string, tabletPeerId: string, nonce: Uint8Array) {
    return { proverId: tabletPeerId, verifierId: macPeerId, nonce };
  }
}
`);
  writeFileSync(join(work, 'AuthWireRuntime.ts'), `
export enum AuthWireKind { Auth = 1, AuthAck = 2, PairSecret = 3 }
export interface AuthWireMessage { kind: AuthWireKind; proof: Uint8Array; challenge: Uint8Array;
  sealedSecret: Uint8Array; pairingSalt: Uint8Array; aeadNonce: Uint8Array; }
export function encodeAuthWire(message: AuthWireMessage): Uint8Array {
  const output = new Uint8Array(1 + message.proof.length + message.challenge.length +
    message.sealedSecret.length + message.pairingSalt.length + message.aeadNonce.length);
  output[0] = message.kind; let offset = 1;
  for (const value of [message.proof, message.challenge, message.sealedSecret,
    message.pairingSalt, message.aeadNonce]) { output.set(value, offset); offset += value.length; }
  return output;
}
`);
  const effectText = readFileSync(join(source, 'SessionAuthenticationEffects.ets'), 'utf8')
    .replaceAll("'../services/DeviceIdentity'", "'./DeviceIdentity.ts'")
    .replaceAll("'../services/wireless/AuthCrypto'", "'./AuthCrypto.ts'")
    .replaceAll("'../services/wireless/SessionAuthCryptography'",
      "'./SessionAuthCryptography.ts'")
    .replaceAll("'./AuthWireRuntime'", "'./AuthWireRuntime.ts'")
    .replaceAll("'./CoreSessionContract'", "'./CoreSessionContract.ts'")
    .replaceAll("'./SessionArtifactOwner'", "'./SessionArtifactOwner.ts'")
    .replaceAll("'./SessionHandshakeTypes'", "'./SessionHandshakeTypes.ts'");
  writeFileSync(join(work, 'SessionAuthenticationEffects.ts'), effectText);

  const ownerApi = await import(join(work, 'SessionArtifactOwner.ts'));
  const effectApi = await import(join(work, 'SessionAuthenticationEffects.ts'));
  const authCryptoApi = await import(join(work, 'AuthCrypto.ts'));

  // Replacement, remove, clear and terminal all overwrite every nested field.
  const owner = new ownerApi.SessionArtifactOwner(8);
  const oldBytes = filled(4, 1);
  const oldScalar = filled(32, 2);
  const oldPublic = filled(65, 3);
  const oldSecret = filled(48, 4);
  const oldSalt = filled(16, 5);
  const oldNonce = filled(12, 6);
  owner.set(1, { bytes: oldBytes, keyPair: { scalar32: oldScalar, pubX963_65: oldPublic },
    envelope: { encryptedSecret: oldSecret, salt: oldSalt, nonce: oldNonce } });
  const replacement = filled(3, 7);
  owner.set(1, { bytes: replacement });
  for (const bytes of [oldBytes, oldScalar, oldPublic, oldSecret, oldSalt, oldNonce]) {
    assert.equal(zero(bytes), true);
  }
  assert.equal(zero(replacement), false);
  owner.remove(1);
  assert.equal(zero(replacement), true);
  assert.throws(() => owner.get(1), /missing/);

  const clearBytes = filled(5, 8);
  const clearScalar = filled(32, 9);
  const clearEnvelope = filled(48, 10);
  owner.allocate({ bytes: clearBytes });
  owner.set(1, { keyPair: { scalar32: clearScalar, pubX963_65: filled(65, 11) },
    envelope: { encryptedSecret: clearEnvelope, salt: filled(16, 12), nonce: filled(12, 13) } });
  owner.close();
  assert.equal(zero(clearBytes), true);
  assert.equal(zero(clearScalar), true);
  assert.equal(zero(clearEnvelope), true);
  const terminalBytes = filled(2, 14);
  assert.throws(() => owner.allocate({ bytes: terminalBytes }), /terminal/);
  assert.equal(zero(terminalBytes), true);
  const terminalReplacement = filled(2, 15);
  assert.throws(() => owner.set(1, { bytes: terminalReplacement }), /terminal/);
  assert.equal(zero(terminalReplacement), true);
  owner.clear(); owner.remove(999);

  const capacity = new ownerApi.SessionArtifactOwner(1);
  capacity.set(1, { bytes: filled(1, 1) });
  const rejectedByCapacity = filled(3, 16);
  assert.throws(() => capacity.allocate({ bytes: rejectedByCapacity }), /budget/);
  assert.equal(zero(rejectedByCapacity), true);
  capacity.close();
  const exhausted = new ownerApi.SessionArtifactOwner(4, 1001);
  const rejectedById = filled(3, 17);
  assert.throws(() => exhausted.allocate({ bytes: rejectedById }), /budget/);
  assert.equal(zero(rejectedById), true);

  // Successful enrollment consumes peer key, pair key, envelope, proof and challenges in order.
  const authOwner = new ownerApi.SessionArtifactOwner(24);
  const peerPublic = filled(65, 18);
  const peerPublicId = authOwner.allocate({ bytes: peerPublic });
  let derivedKey;
  let verifyCalls = 0;
  const crypto = {
    publicKey: () => filled(65, 19),
    derivePairKey: () => { derivedKey = filled(32, 20); return derivedKey; },
    sealPairSecret: () => filled(48, 21),
    verifyProof: () => { verifyCalls += 1; return true; },
    createProof: () => filled(32, 22),
  };
  const effects = new effectApi.SessionAuthenticationEffects(authOwner, crypto);
  const candidateSecret = filled(32, 23);
  const enrollment = await effects.prepareEnrollment(
    { operation: 31, peerEnrollmentKey: peerPublicId, localEnrollmentKey: 1 },
    { secretFor: async () => candidateSecret }, 'mac-peer', () => true);
  assert.equal(zero(peerPublic), true);
  assert.equal(zero(derivedKey), true);
  assert.equal(authOwner.get(enrollment.candidateCredential).bytes, candidateSecret);
  const localPair = authOwner.get(1).keyPair;
  assert.equal(zero(localPair.scalar32), false);
  const envelope = authOwner.get(enrollment.envelope).envelope;
  const envelopeFields = [envelope.encryptedSecret, envelope.salt, envelope.nonce];
  let enrollmentPayload;
  effects.sendEnrollment(enrollment.envelope, (payload) => {
    enrollmentPayload = payload;
    assert.equal(zero(payload), false);
  });
  assert.equal(zero(enrollmentPayload), true);
  for (const bytes of envelopeFields) assert.equal(zero(bytes), true);
  assert.throws(() => authOwner.get(enrollment.envelope), /missing/);
  authOwner.remove(1);
  assert.equal(zero(localPair.scalar32), true);
  assert.equal(zero(localPair.pubX963_65), true);

  const inboundProof = filled(32, 24);
  const inboundProofId = authOwner.allocate({ bytes: inboundProof });
  const responderChallenge = authOwner.get(enrollment.challenge).bytes;
  const verified = effects.verifyPeerProof(
    { operation: 32, proof: inboundProofId, challenge: enrollment.challenge,
      credential: enrollment.candidateCredential },
    'mac-peer');
  assert.equal(verified.valid, true);
  assert.equal(verifyCalls, 1);
  assert.equal(zero(inboundProof), true);
  assert.equal(zero(responderChallenge), true);

  const peerChallenge = filled(32, 25);
  const peerChallengeId = authOwner.allocate({ bytes: peerChallenge });
  let recordSecretSnapshot;
  let recordChallengeSnapshot;
  const proofEvent = effects.createMutualProof(
    { operation: 33, credential: enrollment.candidateCredential, challenge: peerChallengeId },
    'mac-peer', (secret, challenge) => {
      recordSecretSnapshot = secret.slice(); recordChallengeSnapshot = challenge.slice();
    });
  assert.equal(zero(recordSecretSnapshot), false);
  assert.deepEqual(recordChallengeSnapshot, new Uint8Array(32).fill(25));
  assert.equal(zero(candidateSecret), true);
  assert.equal(zero(peerChallenge), true);
  const finalProof = authOwner.get(proofEvent.proof).bytes;
  const finalPayload = effects.finalAuthAckPayload(proofEvent.proof);
  assert.equal(zero(finalProof), true);
  assert.equal(zero(finalPayload), false);
  assert.throws(() => authOwner.get(proofEvent.proof), /missing/);
  finalPayload.fill(0);
  authOwner.close();

  // Failure injection: cancellation after async keygen and invalid proof still wipe owned bytes.
  authCryptoApi.AuthCrypto.generated.length = 0;
  const cancelledOwner = new ownerApi.SessionArtifactOwner(16);
  const cancelledPeer = filled(65, 26);
  const cancelledPeerId = cancelledOwner.allocate({ bytes: cancelledPeer });
  const cancelledSecret = filled(32, 27);
  const cancelledEffects = new effectApi.SessionAuthenticationEffects(cancelledOwner, crypto);
  let activeChecks = 0;
  await assert.rejects(cancelledEffects.prepareEnrollment(
    { operation: 41, peerEnrollmentKey: cancelledPeerId, localEnrollmentKey: 1 },
    { secretFor: async () => cancelledSecret }, 'mac-peer', () => ++activeChecks === 1),
  /terminal/);
  assert.equal(zero(cancelledPeer), true);
  assert.equal(zero(authCryptoApi.AuthCrypto.generated[0]), true);
  cancelledOwner.close();
  assert.equal(zero(cancelledSecret), true);

  const invalidOwner = new ownerApi.SessionArtifactOwner(8);
  const invalidCredential = filled(32, 28);
  const invalidCredentialId = invalidOwner.allocate({ bytes: invalidCredential });
  const invalidProof = filled(32, 29);
  const invalidChallenge = filled(32, 30);
  const invalidProofId = invalidOwner.allocate({ bytes: invalidProof, invalid: true });
  const invalidChallengeId = invalidOwner.allocate({ bytes: invalidChallenge });
  const invalidEffects = new effectApi.SessionAuthenticationEffects(invalidOwner, crypto);
  const invalidResult = invalidEffects.verifyPeerProof(
    { operation: 42, credential: invalidCredentialId,
      proof: invalidProofId, challenge: invalidChallengeId }, 'mac-peer');
  assert.equal(invalidResult.valid, false);
  assert.equal(zero(invalidProof), true);
  assert.equal(zero(invalidChallenge), true);
  invalidOwner.close();
  assert.equal(zero(invalidCredential), true);

  const lateStored = filled(32, 31);
  const lateOwner = new ownerApi.SessionArtifactOwner(4);
  const lateCandidate = filled(32, 32);
  const lateCandidateId = lateOwner.allocate({ bytes: lateCandidate });
  const lateEffects = new effectApi.SessionAuthenticationEffects(lateOwner, crypto);
  await assert.rejects(lateEffects.confirmCredentialWrite(
    { operation: 43, credential: lateCandidateId },
    { secretFor: async () => lateStored }, 'mac-peer', () => false), /terminal/);
  assert.equal(zero(lateStored), true);
  lateOwner.close();
  assert.equal(zero(lateCandidate), true);

  // Driver terminal/success paths and Session copies are bound to the owner contract.
  const driverSource = readFileSync(join(source, 'SessionHandshakeDriver.ets'), 'utf8');
  const platformEffectsSource = readFileSync(join(source, 'SessionHandshakePlatformEffects.ets'), 'utf8');
  const sessionSource = readFileSync(join(source, 'Session.ets'), 'utf8');
  const materialSource = readFileSync(join(source, 'SecureRecordMaterialOwner.ets'), 'utf8');
  const secureSource = readFileSync(join(source, 'CoreSecureConnectionRuntime.ets'), 'utf8');
  assert.equal((driverSource.match(/this\.artifacts\.close\(\)/g) ?? []).length, 2,
    'driver only closes the single artifact owner at dispose/fail-closed boundaries');
  const bodyBetween = (text, startMarker, endMarker) => {
    const start = text.indexOf(startMarker);
    const end = text.indexOf(endMarker, start + startMarker.length);
    assert.ok(start >= 0 && end > start, `missing owner boundary ${startMarker}`);
    return text.slice(start, end);
  };
  assert.match(bodyBetween(platformEffectsSource,
    'case CoreSessionEffectKind.CommitCapabilities:',
    'case CoreSessionEffectKind.NotifyReady:'), /host\.artifacts\.close\(\)/,
    'capability commit closes the shared artifact owner before platform completion');
  assert.match(bodyBetween(platformEffectsSource,
    'case CoreSessionEffectKind.NotifyReady:',
    'case CoreSessionEffectKind.NotifyStreaming:'), /host\.artifacts\.close\(\)/,
    'Ready closes the shared artifact owner exactly at the Ready effect');
  assert.match(bodyBetween(platformEffectsSource,
    'case CoreSessionEffectKind.NotifyClosed:',
    'case CoreSessionEffectKind.CloseTransport:'), /host\.artifacts\.close\(\)/,
    'closed terminal closes the shared artifact owner');
  assert.match(bodyBetween(platformEffectsSource,
    'case CoreSessionEffectKind.CloseTransport:',
    'case CoreSessionEffectKind.NotifyFatal:'), /return \{ close: true \}/,
    'close-transport terminal hands closure to the single driver transport owner');
  assert.match(bodyBetween(platformEffectsSource, 'private notifyFatal(', 'private optionalBytes('),
    /host\.artifacts\.close\(\)/, 'fatal terminal closes the shared artifact owner');
  assert.match(driverSource, /if \(close && !closeHandled && !this\.disposed\) this\.terminal\.closeOnce\(\)/,
    'driver closes transport once for unhandled close-transport effects');
  assert.match(platformEffectsSource, /this\.host\.artifacts\.remove\(effect\.localEnrollmentKey\)/);
  assert.match(driverSource, /recordMaterial\.close\(\)/);
  assert.match(materialSource, /secret\?\.fill\(0\); responder\?\.fill\(0\); initiator\?\.fill\(0\)/);
  assert.match(materialSource, /pairSecret\?\.fill\(0\)/);
  assert.match(secureSource, /finally \{ raw\.fill\(0\); \}/);
  assert.doesNotMatch(sessionSource, /CoreRecordRuntime|recordsActive|records\.open|records\.seal/);

  process.stdout.write('SessionArtifactOwner fixture: ownership/terminal/failure zeroize passed\n');
} finally {
  rmSync(work, { recursive: true, force: true });
}
