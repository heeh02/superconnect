#!/usr/bin/env node
import assert from 'node:assert/strict';
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import { tmpdir } from 'node:os';
import { fileURLToPath } from 'node:url';

const here = join(fileURLToPath(new URL('.', import.meta.url)));
const sourcePath = join(here, '..', 'main', 'ets', 'services', 'connection', 'role',
  'SourceRecoveryDriver.ets');
const owner = readFileSync(join(here, '..', 'main', 'ets', 'services', 'connection', 'role',
  'SourceConnectionOwner.ets'), 'utf8');
const work = mkdtempSync(join(tmpdir(), 'sc-harmony-source-recovery-flow-'));

try {
  writeFileSync(join(work, 'RecoveryAnchorTransaction.ts'), `
    export type RecoveryAnchorIdentity = {
      generationHi: number; generationLo: number; recoveryIdHi: number; recoveryIdLo: number;
      sourceFrameId: number;
    };
  `);
  writeFileSync(join(work, 'SourceRecoveryRuntime.ts'), `
    export enum SourceConnectionEffectKind { RefreshDiscovery=1, WaitForPath=2, Dial=3,
      CancelAttempt=4, ArmTimer=5, CancelTimer=6, CloseSession=7, NotifyRecovering=8,
      NotifyConnected=9, NotifyTerminal=10 }
    export class SourceConnectionEffect {}
    export enum SourceConnectionFailure { NetworkDown=1 }
    export class SourceConnectionRecoveryRuntime {}
    export enum SourceMediaRecoveryEffectKind { PauseAuxiliary=1, RequestReliableAnchor=2,
      SubmitReliableAnchor=3, ArmTimeout=4, CancelTimeout=5, ResumeAuxiliary=6,
      FallbackReliable=7, NotifyRecovered=8 }
    export class SourceMediaRecoveryEffect {}
    export class SourceMediaRecoveryRuntime {
      state = 1; recoveryId = 9; timerId = 4; sourceFrameId = 0;
      snapshot() { return { state: this.state, auxiliaryActive: this.state === 1,
        generation: 7, recoveryId: this.state === 1 ? 0 : this.recoveryId,
        timerId: this.timerId, sourceFrameId: this.sourceFrameId, attempt: 1 }; }
      close() {}
      lossDetected() { this.state = 2; return [
        { kind: 1, value: 0, generation: 7, recoveryId: 9, timerId: 0, sourceFrameId: 0 },
        { kind: 2, value: 1, generation: 7, recoveryId: 9, timerId: 0, sourceFrameId: 0 },
        { kind: 4, value: 1, generation: 7, recoveryId: 9, timerId: 4, sourceFrameId: 0 },
      ]; }
      anchorPrepared(_generation, _recoveryId, sourceFrameId) { this.state = 3;
        this.sourceFrameId = sourceFrameId; return [
          { kind: 3, value: 0, generation: 7, recoveryId: 9, timerId: 0, sourceFrameId },
        ]; }
      localSubmitted() { this.state = 4; return []; }
      receiverAccepted() { this.state = 5; return []; }
      receiverOutput() { this.state = 1; this.sourceFrameId = 0; return [
        { kind: 6, value: 0, generation: 7, recoveryId: 9, timerId: 4, sourceFrameId: 1 },
        { kind: 8, value: 0, generation: 7, recoveryId: 9, timerId: 0, sourceFrameId: 1 },
      ]; }
      timeout() { return []; }
      routeUnavailable() { this.state = 6; return [
        { kind: 7, value: 3, generation: 7, recoveryId: 9, timerId: 4, sourceFrameId: this.sourceFrameId },
      ]; }
    }
    export function recoveryIdentity(generation, recoveryId, sourceFrameId) {
      return { generationHi: 0, generationLo: generation, recoveryIdHi: 0,
        recoveryIdLo: recoveryId, sourceFrameId };
    }
  `);
  const source = readFileSync(sourcePath, 'utf8')
    .replaceAll("'../../../session/SourceRecoveryRuntime'", "'./SourceRecoveryRuntime.ts'")
    .replaceAll("'../RecoveryAnchorTransaction'", "'./RecoveryAnchorTransaction.ts'");
  writeFileSync(join(work, 'SourceRecoveryDriver.ts'), source);
  const { SourceMediaRecoveryDriver } = await import(join(work, 'SourceRecoveryDriver.ts'));

  const requests = [];
  const recovered = [];
  const driver = new SourceMediaRecoveryDriver(7, {
    requestKeyframe: (attempt) => requests.push(attempt),
    recovered: (identity) => recovered.push(identity),
    fallback: () => {},
  });
  driver.setPeerSupportsRecovery(true);
  driver.requested();
  assert.deepEqual(requests, [1]);
  assert.equal(driver.needsAnchor(), true, 'loss request must wait for an IDR anchor');
  const identity = driver.prepare(11);
  assert.deepEqual(identity, {
    generationHi: 0, generationLo: 7, recoveryIdHi: 0, recoveryIdLo: 9, sourceFrameId: 11,
  });
  assert.equal(driver.needsAnchor(), false,
    'after IDR anchor preparation, P-frames remain on the same reliable TCP order');
  driver.localSubmitted(identity);
  assert.equal(driver.needsAnchor(), false,
    'local completion waiting for receiver acceptance must not pause reliable P-frames');
  driver.receiverAccepted(identity);
  assert.equal(driver.needsAnchor(), false,
    'receiver acceptance waiting for output must not pause reliable P-frames');
  driver.receiverOutput(identity);
  assert.equal(driver.needsAnchor(), false);
  assert.equal(recovered.length, 2, 'resume and recovered effects preserve the matching identity');
  assert.match(owner, /const mediaRecovery: SourceMediaRecoveryDriver = new SourceMediaRecoveryDriver/);
  assert.match(owner, /const mediaRecovery: SourceMediaRecoveryDriver \| null = this\.mediaRecovery/);
  assert.match(owner, /const recoveryPending: boolean = mediaRecovery\?\.needsAnchor\(\)/);
  assert.doesNotMatch(owner, /state >= 2 && state <= 5/);
  assert.match(owner, /mediaRecovery\?\.localSubmitted\(recovery\)/);
  assert.doesNotMatch(owner, /this\.mediaRecovery\?\.localSubmitted\(recovery\)/);

  const fallbackRequests = [];
  const fallbackReasons = [];
  const fallbackDriver = new SourceMediaRecoveryDriver(7, {
    requestKeyframe: (attempt) => fallbackRequests.push(attempt),
    recovered: () => {},
    fallback: (reason) => fallbackReasons.push(reason),
  });
  fallbackDriver.setPeerSupportsRecovery(true);
  fallbackDriver.requested();
  const fallbackIdentity = fallbackDriver.prepare(12);
  assert.ok(fallbackIdentity, 'strict recovery should create an anchor before route fallback');
  fallbackDriver.setPeerSupportsRecovery(false);
  assert.deepEqual(fallbackReasons, [3], 'route fallback must use the Rust fallback effect');
  const fallbackRequestCount = fallbackRequests.length;
  fallbackDriver.requested();
  assert.equal(fallbackRequests.length, fallbackRequestCount + 1,
    'FallbackReliable must request one ordinary reliable IDR');
  assert.equal(fallbackRequests[fallbackRequests.length - 1], 0,
    'FallbackReliable keyframe request must bypass strict recovery');
  assert.equal(fallbackDriver.needsAnchor(), false,
    'FallbackReliable request must not restart the strict transaction');
  fallbackDriver.close();

  const reliableRequests = [];
  const reliableDriver = new SourceMediaRecoveryDriver(7, {
    requestKeyframe: (attempt) => reliableRequests.push(attempt),
    recovered: () => {}, fallback: () => {},
  });
  reliableDriver.requested();
  assert.deepEqual(reliableRequests, [0],
    'an unsupported peer in Active state still requests an ordinary reliable IDR');
  reliableDriver.close();

  const oldRequests = [];
  const oldOwner = new SourceMediaRecoveryDriver(7, {
    requestKeyframe: (attempt) => oldRequests.push(attempt),
    recovered: () => {}, fallback: () => {},
  });
  oldOwner.setPeerSupportsRecovery(true);
  oldOwner.requested();
  const oldIdentity = oldOwner.prepare(20);
  assert.ok(oldIdentity);
  oldOwner.close();
  oldOwner.localSubmitted(oldIdentity);

  const newRequests = [];
  const newOwner = new SourceMediaRecoveryDriver(7, {
    requestKeyframe: (attempt) => newRequests.push(attempt),
    recovered: () => {}, fallback: () => {},
  });
  newOwner.setPeerSupportsRecovery(true);
  newOwner.requested();
  const newIdentity = newOwner.prepare(21);
  assert.deepEqual(newIdentity, {
    generationHi: 0, generationLo: 7, recoveryIdHi: 0, recoveryIdLo: 9, sourceFrameId: 21,
  }, 'a replacement owner accepts a fresh anchor after the old owner closes');
  assert.deepEqual(newRequests, [1]);
  newOwner.close();
  driver.close();
  process.stdout.write('PASS: Harmony source recovery keeps reliable P-frames flowing after IDR anchor\n');
} finally {
  rmSync(work, { recursive: true, force: true });
}
