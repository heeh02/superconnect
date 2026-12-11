#!/usr/bin/env node
import assert from 'node:assert/strict';
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));
const session = join(here, '..', 'main', 'ets', 'session');
const work = mkdtempSync(join(tmpdir(), 'sc-harmony-source-peer-compat-'));
try {
  const contract = readFileSync(join(session, 'SourcePeerCompatibility.ets'), 'utf8');
  writeFileSync(join(work, 'SourcePeerCompatibility.ts'), contract);
  const api = await import(join(work, 'SourcePeerCompatibility.ts'));
  const valid = { acceptedRole: 'receiver', supportedRoles: ['receiver'],
    frameMetaVersion: 2, capabilityIntentVersion: 2 };
  const accepted = (value) => api.acceptsSourcePeer(value.acceptedRole, value.supportedRoles,
    value.frameMetaVersion, value.capabilityIntentVersion);
  assert.equal(accepted(valid), true);
  for (const invalid of [
    { ...valid, acceptedRole: 'source' },
    { ...valid, supportedRoles: ['source'] },
    { ...valid, frameMetaVersion: 1 },
    { ...valid, capabilityIntentVersion: 1 },
    { acceptedRole: 'receiver', supportedRoles: ['receiver'], frameMetaVersion: 2 },
  ]) assert.equal(accepted(invalid), false);
  const sourceEffects = readFileSync(join(session, 'SourceSessionHandshakeEffects.ets'), 'utf8');
  assert.match(sourceEffects, /if \(!acceptsSourcePeer\(message\.acceptedRole/);
  process.stdout.write('PASS: Harmony source rejects non-receiver, legacy metadata or non-v2 capability peers\n');
} finally {
  rmSync(work, { recursive: true, force: true });
}
