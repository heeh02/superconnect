#!/usr/bin/env node
import assert from 'node:assert/strict';
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));
const work = mkdtempSync(join(tmpdir(), 'sc-harmony-source-media-writer-'));

function deferred() {
  let resolve;
  const promise = new Promise((yes) => { resolve = yes; });
  return { promise, resolve };
}

try {
  const source = readFileSync(join(here, '..', 'main', 'ets', 'transport',
    'OrderedSocketWriter.ets'), 'utf8');
  const socketOwner = readFileSync(join(here, '..', 'main', 'ets', 'transport',
    'SourceTcpSocketOwner.ets'), 'utf8');
  assert.match(socketOwner, /sendMedia\(bytes: Uint8Array, keyframe: boolean\)/);
  assert.match(socketOwner, /writer\.submitMedia\(bytes, keyframe\)/);
  assert.doesNotMatch(socketOwner, /bytes\[1\]/,
    'encrypted outer flags must not infer source keyframe truth');
  writeFileSync(join(work, 'OrderedSocketWriter.ts'), source);
  const { OrderedSocketWriter } = await import(join(work, 'OrderedSocketWriter.ts'));
  const firstWrite = deferred();
  const writes = [];
  const writer = new OrderedSocketWriter((bytes) => {
    writes.push(Array.from(bytes));
    return writes.length === 1 ? firstWrite.promise : Promise.resolve();
  });
  // SC-RECORD data-plane frames carry zero outer flags; the separate boolean is authoritative.
  const frame = (value) => new Uint8Array([1, 0, value]);
  const pending = [
    writer.submitMedia(frame(1), true),
    writer.submitMedia(frame(2), false),
    writer.submitMedia(frame(3), false),
    writer.submitMedia(frame(4), false),
  ];
  await Promise.resolve();
  const newest = writer.submitMedia(frame(5), false);
  assert.ok(newest !== null, 'new P-frame should replace one queued old P-frame');
  firstWrite.resolve();
  await Promise.all([...pending, newest]);
  assert.deepEqual(writes, [[1, 0, 1], [1, 0, 3], [1, 0, 4], [1, 0, 5]],
    'typed IDR fact must survive zero outer flags and evicted media must never reach the socket');
  writer.close();
  process.stdout.write('PASS: Harmony bounded source media writer drops old P-frame without zero-frame write\n');
} finally {
  rmSync(work, { recursive: true, force: true });
}
