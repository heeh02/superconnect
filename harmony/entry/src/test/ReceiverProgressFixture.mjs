#!/usr/bin/env node
import assert from 'node:assert/strict';
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));
const source = join(here, '..', 'main', 'ets', 'services', 'connection', 'ReceiverProgress.ets');
const work = mkdtempSync(join(tmpdir(), 'sc-harmony-progress-'));

function snapshotBytes(phase, bottleneck, generation, counts) {
  const bytes = new Uint8Array(384);
  const view = new DataView(bytes.buffer);
  const u64 = (offset, value) => {
    view.setUint32(offset, value % 4294967296, true);
    view.setUint32(offset + 4, Math.floor(value / 4294967296), true);
  };
  view.setUint32(0, 384, true); view.setUint32(4, 1, true);
  view.setUint32(8, phase, true); view.setUint32(16, bottleneck, true);
  view.setUint32(20, 1, true); view.setUint32(24, 1, true);
  u64(32, generation); u64(40, 10); u64(48, 5); u64(56, 15);
  counts.forEach((value, index) => u64(64 + index * 8, value));
  [7, 7, 7, 7, 0].forEach((value, index) => u64(104 + index * 8, value));
  u64(320, 7); u64(328, 12); u64(336, 3);
  return bytes;
}

function encodeWire(record) {
  assert.equal(record.length, 72);
  const view = new DataView(record.buffer, record.byteOffset, record.byteLength);
  const u64 = (offset) => view.getUint32(offset, true) +
    view.getUint32(offset + 4, true) * 4294967296;
  assert.equal(view.getUint32(0, true), 72);
  assert.equal(view.getUint32(4, true), 1);
  const values = [24, 32, 40, 48].map(u64);
  const frames = [56, 60, 64, 68].map((offset) => view.getUint32(offset, true));
  return new TextEncoder().encode(JSON.stringify({
    type: 'receiver_progress', schemaVersion: 1,
    sessionGeneration: view.getUint32(8, true), decoderGeneration: u64(16),
    receiverComplete: values[0], decoderSubmitted: values[1],
    decoderOutput: values[2], renderCalled: values[3],
    lastReceiverCompleteFrameId: frames[0], lastDecoderSubmittedFrameId: frames[1],
    lastDecoderOutputFrameId: frames[2], lastRenderCalledFrameId: frames[3],
    awaitingKeyframe: view.getUint32(12, true) === 1,
  }));
}

try {
  writeFileSync(join(work, 'ReceiverProgress.ts'), readFileSync(source, 'utf8'));
  const module = await import(join(work, 'ReceiverProgress.ts'));
  const { CoreReceiverProgressRuntime, ReceiverBottleneckStage,
    ReceiverProgressPhase, ReceiverProgressRecordCodec } = module;

  let now = 100;
  const begins = [];
  const events = [];
  let ignoredEffect = false;
  let snapshot = snapshotBytes(ReceiverProgressPhase.AwaitingAnchor,
    ReceiverBottleneckStage.AwaitingAnchor, 1, [0, 0, 0, 0, 0]);
  const native = {
    coreReceiverProgressAbiVersion: () => 1,
    coreReceiverProgressNowUs: () => ++now,
    coreReceiverProgressBegin: (bytes) => begins.push(bytes.slice()),
    coreReceiverProgressApply: (bytes) => {
      events.push(bytes.slice());
      const effect = new Uint8Array(72);
      const view = new DataView(effect.buffer);
      view.setUint32(0, 72, true); view.setUint32(4, 1, true);
      view.setUint32(8, ignoredEffect ? 4 : 1, true);
      return effect;
    },
    coreReceiverProgressSnapshot: () => snapshot,
    coreReceiverProgressWireEncode: encodeWire,
    coreReceiverProgressWireDecode: () => null,
    coreReceiverProgressClose: () => {},
  };
  const runtime = new CoreReceiverProgressRuntime(native);
  assert.equal(runtime.isAvailable(), true);
  assert.equal(runtime.beginSession(), true);
  assert.equal(begins[0].length, 32);
  assert.equal(new DataView(begins[0].buffer).getUint32(4, true), 1);

  // Metadata-less legacy frames receive a non-zero, monotonic local progress identity.
  assert.equal(runtime.recordReceiverComplete(0, true), 1);
  assert.equal(runtime.recordReceiverComplete(7, false), 7);
  assert.equal(new DataView(events[0].buffer).getUint32(8, true), 1);
  assert.equal(new DataView(events[0].buffer).getUint32(12, true), 1);

  // A full bounded progress tracker reports Capacity/Ignored, but telemetry can never gate the
  // actual decoder submission. This remains essential while Presented has no truthful producer.
  ignoredEffect = true;
  assert.equal(runtime.recordReceiverComplete(8, false), 8);
  ignoredEffect = false;

  snapshot = snapshotBytes(ReceiverProgressPhase.Active,
    ReceiverBottleneckStage.Presented, 1, [1, 1, 1, 1, 0]);
  const value = runtime.snapshot();
  assert.notEqual(value, null);
  assert.deepEqual(value.stageCounts, [1, 1, 1, 1, 0]);
  assert.equal(value.bottleneckStage, ReceiverBottleneckStage.Presented);
  const reportBytes = runtime.wire(value, 9, false);
  assert.notEqual(reportBytes, null);
  const report = JSON.parse(new TextDecoder().decode(reportBytes));
  assert.equal(report.schemaVersion, 1);
  assert.equal(report.decoderGeneration, 9);
  assert.equal(report.awaitingKeyframe, false);
  assert.equal(report.renderCalled, 1);
  assert.equal(Object.hasOwn(report, 'presented'), false); // preserve the schema-v1 wire exactly.

  assert.equal(runtime.resetAfterFatal(), true);
  assert.equal(begins.length, 2);
  assert.equal(new DataView(begins[1].buffer).getUint32(16, true), 2);
  assert.equal(ReceiverProgressRecordCodec.decodeSnapshot(new Uint8Array(383)), null);

  const unavailable = new CoreReceiverProgressRuntime({
    ...native, coreReceiverProgressAbiVersion: () => 0,
  });
  assert.equal(unavailable.isAvailable(), false);
  assert.equal(unavailable.beginSession(), false);
  process.stdout.write('ReceiverProgress fixture: 23 passed, 0 failed\n');
} finally {
  rmSync(work, { recursive: true, force: true });
}
