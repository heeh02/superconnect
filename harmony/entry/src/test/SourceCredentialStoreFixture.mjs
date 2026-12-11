#!/usr/bin/env node
import assert from 'node:assert/strict';
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));
const source = join(here, '..', 'main', 'ets');
const work = mkdtempSync(join(tmpdir(), 'sc-harmony-source-credential-'));
try {
  writeFileSync(join(work, 'PairingStore.ts'), `
export const state = { available: true, trusted: false, name: '', cleanup: false };
export class PairingStore {
  available() { return state.available; }
  isTrusted(_peerId) { return state.trusted && !state.cleanup; }
  cleanupRequired(_peerId) { return state.cleanup; }
  async trust(_peerId, name) { state.trusted = true; state.name = name; state.cleanup = false; }
  async rememberCleanupRequired() { state.cleanup = true; state.trusted = false; }
}
`);
  writeFileSync(join(work, 'SecretStore.ts'), `
export const state = { values: new Map(), removeCalls: 0 };
export class SecretStore {
  static async secret(peerId) { const value = state.values.get(peerId); return value?.slice() ?? null; }
  static async store(secret, peerId) { state.values.set(peerId, secret.slice()); }
  static async remove(peerId) { state.removeCalls += 1; state.values.delete(peerId); }
}
`);
  const credentialSource = readFileSync(join(source, 'services', 'wireless',
    'SourceCredentialStore.ets'), 'utf8')
    .replaceAll("'./PairingStore'", "'./PairingStore.ts'")
    .replaceAll("'./SecretStore'", "'./SecretStore.ts'");
  writeFileSync(join(work, 'SourceCredentialStore.ts'), credentialSource);
  assert.doesNotMatch(credentialSource, /enabledFlag|decide\(/);
  const api = await import(join(work, 'SourceCredentialStore.ts'));
  const pairing = await import(join(work, 'PairingStore.ts'));
  const secretStore = await import(join(work, 'SecretStore.ts'));
  const owner = new api.SourceCredentialStore(new pairing.PairingStore());
  const peer = '11111111-1111-4111-8111-111111111111';
  const candidate = new Uint8Array(32).fill(7);

  // Source load does not consult wireless enabled state or open the receiver approval prompt.
  pairing.state.trusted = false;
  assert.equal(await owner.existing(peer), null);
  pairing.state.available = false;
  assert.equal(await owner.existing(peer), null);
  pairing.state.available = true;
  assert.equal(await owner.persist(peer, 'Mac Sink', candidate), true);
  assert.equal(pairing.state.trusted, true);
  assert.deepEqual(await owner.existing(peer), candidate);
  candidate.fill(0);

  const effects = readFileSync(join(source, 'session',
    'SessionHandshakePlatformEffects.ets'), 'utf8');
  const loadBranch = effects.slice(effects.indexOf('case CoreSessionEffectKind.LoadCredential:'),
    effects.indexOf('case CoreSessionEffectKind.RequestEnrollmentApproval:'));
  const writeBranch = effects.slice(effects.indexOf('case CoreSessionEffectKind.WriteCredential:'),
    effects.indexOf('case CoreSessionEffectKind.VerifyMutualProof:'));
  assert.match(loadBranch, /loadSourceCredential/);
  assert.match(loadBranch, /if \(this\.host\.side === CoreSessionSide\.Initiator\)[\s\S]*loadSourceCredential/);
  assert.match(writeBranch, /storeSourceCredential/);
  assert.match(effects, /side === CoreSessionSide\.Initiator/);
  assert.match(effects, /CredentialWriteCompleted/);
  process.stdout.write('PASS: Harmony initiator enrollment works with wireless-off source store and reconnect steady secret\n');
} finally {
  rmSync(work, { recursive: true, force: true });
}
