#!/usr/bin/env node
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));
const source = readFileSync(join(here, '..', 'main', 'ets', 'session',
  'SourceSessionWireEffects.ets'), 'utf8');
const owner = readFileSync(join(here, '..', 'main', 'ets', 'services', 'connection', 'role',
  'SourceConnectionOwner.ets'), 'utf8');
assert.match(source, /sealed = await seal\(fields, payload\)/);
assert.match(source, /if \(!canSend\(\)\)/);
assert.match(source, /if \(!transferred\) sealed\?\.fill\(0\)/);
assert.match(owner, /async processCapture/);
assert.match(owner, /await session\.sendVideoAccessUnit/);

let active = true;
let writes = 0;
let releaseSeal;
const seal = new Promise((resolve) => { releaseSeal = resolve; });
const payload = new Uint8Array([9, 8, 7]);
let sealed = null;
let transferred = false;
const send = async () => {
  try {
    sealed = await seal;
    if (!active) throw new Error('source session stopped during video seal');
    writes += 1;
    transferred = true;
  } finally {
    payload.fill(0);
    if (!transferred) sealed?.fill(0);
  }
};
const pending = send();
active = false;
releaseSeal(new Uint8Array([1, 2, 3]));
await assert.rejects(pending, /source session stopped/);
assert.equal(writes, 0, 'late native seal must not be submitted after stop');
assert.deepEqual(payload, new Uint8Array([0, 0, 0]));
assert.deepEqual(sealed, new Uint8Array([0, 0, 0]));
process.stdout.write('PASS: delayed source seal is zeroized and not sent after stop\n');
