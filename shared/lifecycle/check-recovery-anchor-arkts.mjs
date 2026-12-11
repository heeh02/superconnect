#!/usr/bin/env node
import assert from 'node:assert/strict';
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));
const root = join(here, '..', '..');
const source = join(root, 'harmony', 'entry', 'src', 'main', 'ets', 'services',
  'connection', 'RecoveryAnchorTransaction.ets');
const work = mkdtempSync(join(tmpdir(), 'sc-recovery-anchor-arkts-'));
const modulePath = join(work, 'RecoveryAnchorTransaction.ts');
const sessionControlSource = join(root, 'harmony', 'entry', 'src', 'main', 'ets', 'session',
  'SessionControlWire.ets');
const sessionControlPath = join(work, 'SessionControlWire.ts');
const sourceText = readFileSync(source, 'utf8');
writeFileSync(modulePath, sourceText
  .replace("import { util } from '@kit.ArkTS';", `const util = {
  TextEncoder: class { encodeInto(value) { return new TextEncoder().encode(value); } },
  TextDecoder: { create: () => ({ decodeToString: (value) => new TextDecoder().decode(value) }) },
};`)
  .replace("import sc from 'libsuperconnect.so';", `const sc = {
  coreMediaRecoveryWireEncode: (value) => value,
  coreMediaRecoveryWireDecode: (value) => value,
  coreKeyframeRequestWireEncode: (value) => value,
  coreKeyframeRequestWireDecode: (value) => value,
  coreInputResetWireEncode: (value) => value,
  coreInputResetWireDecode: (value) => value,
};`));
const sessionControlText = readFileSync(sessionControlSource, 'utf8');
writeFileSync(sessionControlPath, sessionControlText.replace(
  "import sc from 'libsuperconnect.so';", `const sc = {
  coreSessionControlWireEncode: (value) => value,
  coreSessionControlWireDecode: (value) => value,
};`));

try {
  const recovery = await import(modulePath);
  const sessionControl = await import(sessionControlPath);
  const vector = JSON.parse(readFileSync(join(root, 'proto', 'media-recovery-v1.json'), 'utf8'));
  const identity = {
    generationHi: vector.identity.streamGenerationHi,
    generationLo: vector.identity.streamGenerationLo,
    recoveryIdHi: vector.identity.recoveryIdHi,
    recoveryIdLo: vector.identity.recoveryIdLo,
    sourceFrameId: vector.identity.sourceFrameId,
  };
  const tracker = new recovery.RecoveryAnchorTracker();

  for (const kind of [recovery.RecoveryAnchorWireKind.Anchor,
    recovery.RecoveryAnchorWireKind.Accepted, recovery.RecoveryAnchorWireKind.Output]) {
    const encoded = recovery.encodeRecoveryControl(kind, identity);
    assert.equal(encoded.length, 56);
    assert.deepEqual(recovery.decodeRecoveryControl(encoded, kind), identity);
  }
  assert.equal(recovery.encodeRecoveryControl(recovery.RecoveryAnchorWireKind.Anchor,
    { ...identity, sourceFrameId: 0 }), null);
  for (const reason of [null, 'udp_gap', 'udp_reassembly_overflow', 'udp_auth',
    'decoder_backlog', 'decoder_input_failure', 'decoder_not_ready', 'decoder_error',
    'config_rearm']) {
    const encoded = recovery.encodeKeyframeRequest(reason);
    assert.equal(encoded.length, 24);
    assert.notEqual(recovery.decodeKeyframeRequest(encoded), null);
  }
  assert.equal(recovery.encodeKeyframeRequest('other'), null);
  const reset = recovery.encodeInputReset('fullscreen_exit');
  assert.equal(reset.length, 88);
  assert.equal(recovery.decodeInputReset(reset), 'fullscreen_exit');
  assert.equal(recovery.encodeInputReset('bad-reason'), null);
  assert.match(sourceText, /coreMediaRecoveryWireEncode/);
  assert.match(sourceText, /coreKeyframeRequestWireEncode/);
  assert.match(sourceText, /coreInputResetWireEncode/);
  const ping = sessionControl.encodeSessionControl({ kind: sessionControl.SessionControlKind.Ping,
    presence: sessionControl.SESSION_CONTROL_T0, sequence: 7, t0: 123456789, t1: 0, t2: 0 });
  assert.equal(ping.length, 56);
  assert.deepEqual(sessionControl.decodeSessionControl(ping), {
    kind: sessionControl.SessionControlKind.Ping, presence: sessionControl.SESSION_CONTROL_T0,
    sequence: 7, t0: 123456789, t1: 0, t2: 0,
  });
  assert.match(sessionControlText, /coreSessionControlWireEncode/);

  assert.equal(tracker.prepare(identity), true);
  assert.equal(tracker.prepare(identity), true); // duplicate control while pending is idempotent.
  assert.equal(tracker.bind(identity.generationHi, identity.generationLo,
    identity.sourceFrameId, 91, 37), true);
  assert.deepEqual(tracker.stage(recovery.RecoveryAnchorStage.DecoderSubmitted, 91, 36), []);
  assert.deepEqual(tracker.stage(recovery.RecoveryAnchorStage.DecoderSubmitted, 90, 37), []);
  const accepted = tracker.stage(recovery.RecoveryAnchorStage.DecoderSubmitted, 91, 37);
  assert.equal(accepted.length, 1);
  assert.equal(accepted[0].kind, recovery.RecoveryAnchorEffectKind.Accepted);
  assert.deepEqual(tracker.stage(recovery.RecoveryAnchorStage.DecoderSubmitted, 91, 37), []);
  const output = tracker.stage(recovery.RecoveryAnchorStage.DecoderOutput, 91, 37);
  assert.equal(output.length, 1);
  assert.equal(output[0].kind, recovery.RecoveryAnchorEffectKind.Output);
  assert.equal(tracker.prepare(identity), false); // completed duplicate never reopens the barrier.

  const retry = { ...identity, sourceFrameId: identity.sourceFrameId + 1 };
  assert.equal(tracker.prepare(retry), true);
  assert.equal(tracker.bind(retry.generationHi, retry.generationLo, retry.sourceFrameId, 92, 37), true);
  const outputFirst = tracker.stage(recovery.RecoveryAnchorStage.DecoderOutput, 92, 37);
  assert.deepEqual(outputFirst.map((effect) => effect.kind), [
    recovery.RecoveryAnchorEffectKind.Accepted,
    recovery.RecoveryAnchorEffectKind.Output,
  ]);

  for (let cycle = 1; cycle <= 20; cycle += 1) {
    const next = {
      ...identity, recoveryIdLo: identity.recoveryIdLo + cycle,
      sourceFrameId: identity.sourceFrameId + cycle + 1,
    };
    assert.equal(tracker.prepare(next), true);
    assert.equal(tracker.bind(next.generationHi, next.generationLo,
      next.sourceFrameId, 100 + cycle, 37), true);
    assert.equal(tracker.stage(recovery.RecoveryAnchorStage.DecoderSubmitted,
      100 + cycle, 37).length, 1);
    assert.equal(tracker.stage(recovery.RecoveryAnchorStage.DecoderOutput,
      100 + cycle, 37).length, 1);
  }
  console.log('Harmony recovery anchor transaction: 20 cycles and golden vector passed');
} finally {
  rmSync(work, { recursive: true, force: true });
}
