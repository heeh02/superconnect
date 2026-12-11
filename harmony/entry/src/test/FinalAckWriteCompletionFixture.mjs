#!/usr/bin/env node
import assert from 'node:assert/strict';
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));
const ets = join(here, '..', 'main', 'ets');
const sessionSource = join(ets, 'session');
const transportSource = join(ets, 'transport');
const work = mkdtempSync(join(tmpdir(), 'sc-harmony-final-ack-'));

function deferred() {
  let resolve;
  let reject;
  const promise = new Promise((yes, no) => { resolve = yes; reject = no; });
  return { promise, resolve, reject };
}

async function drainMicrotasks() {
  await Promise.resolve();
  await Promise.resolve();
}

function isZero(bytes) {
  return bytes.every((value) => value === 0);
}

try {
  writeFileSync(join(work, 'CoreSessionContract.ts'), readFileSync(
    join(sessionSource, 'CoreSessionContract.ets'), 'utf8'));
  const helper = readFileSync(join(sessionSource, 'FinalAckWriteCompletion.ets'), 'utf8')
    .replaceAll("'./CoreSessionContract'", "'./CoreSessionContract.ts'");
  writeFileSync(join(work, 'FinalAckWriteCompletion.ts'), helper);
  writeFileSync(join(work, 'OrderedSocketWriter.ts'), readFileSync(
    join(transportSource, 'OrderedSocketWriter.ets'), 'utf8'));
  writeFileSync(join(work, 'FinalAckOutboundBarrier.ts'), readFileSync(
    join(sessionSource, 'FinalAckOutboundBarrier.ets'), 'utf8'));
  writeFileSync(join(work, 'SessionTerminalTransport.ts'), readFileSync(
    join(sessionSource, 'SessionTerminalTransport.ets'), 'utf8'));
  const api = await import(join(work, 'FinalAckWriteCompletion.ts'));
  const writerApi = await import(join(work, 'OrderedSocketWriter.ts'));
  const barrierApi = await import(join(work, 'FinalAckOutboundBarrier.ts'));
  const terminalApi = await import(join(work, 'SessionTerminalTransport.ts'));

  // Production source contract: ordinary and final frames share one per-owner writer.
  const ownerSource = readFileSync(join(transportSource, 'TcpClientSocketOwner.ets'), 'utf8');
  const sessionRuntimeSource = readFileSync(join(sessionSource, 'Session.ets'), 'utf8');
  const outboundSource = readFileSync(join(sessionSource, 'SessionOutboundRuntime.ets'), 'utf8');
  const driverSource = readFileSync(join(sessionSource, 'SessionHandshakeDriver.ets'), 'utf8');
  const platformEffectsSource = readFileSync(
    join(sessionSource, 'SessionHandshakePlatformEffects.ets'), 'utf8');
  assert.match(ownerSource, /this\.writers\.set\(ownerId, writer\)/);
  assert.match(ownerSource,
    /const sendCompleted = \(bytes: Uint8Array\): Promise<void> => writer\.submit\(bytes\)/);
  assert.match(ownerSource, /new Session\(sendFn, sendCompleted, this\.log\)/);
  assert.match(ownerSource, /this\.writers\.get\(ownerId\)\?\.close\(\)/);
  assert.match(sessionRuntimeSource,
    /this\.outbound\.dispose\(\);[\s\S]*this\.handshake\.dispose\(\)/);
  assert.match(outboundSource, /return submitFinalAckPayload\(/);
  assert.match(platformEffectsSource, /SubmitFinalAuthAck:[\s\S]*finalAckSubmittedEvent\(/);
  assert.match(platformEffectsSource,
    /SubmitFinalAuthAck:[\s\S]*host\.isActive/);
  assert.match(platformEffectsSource,
    /PrepareEnrollment:[\s\S]*host\.isActive/);
  assert.match(platformEffectsSource,
    /WriteCredential:[\s\S]*host\.isActive/);
  assert.match(platformEffectsSource,
    /RequestEnrollmentApproval:[\s\S]*timerToken[\s\S]*75000/);
  assert.match(driverSource,
    /PrepareRecordContext[\s\S]{0,500}recordMaterial\.prepare\(/);
  assert.match(driverSource,
    /ActivateRecords[\s\S]{0,500}recordsActivated\(/);
  assert.match(platformEffectsSource,
    /CommitCapabilities:[\s\S]{0,500}snapshot\(\)\.recordsActive[\s\S]{0,500}releaseFinalAckOutbound\(\)/);
  assert.doesNotMatch(driverSource, /PreparedRecordActivation|activateForCommitCapabilities/);
  assert.match(driverSource, /close && !closeHandled[\s\S]{0,100}terminal\.closeOnce\(\)/);
  assert.doesNotMatch(driverSource, /callbacks\.closeTransport\(\)/);
  assert.match(sessionRuntimeSource, /SessionOutboundRuntime/);
  assert.doesNotMatch(platformEffectsSource,
    /SubmitFinalAuthAck:[\s\S]{0,800}FinalAckSubmitted[\s\S]{0,100}success: true/);

  // An ordinary frame already in flight must settle before the final ACK starts.
  const ordinaryWrite = deferred();
  const finalWrite = deferred();
  const writes = [];
  const orderedWriter = new writerApi.OrderedSocketWriter((bytes) => {
    writes.push(bytes);
    return writes.length === 1 ? ordinaryWrite.promise : finalWrite.promise;
  });
  const ordinaryFrame = new Uint8Array([1, 2, 3]);
  const ordinaryPending = orderedWriter.submit(ordinaryFrame);
  const finalPayload = new Uint8Array([7, 8]);
  let finalFrame;
  const lease = new api.FinalAckWriteLease();
  const finalPending = api.submitFinalAckPayload(
    lease, 7, 11, finalPayload,
    (payload) => {
      finalFrame = new Uint8Array([99, ...payload]);
      return finalFrame;
    },
    (frame) => orderedWriter.submit(frame),
  );
  const successEventPending = api.finalAckSubmittedEvent(
    7, 11, finalPending, () => true);
  await drainMicrotasks();
  assert.equal(writes.length, 1);
  assert.equal(isZero(finalPayload), true);
  assert.equal(isZero(ordinaryFrame), false);
  assert.equal(isZero(finalFrame), false);
  ordinaryWrite.resolve();
  await ordinaryPending;
  await drainMicrotasks();
  assert.equal(writes.length, 2);
  assert.equal(isZero(ordinaryFrame), true);
  finalWrite.resolve();
  const successEvent = await successEventPending;
  assert.equal(successEvent.success, true);
  assert.equal(successEvent.generation, 7);
  assert.equal(successEvent.operation, 11);
  // Write completion only produces an event. Record preparation/activation is owned by
  // ScSecureConnection and is covered by the canonical runtime fixture.
  assert.equal(isZero(finalFrame), true);
  const wrongOperationEvent = await api.finalAckSubmittedEvent(
    7, 999, Promise.resolve(), () => true);
  assert.equal(wrongOperationEvent.success, true);
  // Rust rejects the wrong operation and emits no secure-connection effects.
  const duplicatePayload = new Uint8Array([44]);
  let duplicateBuilt = 0;
  await assert.rejects(api.submitFinalAckPayload(
    lease, 7, 12, duplicatePayload,
    () => { duplicateBuilt += 1; return new Uint8Array([45]); },
    (frame) => orderedWriter.submit(frame)), /duplicate/);
  assert.equal(duplicateBuilt, 0);
  assert.equal(isZero(duplicatePayload), true);

  // Two-phase barrier: final native completion cannot frame/write later ordinary CONTROL.
  const phaseFinalWrite = deferred();
  const phaseOrdinaryWrite = deferred();
  const phaseEvents = [];
  let phaseWrites = 0;
  const phaseWriter = new writerApi.OrderedSocketWriter(() => {
    phaseWrites += 1;
    if (phaseWrites === 2) phaseEvents.push('queued ordinary write');
    return phaseWrites === 1 ? phaseFinalWrite.promise : phaseOrdinaryWrite.promise;
  });
  const phaseBarrier = new barrierApi.FinalAckOutboundBarrier();
  const phaseLease = new api.FinalAckWriteLease();
  const phaseFinalPayload = new Uint8Array([70]);
  const phaseFinalPending = phaseBarrier.beginFinal(20, 91, () =>
    api.submitFinalAckPayload(
      phaseLease, 20, 91, phaseFinalPayload,
      (payload) => new Uint8Array([71, ...payload]),
      (frame) => phaseWriter.submit(frame)));
  let phaseFrame;
  let phaseOrdinaryPending;
  const phaseOrdinaryPayload = new Uint8Array([72, 73]);
  phaseBarrier.submitOrdinary(0, 0, phaseOrdinaryPayload, () => assert.fail(
    'ordinary payload framed before Rust CommitCapabilities'));
  const phaseEventPending = api.finalAckSubmittedEvent(
    20, 91, phaseFinalPending, () => true);
  await drainMicrotasks();
  assert.equal(phaseWrites, 1);
  assert.equal(phaseFrame, undefined);
  assert.equal(isZero(phaseOrdinaryPayload), false);
  phaseEvents.push('final native end');
  phaseFinalWrite.resolve();
  const phaseEvent = await phaseEventPending;
  phaseEvents.push('FinalAckSubmitted');
  assert.equal(phaseEvent.success, true);
  assert.equal(phaseWrites, 1);
  assert.equal(phaseFrame, undefined);
  let phaseRecordsActive = false;
  phaseEvents.push('PrepareRecordContext');
  phaseEvents.push('RecordsActivated');
  phaseRecordsActive = true;
  phaseEvents.push('CommitCapabilities');
  phaseBarrier.releaseAfterCommitCapabilities((_channel, _flags, payload) => {
    assert.equal(phaseRecordsActive, true);
    phaseEvents.push('queued ordinary frame');
    phaseFrame = new Uint8Array([74, ...payload]);
    phaseOrdinaryPending = phaseWriter.submit(phaseFrame);
  });
  assert.equal(isZero(phaseOrdinaryPayload), true);
  await drainMicrotasks();
  assert.deepEqual(phaseEvents, [
    'final native end', 'FinalAckSubmitted', 'PrepareRecordContext', 'RecordsActivated',
    'CommitCapabilities',
    'queued ordinary frame', 'queued ordinary write',
  ]);
  assert.equal(isZero(phaseFrame), false);
  phaseOrdinaryWrite.resolve();
  await phaseOrdinaryPending;
  assert.equal(isZero(phaseFrame), true);

  const openBarrier = new barrierApi.FinalAckOutboundBarrier();
  const openPayload = new Uint8Array([82]);
  let openSnapshot;
  assert.equal(openBarrier.submitOrdinary(
    0, 0, openPayload, (_channel, _flags, payload) => { openSnapshot = payload.slice(); }), true);
  assert.deepEqual(openSnapshot, new Uint8Array([82]));
  assert.equal(isZero(openPayload), true);
  const releasedBarrier = new barrierApi.FinalAckOutboundBarrier();
  await releasedBarrier.beginFinal(24, 131, () => Promise.resolve());
  releasedBarrier.releaseAfterCommitCapabilities(() => {});
  const releasedPayload = new Uint8Array([83]);
  assert.equal(releasedBarrier.submitOrdinary(0, 0, releasedPayload, () => {}), true);
  assert.equal(isZero(releasedPayload), true);

  // Final failure terminalizes the barrier, wipes raw queued payload, and never frames/sends it.
  const barrierFailureWrite = deferred();
  let barrierFailureWrites = 0;
  const barrierFailureWriter = new writerApi.OrderedSocketWriter(() => {
    barrierFailureWrites += 1; return barrierFailureWrite.promise;
  });
  const failureBarrier = new barrierApi.FinalAckOutboundBarrier();
  const failureBarrierLease = new api.FinalAckWriteLease();
  const failureBarrierPending = failureBarrier.beginFinal(21, 101, () =>
    api.submitFinalAckPayload(
      failureBarrierLease, 21, 101, new Uint8Array([75]),
      (payload) => new Uint8Array([76, ...payload]),
      (frame) => barrierFailureWriter.submit(frame)));
  const failureQueued = new Uint8Array([77]);
  let failureFramed = 0;
  failureBarrier.submitOrdinary(0, 0, failureQueued, () => { failureFramed += 1; });
  const failureBarrierEventPending = api.finalAckSubmittedEvent(
    21, 101, failureBarrierPending, () => true);
  await drainMicrotasks();
  barrierFailureWrite.reject(new Error('final native failure'));
  const failureBarrierEvent = await failureBarrierEventPending;
  assert.equal(failureBarrierEvent.success, false);
  assert.equal(isZero(failureQueued), true);
  assert.equal(failureFramed, 0);
  assert.equal(barrierFailureWrites, 1);
  let failureCloseCount = 0;
  const failureTerminal = new terminalApi.SessionTerminalTransport(
    () => { failureCloseCount += 1; }, () => {});
  const terminalPayload = new Uint8Array([79]);
  failureTerminal.effectThenClose(() => {
    assert.equal(failureBarrier.submitOrdinary(0, 0, terminalPayload, () => {
      failureFramed += 1;
    }), false);
  }, 'terminal error send failed');
  failureTerminal.closeOnce();
  assert.equal(failureCloseCount, 1);
  assert.equal(isZero(terminalPayload), true);
  assert.equal(failureFramed, 0);

  // A queued framing/send exception wipes all remaining payloads and cleanup still closes once.
  const releaseFailureBarrier = new barrierApi.FinalAckOutboundBarrier();
  await releaseFailureBarrier.beginFinal(23, 121, () => Promise.resolve());
  const releaseFailureFirst = new Uint8Array([80]);
  const releaseFailureSecond = new Uint8Array([81]);
  releaseFailureBarrier.submitOrdinary(0, 0, releaseFailureFirst, () => assert.fail());
  releaseFailureBarrier.submitOrdinary(0, 0, releaseFailureSecond, () => assert.fail());
  assert.throws(() => releaseFailureBarrier.releaseAfterCommitCapabilities(() => {
    throw new Error('frame construction failed');
  }), /frame construction failed/);
  assert.equal(isZero(releaseFailureFirst), true);
  assert.equal(isZero(releaseFailureSecond), true);
  let releaseFailureCloseCount = 0;
  const releaseFailureTerminal = new terminalApi.SessionTerminalTransport(
    () => { releaseFailureCloseCount += 1; }, () => {});
  releaseFailureTerminal.effectThenClose(
    () => { throw new Error('terminal error framing failed'); }, 'best effort failed');
  releaseFailureTerminal.closeOnce();
  assert.equal(releaseFailureCloseCount, 1);

  // A write-complete event rejected by Rust keeps ordinary payload raw until terminal cleanup.
  const wrongBarrier = new barrierApi.FinalAckOutboundBarrier();
  const wrongPending = wrongBarrier.beginFinal(22, 111, () => Promise.resolve());
  const wrongQueued = new Uint8Array([78]);
  let wrongFramed = 0;
  wrongBarrier.submitOrdinary(0, 0, wrongQueued, () => { wrongFramed += 1; });
  const wrongBarrierEvent = await api.finalAckSubmittedEvent(22, 111, wrongPending, () => true);
  assert.equal(wrongBarrierEvent.success, true);
  assert.equal(wrongFramed, 0);
  assert.equal(isZero(wrongQueued), false);
  wrongBarrier.cancel();
  assert.equal(isZero(wrongQueued), true);
  assert.equal(wrongFramed, 0);

  // A failed prior write latches terminal, rejects the queued final ACK, and wipes both frames.
  const priorFailure = deferred();
  let priorFailureWrites = 0;
  const failingWriter = new writerApi.OrderedSocketWriter(() => {
    priorFailureWrites += 1;
    return priorFailure.promise;
  });
  const priorFrame = new Uint8Array([10, 11]);
  const priorPending = failingWriter.submit(priorFrame);
  const rejectedPayload = new Uint8Array([12, 13]);
  let rejectedFrame;
  const rejectedLease = new api.FinalAckWriteLease();
  const rejectedPending = api.submitFinalAckPayload(
    rejectedLease, 8, 21, rejectedPayload,
    (payload) => { rejectedFrame = new Uint8Array([55, ...payload]); return rejectedFrame; },
    (frame) => failingWriter.submit(frame));
  const rejectedEventPending = api.finalAckSubmittedEvent(
    8, 21, rejectedPending, () => true);
  const priorRejected = assert.rejects(priorPending, /prior failed/);
  priorFailure.reject(new Error('prior failed'));
  await priorRejected;
  const rejectedEvent = await rejectedEventPending;
  assert.equal(rejectedEvent.success, false);
  assert.equal(priorFailureWrites, 1);
  assert.equal(isZero(priorFrame), true);
  assert.equal(isZero(rejectedPayload), true);
  assert.equal(isZero(rejectedFrame), true);

  // A failure of the final socket write never advances authentication and wipes its frame.
  const finalFailure = deferred();
  const finalFailWriter = new writerApi.OrderedSocketWriter(() => finalFailure.promise);
  const finalFailPayload = new Uint8Array([20, 21]);
  let finalFailFrame;
  const finalFailPending = api.submitFinalAckPayload(
    new api.FinalAckWriteLease(), 9, 31, finalFailPayload,
    (payload) => { finalFailFrame = new Uint8Array([66, ...payload]); return finalFailFrame; },
    (frame) => finalFailWriter.submit(frame));
  const finalFailEventPending = api.finalAckSubmittedEvent(
    9, 31, finalFailPending, () => true);
  await drainMicrotasks();
  finalFailure.reject(new Error('final failed'));
  const finalFailEvent = await finalFailEventPending;
  assert.equal(finalFailEvent.success, false);
  assert.equal(isZero(finalFailPayload), true);
  assert.equal(isZero(finalFailFrame), true);

  // Dispose cancels the lease; close wipes in-flight and queued frames before late completion.
  const closingWrite = deferred();
  let closingWrites = 0;
  const closingWriter = new writerApi.OrderedSocketWriter(() => {
    closingWrites += 1;
    return closingWrite.promise;
  });
  const closingPriorFrame = new Uint8Array([30, 31]);
  const closingPrior = closingWriter.submit(closingPriorFrame);
  const closingPayload = new Uint8Array([32, 33]);
  let closingFinalFrame;
  const closingLease = new api.FinalAckWriteLease();
  const closingFinal = api.submitFinalAckPayload(
    closingLease, 10, 41, closingPayload,
    (payload) => { closingFinalFrame = new Uint8Array([77, ...payload]); return closingFinalFrame; },
    (frame) => closingWriter.submit(frame));
  let ownerActive = true;
  const closingEventPending = api.finalAckSubmittedEvent(
    10, 41, closingFinal, () => ownerActive);
  await drainMicrotasks();
  ownerActive = false;
  closingLease.cancel();
  closingWriter.close();
  // The native send may still reference its backing buffer: only queued frames wipe immediately.
  assert.equal(isZero(closingPriorFrame), false);
  assert.equal(isZero(closingPayload), true);
  assert.equal(isZero(closingFinalFrame), true);
  const closingPriorRejected = assert.rejects(closingPrior, /closed/);
  closingWrite.resolve();
  await closingPriorRejected;
  assert.equal(isZero(closingPriorFrame), true);
  const closingEvent = await closingEventPending;
  assert.equal(closingEvent.success, false);
  assert.equal(closingWrites, 1);

  // Lease cancellation alone rejects a late successful socket completion.
  const lateWrite = deferred();
  const lateWriter = new writerApi.OrderedSocketWriter(() => lateWrite.promise);
  const latePayload = new Uint8Array([40]);
  let lateFrame;
  const lateLease = new api.FinalAckWriteLease();
  const latePending = api.submitFinalAckPayload(
    lateLease, 11, 51, latePayload,
    (payload) => { lateFrame = new Uint8Array([88, ...payload]); return lateFrame; },
    (frame) => lateWriter.submit(frame));
  const lateEventPending = api.finalAckSubmittedEvent(
    11, 51, latePending, () => true);
  await drainMicrotasks();
  lateLease.cancel();
  lateWrite.resolve();
  const lateEvent = await lateEventPending;
  assert.equal(lateEvent.success, false);
  assert.equal(isZero(latePayload), true);
  assert.equal(isZero(lateFrame), true);

  // Terminal writers reject new ownership immediately and erase the rejected bytes.
  let terminalWrites = 0;
  const terminalWriter = new writerApi.OrderedSocketWriter(() => {
    terminalWrites += 1;
    return Promise.reject(new Error('terminal failure'));
  });
  const firstTerminalFrame = new Uint8Array([50]);
  await assert.rejects(terminalWriter.submit(firstTerminalFrame), /terminal failure/);
  const afterTerminalFrame = new Uint8Array([51]);
  await assert.rejects(terminalWriter.submit(afterTerminalFrame), /terminal failure/);
  assert.equal(terminalWrites, 1);
  assert.equal(isZero(firstTerminalFrame), true);
  assert.equal(isZero(afterTerminalFrame), true);
  const alreadyClosed = new writerApi.OrderedSocketWriter(() => Promise.resolve());
  alreadyClosed.close();
  const closedFrame = new Uint8Array([52]);
  await assert.rejects(alreadyClosed.submit(closedFrame), /closed/);
  assert.equal(isZero(closedFrame), true);

  // Synchronous platform and framing failures also consume every sensitive buffer.
  const syncWriter = new writerApi.OrderedSocketWriter(() => { throw new Error('sync write'); });
  const syncFrame = new Uint8Array([60]);
  await assert.rejects(syncWriter.submit(syncFrame), /sync write/);
  assert.equal(isZero(syncFrame), true);
  const frameFailurePayload = new Uint8Array([61]);
  await assert.rejects(api.submitFinalAckPayload(
    new api.FinalAckWriteLease(), 12, 61, frameFailurePayload,
    () => { throw new Error('frame failed'); },
    () => Promise.resolve()), /frame failed/);
  assert.equal(isZero(frameFailurePayload), true);
  const submitFailurePayload = new Uint8Array([62]);
  let submitFailureFrame;
  await assert.rejects(api.submitFinalAckPayload(
    new api.FinalAckWriteLease(), 13, 71, submitFailurePayload,
    (payload) => { submitFailureFrame = new Uint8Array([99, ...payload]); return submitFailureFrame; },
    () => { throw new Error('submit failed'); }), /submit failed/);
  assert.equal(isZero(submitFailurePayload), true);
  assert.equal(isZero(submitFailureFrame), true);
  const invalidPayload = new Uint8Array([63]);
  await assert.rejects(api.submitFinalAckPayload(
    new api.FinalAckWriteLease(), 0, 1, invalidPayload,
    () => new Uint8Array([1]), () => Promise.resolve()), /invalid/);
  assert.equal(isZero(invalidPayload), true);

  // Even a resolved write cannot report success after the owner has been disposed.
  const disposedEvent = await api.finalAckSubmittedEvent(
    14, 81, Promise.resolve(), () => false);
  assert.equal(disposedEvent.success, false);

  process.stdout.write('FinalAckWriteCompletion fixture: ordering/failure/cancel/zeroize passed\n');
} finally {
  rmSync(work, { recursive: true, force: true });
}
