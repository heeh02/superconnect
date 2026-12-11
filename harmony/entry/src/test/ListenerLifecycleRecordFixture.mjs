#!/usr/bin/env node
import assert from 'node:assert/strict';
import { copyFileSync, mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));
const source = join(here, '..', 'main', 'ets', 'services', 'connection',
  'ListenerLifecycleRecordCodec.ets');
const work = mkdtempSync(join(tmpdir(), 'sc-harmony-listener-record-'));
const modulePath = join(work, 'ListenerLifecycleRecordCodec.ts');
copyFileSync(source, modulePath);

const writeU64 = (view, offset, value) => {
  const high = Math.floor(value / 4294967296);
  view.setUint32(offset, value - high * 4294967296, true);
  view.setUint32(offset + 4, high, true);
};

const effect = (fields) => {
  const raw = new Uint8Array(64);
  const view = new DataView(raw.buffer);
  view.setUint32(0, 64, true);
  view.setUint32(4, 1, true);
  view.setUint32(8, fields.kind, true);
  view.setUint32(12, fields.route, true);
  view.setUint32(16, fields.status ?? 0, true);
  view.setUint32(20, fields.backoffStep ?? 0, true);
  writeU64(view, 24, fields.endpointGeneration ?? 0);
  writeU64(view, 32, fields.attemptId ?? 0);
  writeU64(view, 40, fields.timerToken ?? 0);
  writeU64(view, 48, fields.delayMs ?? 0);
  return raw;
};

try {
  const codec = await import(modulePath);
  const config = codec.encodeListenerConfig([1000, 2000, 5000, 10000]);
  const configView = new DataView(config.buffer);
  assert.equal(config.length, 96);
  assert.equal(configView.getUint32(8, true), 1);
  assert.equal(configView.getUint32(12, true), 4);
  assert.equal(configView.getUint32(24, true), 1000);
  assert.equal(configView.getUint32(48, true), 10000);

  const event = codec.encodeListenerEvent({
    kind: 4, route: 2, endpointGeneration: 77, attemptId: 0, timerToken: 0,
  });
  const eventView = new DataView(event.buffer);
  assert.equal(event.length, 48);
  assert.equal(eventView.getUint32(8, true), 4);
  assert.equal(eventView.getUint32(12, true), 2);
  assert.equal(eventView.getUint32(16, true), 77);

  const records = [
    effect({ kind: 1, route: 2, endpointGeneration: 77, attemptId: 9 }),
    effect({ kind: 4, route: 2, timerToken: 10 }),
    effect({ kind: 3, route: 2, timerToken: 11, delayMs: 2000 }),
    effect({
      kind: 5, route: 2, status: 5, backoffStep: 2,
      endpointGeneration: 77, timerToken: 11, delayMs: 2000,
    }),
  ];
  const rawEffects = new Uint8Array(records.length * 64);
  records.forEach((record, index) => rawEffects.set(record, index * 64));
  assert.deepEqual(codec.decodeListenerEffects(rawEffects), [
    { kind: 1, route: 2, status: 0, backoffStep: 0,
      endpointGeneration: 77, attemptId: 9, timerToken: 0, delayMs: 0 },
    { kind: 4, route: 2, status: 0, backoffStep: 0,
      endpointGeneration: 0, attemptId: 0, timerToken: 10, delayMs: 0 },
    { kind: 3, route: 2, status: 0, backoffStep: 0,
      endpointGeneration: 0, attemptId: 0, timerToken: 11, delayMs: 2000 },
    { kind: 5, route: 2, status: 5, backoffStep: 2,
      endpointGeneration: 77, attemptId: 0, timerToken: 11, delayMs: 2000 },
  ]);

  const snapshot = new Uint8Array(96);
  const snapshotView = new DataView(snapshot.buffer);
  snapshotView.setUint32(0, 96, true);
  snapshotView.setUint32(4, 1, true);
  snapshotView.setUint32(8, 1, true);
  snapshotView.setUint32(12, 1, true);
  writeU64(snapshotView, 16, 77);
  writeU64(snapshotView, 24, 77);
  snapshotView.setUint32(32, 3, true);
  snapshotView.setUint32(36, 4, true);
  writeU64(snapshotView, 40, 9);
  writeU64(snapshotView, 64, 11);
  snapshotView.setUint32(76, 2, true);
  writeU64(snapshotView, 80, 12);
  const decoded = codec.decodeListenerSnapshot(snapshot);
  assert.equal(decoded.running, true);
  assert.equal(decoded.wirelessEndpointGeneration, 77);
  assert.equal(decoded.wirelessPhase, 4);
  assert.equal(decoded.wirelessRetryToken, 11);

  const malformed = effect({ kind: 1, route: 2, endpointGeneration: 77, attemptId: 9 });
  writeU64(new DataView(malformed.buffer), 56, 1);
  assert.throws(() => codec.decodeListenerEffects(malformed), /header/);
  assert.throws(() => codec.encodeListenerConfig([2000, 1000]), /retry delay/);
  console.log('PASS: Harmony ArkTS listener ABI record vectors');
} finally {
  rmSync(work, { recursive: true, force: true });
}
