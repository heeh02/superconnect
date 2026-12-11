#!/usr/bin/env node
import assert from 'node:assert/strict';
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));
const source = join(here, '..', 'main', 'ets', 'presentation', 'ReceiverSessionInspector.ets');
const work = mkdtempSync(join(tmpdir(), 'sc-harmony-session-inspector-'));

const presentation = (overrides = {}) => ({
  phase: 7, control: 3, tone: 4, reason: 0, autoAction: 0,
  noticeReason: 0, noticeAction: 0, generation: 9,
  videoWidth: 2880, videoHeight: 1920, listenerReady: true,
  anchorDecoded: true, anchorPresented: false, showsVideo: true,
  ...overrides,
});

const progress = (overrides = {}) => ({
  phase: 2, fatalReason: 0, bottleneckStage: 0,
  trackedFrames: 2, inFlightFrames: 0, sessionGeneration: 9,
  phaseAgeUs: 1000, latestEventAtUs: 2000,
  stageCounts: [41, 40, 39, 38, 0],
  latestSourceFrameIds: [104, 103, 102, 101, 0],
  lastStageLatencyUs: [1000, 2000, 3000, 4000],
  maxStageLatencyUs: [2000, 3000, 4000, 5000],
  ignoredCounts: [0, 0, 0, 0, 0, 0, 0, 0, 0],
  bottleneckSourceFrameId: 0, bottleneckAgeUs: 0,
  resetCount: 0, recoveryCount: 0, fatalCount: 0,
  ...overrides,
});

try {
  const presentationSource = join(here, '..', 'main', 'ets', 'presentation', 'ReceiverPresentationTypes.ets');
  const progressSource = join(here, '..', 'main', 'ets', 'services', 'connection', 'ReceiverProgress.ets');
  writeFileSync(join(work, 'ReceiverPresentationTypes.ts'), readFileSync(presentationSource, 'utf8'));
  writeFileSync(join(work, 'ReceiverProgress.ts'), readFileSync(progressSource, 'utf8'));
  let code = readFileSync(source, 'utf8');
  code = code.replaceAll("../services/connection/ReceiverProgress", './ReceiverProgress.ts');
  code = code.replaceAll("./ReceiverPresentationTypes", './ReceiverPresentationTypes.ts');
  writeFileSync(join(work, 'ReceiverSessionInspector.ts'), code);
  const { receiverSessionInspector } = await import(join(work, 'ReceiverSessionInspector.ts'));

  const waiting = receiverSessionInspector(presentation({ generation: 0 }), null);
  assert.equal(waiting.evidence, '等待接收端证据');
  assert.equal(waiting.receiverComplete, '—');
  assert.equal(waiting.presented, '未提供 · 待系统证据');

  const stale = receiverSessionInspector(presentation({ generation: 10 }), progress());
  assert.equal(stale.evidence, '等待接收端证据');

  const active = receiverSessionInspector(presentation(), progress());
  assert.equal(active.phase, '投屏中');
  assert.equal(active.autoAction, '当前无自动恢复动作');
  assert.equal(active.evidence, '实时接收端证据');
  assert.equal(active.receiverComplete, '41');
  assert.equal(active.decoderSubmitted, '40');
  assert.equal(active.decoderOutput, '39');
  assert.equal(active.renderCalled, '38');
  assert.equal(active.presented, '未提供 · 待系统证据');
  assert.equal(active.bottleneck, '各已观测阶段正常推进');

  const lagging = receiverSessionInspector(
    presentation({ phase: 8, reason: 4, autoAction: 4 }),
    progress({ phase: 3, bottleneckStage: 3, bottleneckAgeUs: 12500 }),
  );
  assert.equal(lagging.phase, '自动恢复中');
  assert.match(lagging.autoAction, /重建解码器/);
  assert.equal(lagging.bottleneck, '首个滞后：解码输出 · 12.5 ms');

  const awaiting = receiverSessionInspector(
    presentation({ phase: 6, autoAction: 3 }),
    progress({ phase: 1, bottleneckStage: 1, stageCounts: [0, 0, 0, 0, 0] }),
  );
  assert.equal(awaiting.bottleneck, '首个滞后：等待可靠锚点');

  const fatal = receiverSessionInspector(
    presentation({ phase: 10, reason: 6 }),
    progress({ phase: 4, bottleneckStage: 6 }),
  );
  assert.equal(fatal.phase, '接收失败');
  assert.equal(fatal.bottleneck, '首个异常：接收端致命错误');

  process.stdout.write('ReceiverSessionInspector fixture: 27 passed, 0 failed\n');
} finally {
  rmSync(work, { recursive: true, force: true });
}
