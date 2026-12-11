#!/usr/bin/env node
import assert from 'node:assert/strict';
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));
const ets = join(here, '..', 'main', 'ets');
const work = mkdtempSync(join(tmpdir(), 'sc-motion-coalescer-'));

mkdirSync(join(work, 'input'));
mkdirSync(join(work, 'protocol'));
mkdirSync(join(work, 'session'));
writeFileSync(join(work, 'protocol', 'InputCodec.ts'), `
export enum InputType { TouchDown = 0, TouchMove = 1, TouchUp = 2, Hover = 3,
  KeyDown = 4, KeyUp = 5, Scroll = 6, Zoom = 7 }
export enum InputTool { Finger = 0, Pen = 1, Eraser = 2, Mouse = 3 }
export const encodeInput = (event) => {
  const bytes = new Uint8Array(44); const view = new DataView(bytes.buffer);
  bytes[0] = event.type; view.setFloat32(12, event.x, true); view.setFloat32(16, event.y, true);
  return bytes;
};
`);
writeFileSync(join(work, 'protocol', 'FrameCodec.ts'), `
export enum Channel { CONTROL = 0, VIDEO = 1, INPUT = 2, AUDIO = 3, STATS = 4 }
export const encodeFrame = (channel, _flags, payload) => Uint8Array.from([channel, ...payload]);
export class FrameDecoder { push(bytes) { return [{ channel: bytes[0], payload: bytes.subarray(1) }]; } }
`);
writeFileSync(join(work, 'session', 'ControlEnvelopeRuntime.ts'), `
export const encodeControlText = (text) => text.length === 0 ? null
  : new TextEncoder().encode(JSON.stringify({ type: 'text', text }));
`);
const source = readFileSync(join(ets, 'input', 'MotionCoalescer.ets'), 'utf8')
  .replace("../protocol/InputCodec", "../protocol/InputCodec.ts");
writeFileSync(join(work, 'input', 'MotionCoalescer.ts'), source);
const senderSource = readFileSync(join(ets, 'input', 'FrameInputSender.ets'), 'utf8')
  .replace("../protocol/FrameCodec", "../protocol/FrameCodec.ts")
  .replace("../protocol/InputCodec", "../protocol/InputCodec.ts")
  .replace("../session/ControlEnvelopeRuntime", "../session/ControlEnvelopeRuntime.ts")
  .replace("./MotionCoalescer", "./MotionCoalescer.ts")
  .replace("import type { InputSender } from './Sender';", 'interface InputSender {}')
  .replace("import util from '@ohos.util';",
    'const util = { TextEncoder: class { encodeInto(value) { return new globalThis.TextEncoder().encode(value); } } };')
  .replace("import systemDateTime from '@ohos.systemDateTime';",
    'const systemDateTime = { TimeType: { STARTUP: 0 }, getUptime: () => 0 };')
  .replace('private encoder: util.TextEncoder =', 'private encoder =');
writeFileSync(join(work, 'input', 'FrameInputSender.ts'), senderSource);

class FakeScheduler {
  now = 0;
  nextId = 1;
  scheduled = 0;
  cancelled = 0;
  tasks = new Map();

  nowMs() { return this.now; }
  scheduleOnce(callback, delayMs) {
    const id = this.nextId++;
    this.tasks.set(id, { callback, due: this.now + delayMs });
    this.scheduled++;
    return id;
  }
  cancel(id) {
    if (this.tasks.delete(id)) this.cancelled++;
  }
  advanceTo(now) {
    this.now = now;
    for (;;) {
      const ready = [...this.tasks.entries()].filter(([, task]) => task.due <= this.now);
      if (ready.length === 0) return;
      ready.sort((a, b) => a[1].due - b[1].due);
      const [id, task] = ready[0];
      this.tasks.delete(id);
      task.callback();
    }
  }
}

const event = (type, tool, x, y, historical = false) => ({
  type, tool, buttons: 0, flags: 0, timestampMs: 0x01020304,
  x, y, pressure: 0.5, tiltX: -2, tiltY: 3,
  scrollX: 0, scrollY: 0, keyCode: 0, pointerId: 7, historical,
});

let passed = 0;
const test = (name, body) => {
  body();
  passed++;
  process.stdout.write(`ok: ${name}\n`);
};

try {
  const { MotionCoalescer } = await import(join(work, 'input', 'MotionCoalescer.ts'));
  const { FrameInputSender } = await import(join(work, 'input', 'FrameInputSender.ts'));
  const frame = await import(join(work, 'protocol', 'FrameCodec.ts'));
  const input = await import(join(work, 'protocol', 'InputCodec.ts'));

  test('absolute motion actively flushes the latest stopped position', () => {
    const scheduler = new FakeScheduler();
    const sent = [];
    scheduler.now = 100;
    const coalescer = new MotionCoalescer(scheduler, (sample) => sent.push(sample), 4);
    coalescer.submit(event(input.InputType.TouchMove, input.InputTool.Pen, 0.1, 0.2));
    scheduler.now = 101;
    coalescer.submit(event(input.InputType.TouchMove, input.InputTool.Pen, 0.3, 0.4));
    scheduler.now = 102;
    coalescer.submit(event(input.InputType.TouchMove, input.InputTool.Pen, 0.9, 0.8));
    assert.equal(sent.length, 1);
    assert.equal(scheduler.tasks.size, 1);
    scheduler.advanceTo(104);
    assert.deepEqual(sent.map((sample) => [sample.x, sample.y]), [[0.1, 0.2], [0.9, 0.8]]);
    assert.equal(scheduler.tasks.size, 0);
  });

  test('relative mouse motion accumulates every throttled delta', () => {
    const scheduler = new FakeScheduler();
    const sent = [];
    scheduler.now = 200;
    const coalescer = new MotionCoalescer(scheduler, (sample) => sent.push(sample), 4);
    coalescer.submit(event(input.InputType.Hover, input.InputTool.Mouse, 1, 2));
    scheduler.now = 201;
    coalescer.submit(event(input.InputType.Hover, input.InputTool.Mouse, 3, -1));
    scheduler.now = 202;
    coalescer.submit(event(input.InputType.Hover, input.InputTool.Mouse, 4, 5));
    scheduler.advanceTo(204);
    assert.deepEqual(sent.map((sample) => [sample.x, sample.y]), [[1, 2], [7, 4]]);
  });

  test('absolute and relative pending motion remain distinct and ordered', () => {
    const scheduler = new FakeScheduler();
    const sent = [];
    scheduler.now = 300;
    const coalescer = new MotionCoalescer(scheduler, (sample) => sent.push(sample), 4);
    coalescer.submit(event(input.InputType.TouchMove, input.InputTool.Pen, 0.1, 0.2));
    scheduler.now = 301;
    coalescer.submit(event(input.InputType.Hover, input.InputTool.Mouse, 2, 3));
    scheduler.now = 302;
    coalescer.submit(event(input.InputType.TouchMove, input.InputTool.Pen, 0.7, 0.8));
    scheduler.now = 303;
    coalescer.submit(event(input.InputType.Hover, input.InputTool.Mouse, 5, 7));
    scheduler.advanceTo(304);
    assert.deepEqual(sent.slice(1).map((sample) => [sample.tool, sample.x, sample.y]),
      [[input.InputTool.Pen, 0.7, 0.8], [input.InputTool.Mouse, 7, 10]]);
  });

  test('every edge input flushes motion before the edge', () => {
    const edgeTypes = [input.InputType.TouchDown, input.InputType.TouchUp,
      input.InputType.KeyDown, input.InputType.KeyUp, input.InputType.Scroll, input.InputType.Zoom];
    for (const edgeType of edgeTypes) {
      const scheduler = new FakeScheduler();
      const sent = [];
      scheduler.now = 400;
      const coalescer = new MotionCoalescer(scheduler, (sample) => sent.push(sample), 4);
      coalescer.submit(event(input.InputType.TouchMove, input.InputTool.Pen, 1, 1));
      scheduler.now = 401;
      coalescer.submit(event(input.InputType.TouchMove, input.InputTool.Pen, 2, 2));
      scheduler.now = 402;
      coalescer.submit(event(edgeType, input.InputTool.Finger, 0, 0));
      assert.deepEqual(sent.map((sample) => [sample.type, sample.x]),
        [[input.InputType.TouchMove, 1], [input.InputType.TouchMove, 2], [edgeType, 0]]);
      assert.equal(scheduler.tasks.size, 0);
    }
  });

  test('historical samples bypass and do not move the live throttle window', () => {
    const scheduler = new FakeScheduler();
    const sent = [];
    scheduler.now = 500;
    const coalescer = new MotionCoalescer(scheduler, (sample) => sent.push(sample), 4);
    coalescer.submit(event(input.InputType.TouchMove, input.InputTool.Pen, 1, 1));
    scheduler.now = 501;
    coalescer.submit(event(input.InputType.TouchMove, input.InputTool.Pen, 2, 2));
    scheduler.now = 502;
    coalescer.submit(event(input.InputType.TouchMove, input.InputTool.Pen, -1, -1, true));
    scheduler.advanceTo(504);
    assert.deepEqual(sent.map((sample) => sample.x), [1, -1, 2]);
  });

  test('lifecycle reset flushes once, cancels idempotently, and starts fresh', () => {
    const scheduler = new FakeScheduler();
    const sent = [];
    scheduler.now = 600;
    const coalescer = new MotionCoalescer(scheduler, (sample) => sent.push(sample), 4);
    coalescer.submit(event(input.InputType.TouchMove, input.InputTool.Pen, 1, 1));
    scheduler.now = 601;
    coalescer.submit(event(input.InputType.TouchMove, input.InputTool.Pen, 2, 2));
    coalescer.flushAndReset();
    coalescer.flushAndReset();
    assert.deepEqual(sent.map((sample) => sample.x), [1, 2]);
    assert.equal(scheduler.cancelled, 1);
    assert.equal(scheduler.tasks.size, 0);
    coalescer.submit(event(input.InputType.TouchMove, input.InputTool.Pen, 3, 3));
    assert.deepEqual(sent.map((sample) => sample.x), [1, 2, 3]);
  });

  test('50k samples retain one timer and at most two bounded pending outputs', () => {
    const scheduler = new FakeScheduler();
    const sent = [];
    scheduler.now = 700;
    const coalescer = new MotionCoalescer(scheduler, (sample) => sent.push(sample), 4);
    coalescer.submit(event(input.InputType.TouchMove, input.InputTool.Pen, 0, 0));
    scheduler.now = 701;
    for (let i = 0; i < 50_000; i++) {
      const relative = (i & 1) === 0;
      coalescer.submit(event(input.InputType.TouchMove,
        relative ? input.InputTool.Mouse : input.InputTool.Pen, relative ? 1 : i, relative ? -1 : i));
    }
    assert.equal(scheduler.tasks.size, 1);
    assert.equal(scheduler.scheduled, 1);
    coalescer.flush();
    assert.equal(sent.length, 3);
    assert.equal(scheduler.tasks.size, 0);
  });

  test('injected monotonic time and encoded coordinates survive wall-clock rollback', () => {
    const scheduler = new FakeScheduler();
    const sent = [];
    const originalDateNow = Date.now;
    Date.now = () => -9_999_999;
    try {
      scheduler.now = 800;
      const coalescer = new MotionCoalescer(scheduler, (sample) => sent.push(sample), 4);
      coalescer.submit(event(input.InputType.Hover, input.InputTool.Mouse, 1.25, -2.5));
      scheduler.now = 801;
      coalescer.submit(event(input.InputType.Hover, input.InputTool.Mouse, 2.75, 4.5));
      scheduler.advanceTo(804);
      const bytes = input.encodeInput(sent[1]);
      assert.equal(bytes.length, 44);
      const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
      assert.equal(view.getFloat32(12, true), 2.75);
      assert.equal(view.getFloat32(16, true), 4.5);
    } finally {
      Date.now = originalDateNow;
    }
  });

  test('real frame sender flushes motion before edge, text, and lifecycle reset', () => {
    const scheduler = new FakeScheduler();
    const encoded = [];
    scheduler.now = 900;
    const sender = new FrameInputSender((bytes) => encoded.push(bytes), scheduler);
    sender.sendInput(event(input.InputType.TouchMove, input.InputTool.Pen, 1, 1));
    scheduler.now = 901;
    sender.sendInput(event(input.InputType.TouchMove, input.InputTool.Pen, 2, 2));
    scheduler.now = 902;
    sender.sendInput(event(input.InputType.TouchDown, input.InputTool.Finger, 0, 0));

    scheduler.now = 903;
    sender.sendInput(event(input.InputType.TouchMove, input.InputTool.Pen, 3, 3));
    sender.sendText('x');

    sender.sendInput(event(input.InputType.TouchMove, input.InputTool.Pen, 4, 4));
    sender.flushAndReset();
    sender.flushAndReset();
    sender.sendInput(event(input.InputType.TouchMove, input.InputTool.Pen, 5, 5));

    const decoder = new frame.FrameDecoder();
    const frames = encoded.flatMap((bytes) => decoder.push(bytes));
    assert.deepEqual(frames.map((item) => item.channel),
      [frame.Channel.INPUT, frame.Channel.INPUT, frame.Channel.INPUT,
        frame.Channel.INPUT, frame.Channel.CONTROL, frame.Channel.INPUT, frame.Channel.INPUT]);
    const inputTypes = frames.filter((item) => item.channel === frame.Channel.INPUT)
      .map((item) => item.payload[0]);
    assert.deepEqual(inputTypes, [input.InputType.TouchMove, input.InputType.TouchMove,
      input.InputType.TouchDown, input.InputType.TouchMove,
      input.InputType.TouchMove, input.InputType.TouchMove]);
    assert.equal(frames.filter((item) => item.channel === frame.Channel.INPUT)
      .every((item) => item.payload.length === 44), true);
    assert.equal(new TextDecoder().decode(frames[4].payload), '{"type":"text","text":"x"}');
    assert.equal(scheduler.tasks.size, 0);
  });

  process.stdout.write(`MotionCoalescer fixture: ${passed} passed, 0 failed\n`);
} finally {
  rmSync(work, { recursive: true, force: true });
}
