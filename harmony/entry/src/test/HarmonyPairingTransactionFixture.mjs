#!/usr/bin/env node
import assert from 'node:assert/strict';
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));
const wireless = join(here, '..', 'main', 'ets', 'services', 'wireless');
const work = mkdtempSync(join(tmpdir(), 'sc-harmony-pairing-transaction-'));
const zero = (bytes) => bytes.every((value) => value === 0);
function deferred() {
  let resolve; let reject;
  const promise = new Promise((yes, no) => { resolve = yes; reject = no; });
  return { promise, resolve, reject };
}
async function drain() { for (let index = 0; index < 12; index++) await Promise.resolve(); }

try {
  writeFileSync(join(work, 'Hilog.ts'), `
const api = { warn: (..._args: Object[]): void => {} }; export default api;
`);
  writeFileSync(join(work, 'AbilityKit.ts'), 'export const common = {};\n');
  writeFileSync(join(work, 'Preferences.ts'), `
export const state = { persisted: '[]', working: '[]', unavailable: false,
  flushSteps: [] as Object[], calls: [] as string[] };
class Preferences {
  getSync(_key: string, fallback: string): string { return state.persisted || fallback; }
  putSync(_key: string, value: string): void { state.calls.push('put'); state.working = value; }
  async flush(): Promise<void> {
    state.calls.push('flush'); const snapshot: string = state.working;
    const step: Object | undefined = state.flushSteps.shift();
    if (step instanceof Error) throw step;
    if (step instanceof Promise) await step;
    state.persisted = snapshot;
  }
}
const api = { getPreferencesSync: (_ctx: Object, _options: Object): Preferences => {
  if (state.unavailable) throw new Error('prefs unavailable'); return new Preferences();
} }; export default api;
`);
  const pairingText = readFileSync(join(wireless, 'PairingStore.ets'), 'utf8')
    .replaceAll("'@ohos.data.preferences'", "'./Preferences.ts'")
    .replaceAll("'@ohos.hilog'", "'./Hilog.ts'")
    .replaceAll("'@kit.AbilityKit'", "'./AbilityKit.ts'");
  writeFileSync(join(work, 'PairingStore.ts'), pairingText);
  const preferences = await import(join(work, 'Preferences.ts'));
  const pairingApi = await import(join(work, 'PairingStore.ts'));

  preferences.state.unavailable = true;
  const unavailable = new pairingApi.PairingStore({});
  assert.equal(unavailable.available(), false);
  preferences.state.unavailable = false;

  preferences.state.persisted = '[]'; preferences.state.working = '[]';
  preferences.state.flushSteps.push(new Error('marker flush failed'));
  const markerFailure = new pairingApi.PairingStore({});
  await assert.rejects(markerFailure.rememberCleanupRequired('peer', 'Mac'), /marker flush failed/);
  assert.equal(markerFailure.cleanupRequired('peer'), false);
  assert.equal(JSON.parse(preferences.state.persisted).length, 0);

  preferences.state.persisted = '[]'; preferences.state.working = '[]';
  const serialized = new pairingApi.PairingStore({});
  const firstFlush = deferred();
  preferences.state.flushSteps.push(firstFlush.promise, Promise.resolve());
  preferences.state.calls.length = 0;
  const stage = serialized.rememberCleanupRequired('peer', 'Mac');
  await drain();
  const revoke = serialized.forget('peer');
  await drain();
  assert.deepEqual(preferences.state.calls, ['put', 'flush']);
  firstFlush.resolve();
  await stage; await revoke;
  assert.equal(serialized.cleanupRequired('peer'), false);
  assert.deepEqual(JSON.parse(preferences.state.persisted), []);

  await serialized.rememberCleanupRequired('peer', 'Mac');
  preferences.state.flushSteps.push(new Error('forget flush failed'));
  await assert.rejects(serialized.forget('peer'), /forget flush failed/);
  assert.equal(serialized.cleanupRequired('peer'), true);
  assert.equal(new pairingApi.PairingStore({}).cleanupRequired('peer'), true);
  preferences.state.flushSteps.push(new Error('trust flush failed'));
  await assert.rejects(serialized.trust('peer', 'Mac'), /trust flush failed/);
  assert.equal(serialized.cleanupRequired('peer'), true);
  assert.equal(new pairingApi.PairingStore({}).cleanupRequired('peer'), true);

  writeFileSync(join(work, 'PairingEnrollmentCommitOwner.ts'), readFileSync(
    join(wireless, 'PairingEnrollmentCommitOwner.ets'), 'utf8'));
  writeFileSync(join(work, 'PairingRevocationOwner.ts'), readFileSync(
    join(wireless, 'PairingRevocationOwner.ets'), 'utf8'));
  writeFileSync(join(work, 'PairingSecretLifecycle.ts'), readFileSync(
    join(wireless, 'PairingSecretLifecycle.ets'), 'utf8'));
  writeFileSync(join(work, 'AuthCrypto.ts'), `
export const state = { next: new Uint8Array(32), minted: [] as Uint8Array[] };
export class AuthCrypto { static newSecret(): Uint8Array {
  const value: Uint8Array = state.next; state.minted.push(value); return value;
} }
`);
  writeFileSync(join(work, 'SecretStore.ts'), `
export const state = { calls: [] as string[], storeSteps: [] as Object[], removeSteps: [] as Object[],
  querySteps: [] as Object[], queryValue: null as Uint8Array | null };
async function step(queue: Object[]): Promise<void> {
  const value: Object | undefined = queue.shift();
  if (value instanceof Error) throw value; if (value instanceof Promise) await value;
}
export class SecretStore {
  static async secret(_peerId: string): Promise<Uint8Array | null> {
    state.calls.push('secret-query'); await step(state.querySteps); return state.queryValue;
  }
  static async store(_secret: Uint8Array, _peerId: string): Promise<void> {
    state.calls.push('secret-store'); await step(state.storeSteps);
  }
  static async remove(_peerId: string): Promise<void> {
    state.calls.push('secret-remove'); await step(state.removeSteps);
  }
}
`);
  writeFileSync(join(work, 'PairingStoreRuntime.ts'), `
export const state = { calls: [] as string[], rememberSteps: [] as Object[],
  trustSteps: [] as Object[], forgetSteps: [] as Object[] };
async function step(kind: string, queue: Object[]): Promise<void> {
  state.calls.push(kind); const value: Object | undefined = queue.shift();
  if (value instanceof Error) throw value; if (value instanceof Promise) await value;
}
export class PairingStore {
  rememberCleanupRequired(_peer: string, _name: string): Promise<void> { return step('marker', state.rememberSteps); }
  trust(_peer: string, _name: string): Promise<void> { return step('trust', state.trustSteps); }
  forget(_peer: string): Promise<void> { return step('history-remove', state.forgetSteps); }
}
`);
  const runtimeText = readFileSync(join(wireless, 'PairingEnrollmentCommitRuntime.ets'), 'utf8')
    .replaceAll("'@ohos.hilog'", "'./Hilog.ts'")
    .replaceAll("'./AuthCrypto'", "'./AuthCrypto.ts'")
    .replaceAll("'./PairingEnrollmentCommitOwner'", "'./PairingEnrollmentCommitOwner.ts'")
    .replaceAll("'./PairingStore'", "'./PairingStoreRuntime.ts'")
    .replaceAll("'./SecretStore'", "'./SecretStore.ts'")
    .replaceAll("'./PairingSecretLifecycle'", "'./PairingSecretLifecycle.ts'");
  writeFileSync(join(work, 'PairingEnrollmentCommitRuntime.ts'), runtimeText);
  const ownerApi = await import(join(work, 'PairingEnrollmentCommitOwner.ts'));
  const revocationApi = await import(join(work, 'PairingRevocationOwner.ts'));
  const runtimeApi = await import(join(work, 'PairingEnrollmentCommitRuntime.ts'));
  const auth = await import(join(work, 'AuthCrypto.ts'));
  const secrets = await import(join(work, 'SecretStore.ts'));
  const history = await import(join(work, 'PairingStoreRuntime.ts'));

  function begin(ownerId, peerId) {
    const owner = new ownerApi.PairingEnrollmentCommitOwner();
    const prompt = owner.beginPrompt(ownerId, peerId, 'Mac');
    const token = owner.allow(prompt.promptId);
    const runtime = new runtimeApi.PairingEnrollmentCommitRuntime(new history.PairingStore(), owner);
    return { owner, prompt, token, runtime };
  }
  function reset() {
    history.state.calls.length = 0; history.state.rememberSteps.length = 0;
    history.state.trustSteps.length = 0; history.state.forgetSteps.length = 0;
    secrets.state.calls.length = 0; secrets.state.storeSteps.length = 0;
    secrets.state.removeSteps.length = 0; secrets.state.querySteps.length = 0; secrets.state.queryValue = null;
  }

  reset();
  const markerGate = deferred(); const storeGate = deferred(); const trustGate = deferred();
  history.state.rememberSteps.push(markerGate.promise); secrets.state.storeSteps.push(storeGate.promise);
  history.state.trustSteps.push(trustGate.promise);
  auth.state.next = new Uint8Array(32).fill(7);
  const normal = begin(1, 'normal'); normal.runtime.start(normal.token);
  await drain(); assert.deepEqual(history.state.calls, ['marker']); assert.deepEqual(secrets.state.calls, []);
  markerGate.resolve(); await drain(); assert.deepEqual(secrets.state.calls, ['secret-store']);
  storeGate.resolve(); await drain(); assert.deepEqual(history.state.calls, ['marker', 'trust']);
  trustGate.resolve(); assert.equal(await normal.prompt.approve, true);
  assert.equal(zero(auth.state.next), true);

  reset(); history.state.rememberSteps.push(new Error('stage failed'));
  const stageFailure = begin(2, 'stage-failure'); stageFailure.runtime.start(stageFailure.token);
  assert.equal(await stageFailure.prompt.approve, false);
  assert.deepEqual(secrets.state.calls, []);

  reset(); history.state.trustSteps.push(new Error('trust failed'));
  auth.state.next = new Uint8Array(32).fill(8);
  const trustFailure = begin(3, 'trust-failure'); trustFailure.runtime.start(trustFailure.token);
  assert.equal(await trustFailure.prompt.approve, false); await drain();
  assert.deepEqual(history.state.calls, ['marker', 'trust', 'history-remove']);
  assert.deepEqual(secrets.state.calls, ['secret-store', 'secret-remove']);
  assert.equal(zero(auth.state.next), true);

  reset(); history.state.trustSteps.push(new Error('trust failed'));
  secrets.state.removeSteps.push(new Error('rollback failed'));
  auth.state.next = new Uint8Array(32).fill(10);
  const cleanupFailure = begin(7, 'cleanup-failure'); cleanupFailure.runtime.start(cleanupFailure.token);
  assert.equal(await cleanupFailure.prompt.approve, false); await drain();
  assert.deepEqual(history.state.calls, ['marker', 'trust', 'marker']);
  assert.deepEqual(secrets.state.calls, ['secret-store', 'secret-remove']);
  assert.equal(cleanupFailure.owner.isCleanupBlocked(), true);
  assert.equal(zero(auth.state.next), true);

  reset(); const lateStore = deferred(); secrets.state.storeSteps.push(lateStore.promise);
  auth.state.next = new Uint8Array(32).fill(9);
  const cancelled = begin(4, 'cancelled'); cancelled.runtime.start(cancelled.token);
  await drain(); cancelled.owner.cancelOwner(4); assert.equal(await cancelled.prompt.approve, false);
  lateStore.resolve(); await drain();
  assert.deepEqual(history.state.calls, ['marker', 'history-remove']);
  assert.deepEqual(secrets.state.calls, ['secret-store', 'secret-remove']);
  assert.equal(cancelled.owner.isBusy(), false); assert.equal(zero(auth.state.next), true);

  // An independent revoke barrier survives either enrollment rollback or persist failure clearing.
  const revocations = new revocationApi.PairingRevocationOwner();
  const revokeGate = deferred(); let revokeEffects = 0;
  const revokeOne = revocations.run('race-peer', async () => {
    revokeEffects += 1; await revokeGate.promise; return true;
  });
  const revokeTwo = revocations.run('race-peer', async () => {
    revokeEffects += 1; return false;
  });
  assert.equal(revokeOne, revokeTwo); assert.equal(revokeEffects, 1);
  const rollbackRace = begin(5, 'rollback-race');
  rollbackRace.owner.cancelOwner(5); rollbackRace.owner.beginRollback(rollbackRace.token);
  rollbackRace.owner.rollbackSucceeded(rollbackRace.token);
  const failureRace = begin(6, 'failure-race');
  failureRace.owner.persistFailed(failureRace.token);
  assert.equal(rollbackRace.owner.isBusy(), false);
  assert.equal(failureRace.owner.isBusy(), false);
  assert.equal(revocations.isBusy(), true);
  revokeGate.resolve(); assert.equal(await revokeOne, true); assert.equal(revocations.isBusy(), false);

  const wirelessSource = readFileSync(join(wireless, 'WirelessService.ets'), 'utf8');
  const secretForStart = wirelessSource.indexOf('async secretFor(peerId: string)');
  const secretForEnd = wirelessSource.indexOf('\n\n  /**', secretForStart);
  assert.ok(secretForStart >= 0 && secretForEnd > secretForStart);
  writeFileSync(join(work, 'SecretReadHarness.ts'), `
import { SecretStore } from './SecretStore.ts';
export class SecretReadHarness {
  pairing: any; enrollment: any; revocations: any;
  constructor(pairing: any, enrollment: any, revocations: any) {
    this.pairing = pairing; this.enrollment = enrollment; this.revocations = revocations;
  }
  ${wirelessSource.slice(secretForStart, secretForEnd)}
}
`);
  const harnessApi = await import(join(work, 'SecretReadHarness.ts'));
  function fence(trusted = true) {
    const enrollmentState = { busy: false, revision: 1 };
    const revocationState = { busy: false, revision: 1 };
    const pairing = { available: () => true, isTrusted: () => trusted, cleanupRequired: () => false };
    const enrollment = { isBusy: () => enrollmentState.busy, revision: () => enrollmentState.revision };
    const revocation = { isBusy: () => revocationState.busy, revision: () => revocationState.revision };
    return { harness: new harnessApi.SecretReadHarness(pairing, enrollment, revocation),
      enrollmentState, revocationState };
  }

  reset(); const stableFence = fence(); const stableSecret = new Uint8Array(32).fill(21);
  secrets.state.queryValue = stableSecret;
  assert.equal(await stableFence.harness.secretFor('peer'), stableSecret);
  assert.equal(zero(stableSecret), false); stableSecret.fill(0);

  reset(); const missingTrust = fence(false); secrets.state.queryValue = new Uint8Array(32).fill(22);
  assert.equal(await missingTrust.harness.secretFor('peer'), null);
  assert.deepEqual(secrets.state.calls, []);

  reset(); const activeRevoke = fence(); const activeGate = deferred();
  const activeSecret = new Uint8Array(32).fill(23); secrets.state.queryValue = activeSecret;
  secrets.state.querySteps.push(activeGate.promise);
  const activeRead = activeRevoke.harness.secretFor('peer'); await drain();
  activeRevoke.revocationState.busy = true; activeRevoke.revocationState.revision += 1;
  activeGate.resolve(); assert.equal(await activeRead, null); assert.equal(zero(activeSecret), true);

  reset(); const completedRevoke = fence(); const completedGate = deferred();
  const completedSecret = new Uint8Array(32).fill(24); secrets.state.queryValue = completedSecret;
  secrets.state.querySteps.push(completedGate.promise);
  const completedRead = completedRevoke.harness.secretFor('peer'); await drain();
  completedRevoke.revocationState.busy = true; completedRevoke.revocationState.revision += 1;
  completedRevoke.revocationState.busy = false;
  completedGate.resolve(); assert.equal(await completedRead, null); assert.equal(zero(completedSecret), true);

  reset(); const queryFailure = fence(); secrets.state.querySteps.push(new Error('query failed'));
  await assert.rejects(queryFailure.harness.secretFor('peer'), /query failed/);

  const beforeQuery = wirelessSource.indexOf('await SecretStore.secret(peerId)');
  assert.ok(wirelessSource.indexOf('!this.pairing.available()') < beforeQuery);
  const invisible = wirelessSource.indexOf('existing !== null && !this.pairing.isTrusted(peerId)');
  const steady = wirelessSource.indexOf('consumeExistingSecret(existing)');
  assert.ok(beforeQuery < invisible && invisible < steady);
  assert.match(wirelessSource.slice(invisible, steady), /rememberCleanupRequired\(peerId, deviceName\)/);
  assert.match(wirelessSource, /this\.enrollment\.revision\(\) !== enrollmentRevision/);
  assert.match(wirelessSource, /this\.revocations\.revision\(\) !== revocationRevision/);
  assert.match(wirelessSource, /return this\.revocations\.run\(peerId/);

  process.stdout.write('Harmony pairing transaction fixture: durable ordering/failure/revocation passed\n');
} finally {
  rmSync(work, { recursive: true, force: true });
}
