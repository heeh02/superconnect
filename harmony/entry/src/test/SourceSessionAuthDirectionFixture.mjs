#!/usr/bin/env node
import assert from 'node:assert/strict';
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));
const sourcePath = join(here, '..', 'main', 'ets', 'services', 'wireless',
  'SessionAuthCryptography.ets');
const work = mkdtempSync(join(tmpdir(), 'sc-harmony-source-auth-direction-'));
try {
  const source = readFileSync(sourcePath, 'utf8').replace(
    "import sc from 'libsuperconnect.so';", 'const sc = {};');
  const modulePath = join(work, 'SessionAuthCryptography.ts');
  writeFileSync(modulePath, source);
  const { AuthProofDirections } = await import(modulePath);
  const local = '22222222-2222-4222-8222-222222222222';
  const peer = '11111111-1111-4111-8111-111111111111';
  const nonce = new Uint8Array(32);
  const sourceProof = AuthProofDirections.macToTablet(local, peer, nonce);
  const peerProof = AuthProofDirections.tabletToMac(local, peer, nonce);
  assert.notEqual(sourceProof.proverId, sourceProof.verifierId);
  assert.equal(sourceProof.proverId, local);
  assert.equal(sourceProof.verifierId, peer);
  assert.equal(peerProof.proverId, peer);
  assert.equal(peerProof.verifierId, local);
  const sourceEffects = readFileSync(join(here, '..', 'main', 'ets', 'session',
    'SourceSessionHandshakeEffects.ets'), 'utf8');
  assert.match(sourceEffects, /this\.host\.localPeerId\(\), this\.host\.peerId\(\)/);
  assert.doesNotMatch(sourceEffects, /this\.host\.peerId\(\), this\.host\.peerId\(\)/);
  process.stdout.write('PASS: Harmony source AuthProof directions keep distinct local and peer IDs\n');
} finally {
  rmSync(work, { recursive: true, force: true });
}
