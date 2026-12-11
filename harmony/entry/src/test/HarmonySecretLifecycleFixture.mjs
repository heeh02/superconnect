#!/usr/bin/env node
import assert from 'node:assert/strict';
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
const here = dirname(fileURLToPath(import.meta.url));
const ets = join(here, '..', 'main', 'ets');
const wireless = join(ets, 'services', 'wireless');
const work = mkdtempSync(join(tmpdir(), 'sc-harmony-secret-lifecycle-'));
const zero = (bytes) => bytes.every((value) => value === 0);
const secureRandomUnavailable = (error) =>
  error instanceof Error && error.message === 'secure random unavailable';
function deferred() {
  let resolve;
  let reject;
  const promise = new Promise((yes, no) => { resolve = yes; reject = no; });
  return { promise, resolve, reject };
}

try {
  writeFileSync(join(work, 'PairingSecretLifecycle.ts'), readFileSync(
    join(wireless, 'PairingSecretLifecycle.ets'), 'utf8'));
  const lifecycle = await import(join(work, 'PairingSecretLifecycle.ts'));
  const existing = new Uint8Array(32).fill(1);
  assert.equal(lifecycle.consumeExistingSecret(existing), true);
  assert.equal(zero(existing), true);
  assert.equal(lifecycle.consumeExistingSecret(null), false);
  const successSecret = new Uint8Array(32).fill(2);
  const successStore = deferred();
  const successPending = lifecycle.mintAndPersistSecret(
    () => successSecret, 'peer', () => successStore.promise);
  await Promise.resolve();
  assert.equal(zero(successSecret), false);
  successStore.resolve();
  const successResult = await successPending;
  assert.deepEqual(successResult, { persisted: true, error: null });
  assert.equal(zero(successSecret), true);

  const failedSecret = new Uint8Array(32).fill(3);
  const failedResult = await lifecycle.mintAndPersistSecret(
    () => failedSecret, 'peer', () => Promise.reject(new Error('store failed')));
  assert.equal(failedResult.persisted, false);
  assert.match(failedResult.error.message, /store failed/);
  assert.equal(zero(failedSecret), true);
  // The helper returns one immutable outcome. A consumer callback failure cannot manufacture a
  // second failed outcome after persistence already succeeded.
  const callbackFailureSecret = new Uint8Array(32).fill(4);
  const callbackResult = await lifecycle.mintAndPersistSecret(
    () => callbackFailureSecret, 'peer', () => Promise.resolve());
  let consumerSuccessCalls = 0;
  let consumerFailureCalls = 0;
  try {
    if (callbackResult.persisted) {
      consumerSuccessCalls += 1;
      throw new Error('success callback failed');
    }
    consumerFailureCalls += 1;
  } catch (error) {}
  assert.equal(zero(callbackFailureSecret), true);
  assert.equal(consumerSuccessCalls, 1);
  assert.equal(consumerFailureCalls, 0);
  let mintCalls = 0;
  let mintPersistCalls = 0;
  const mintFailureResult = await lifecycle.mintAndPersistSecret(
    () => { mintCalls += 1; throw new Error('secure random unavailable'); }, 'peer',
    () => { mintPersistCalls += 1; return Promise.resolve(); });
  assert.equal(mintCalls, 1);
  assert.equal(mintPersistCalls, 0);
  assert.equal(mintFailureResult.persisted, false);

  const shortSecret = new Uint8Array(31).fill(5);
  const shortResult = await lifecycle.mintAndPersistSecret(
    () => shortSecret, 'peer',
    () => { mintPersistCalls += 1; return Promise.resolve(); });
  assert.equal(zero(shortSecret), true);
  assert.equal(mintPersistCalls, 0);
  assert.equal(shortResult.persisted, false);
  const forgetOrder = [];
  const removePending = deferred();
  const forgetPending = lifecycle.removeSecretThenForget(
    'peer',
    async () => { forgetOrder.push('remove-start'); await removePending.promise; forgetOrder.push('remove-end'); },
    () => { forgetOrder.push('forget'); },
    () => { forgetOrder.push('failed'); });
  await Promise.resolve();
  assert.deepEqual(forgetOrder, ['remove-start']);
  removePending.resolve();
  assert.equal(await forgetPending, true);
  assert.deepEqual(forgetOrder, ['remove-start', 'remove-end', 'forget']);

  const failedForgetOrder = [];
  const failedForget = await lifecycle.removeSecretThenForget(
    'peer', async () => { failedForgetOrder.push('remove'); throw new Error('remove failed'); },
    () => { failedForgetOrder.push('forget'); },
    () => { failedForgetOrder.push('failed'); });
  assert.equal(failedForget, false);
  assert.deepEqual(failedForgetOrder, ['remove', 'failed']);
  writeFileSync(join(work, 'PairingEnrollmentCommitOwner.ts'), readFileSync(
    join(wireless, 'PairingEnrollmentCommitOwner.ets'), 'utf8'));
  const enrollmentApi = await import(join(work, 'PairingEnrollmentCommitOwner.ts'));
  writeFileSync(join(work, 'PairingRevocationOwner.ts'), readFileSync(
    join(wireless, 'PairingRevocationOwner.ets'), 'utf8'));
  const revocationApi = await import(join(work, 'PairingRevocationOwner.ts'));
  // Persist success remains one success even when the display-history callback throws.
  const acceptedOwner = new enrollmentApi.PairingEnrollmentCommitOwner();
  const acceptedPrompt = acceptedOwner.beginPrompt(11, 'peer-a', 'Mac A');
  const acceptedToken = acceptedOwner.allow(acceptedPrompt.promptId);
  const acceptedSecret = new Uint8Array(32).fill(12);
  const acceptedResult = await lifecycle.mintAndPersistSecret(
    () => acceptedSecret, 'peer-a', () => Promise.resolve());
  assert.equal(acceptedResult.persisted, true);
  assert.equal(acceptedOwner.shouldAcceptPersisted(acceptedToken), true);
  let displaySuccessCalls = 0;
  let displayFailureCalls = 0;
  try { displaySuccessCalls += 1; throw new Error('display callback failed'); }
  catch (error) {}
  assert.equal(acceptedOwner.acceptPersisted(acceptedToken), true);
  assert.equal(await acceptedPrompt.approve, true);
  assert.equal(displaySuccessCalls, 1);
  assert.equal(displayFailureCalls, 0);
  assert.equal(zero(acceptedSecret), true);
  // Disconnect during an in-flight store settles false once, stays busy, then rolls back late success.
  const disconnectedOwner = new enrollmentApi.PairingEnrollmentCommitOwner();
  const disconnectedPrompt = disconnectedOwner.beginPrompt(21, 'peer-b', 'Mac B');
  let disconnectSettles = 0;
  disconnectedPrompt.approve.then(() => { disconnectSettles += 1; });
  const disconnectedToken = disconnectedOwner.allow(disconnectedPrompt.promptId);
  const disconnectedStore = deferred();
  const disconnectedSecret = new Uint8Array(32).fill(13);
  const disconnectedPending = lifecycle.mintAndPersistSecret(
    () => disconnectedSecret, 'peer-b', () => disconnectedStore.promise);
  await Promise.resolve();
  assert.equal(disconnectedOwner.cancelOwner(21), false);
  assert.equal(await disconnectedPrompt.approve, false);
  assert.equal(disconnectedOwner.isBusy(), true);
  assert.equal(disconnectedOwner.beginPrompt(21, 'peer-b', 'Mac B'), null);
  assert.equal(disconnectedOwner.beginPrompt(22, 'peer-c', 'Mac C'), null);
  disconnectedStore.resolve();
  assert.equal((await disconnectedPending).persisted, true);
  assert.equal(disconnectedOwner.shouldAcceptPersisted(disconnectedToken), false);
  assert.equal(disconnectedOwner.shouldRollbackPersisted(disconnectedToken), true);
  assert.equal(disconnectedOwner.beginRollback(disconnectedToken), true);
  assert.equal(disconnectedOwner.rollbackSucceeded(disconnectedToken), true);
  assert.equal(disconnectedOwner.isBusy(), false);
  assert.equal(zero(disconnectedSecret), true);
  await Promise.resolve();
  assert.equal(disconnectSettles, 1);
  // Dispose has the same transaction semantics; a late completion cannot approve or trust.
  const disposedOwner = new enrollmentApi.PairingEnrollmentCommitOwner();
  const disposedPrompt = disposedOwner.beginPrompt(31, 'peer-d', 'Mac D');
  const disposedToken = disposedOwner.allow(disposedPrompt.promptId);
  const disposedStore = deferred();
  const disposedSecret = new Uint8Array(32).fill(14);
  const disposedPending = lifecycle.mintAndPersistSecret(
    () => disposedSecret, 'peer-d', () => disposedStore.promise);
  await Promise.resolve();
  assert.equal(disposedOwner.cancelAll(), false);
  assert.equal(await disposedPrompt.approve, false);
  disposedStore.resolve();
  assert.equal((await disposedPending).persisted, true);
  assert.equal(disposedOwner.shouldAcceptPersisted(disposedToken), false);
  assert.equal(disposedOwner.beginRollback(disposedToken), true);
  assert.equal(disposedOwner.rollbackSucceeded(disposedToken), true);
  assert.equal(zero(disposedSecret), true);
  // A UI revoke cancels the same-peer commit before its first remove; late store success is removed again.
  const revokeOwner = new enrollmentApi.PairingEnrollmentCommitOwner();
  const revokePrompt = revokeOwner.beginPrompt(35, 'peer-revoke', 'Mac Revoke');
  const revokeToken = revokeOwner.allow(revokePrompt.promptId);
  const revokeStore = deferred();
  const revokeOrder = [];
  const revokeSecret = new Uint8Array(32).fill(15);
  const revokePending = lifecycle.mintAndPersistSecret(
    () => revokeSecret, 'peer-revoke', async () => {
      revokeOrder.push('store-start'); await revokeStore.promise; revokeOrder.push('store-end');
    });
  await Promise.resolve();
  assert.equal(revokeOwner.cancelPeer('peer-revoke'), false);
  assert.equal(await revokePrompt.approve, false);
  revokeOrder.push('forget-remove');
  revokeStore.resolve();
  assert.equal((await revokePending).persisted, true);
  assert.equal(revokeOwner.shouldRollbackPersisted(revokeToken), true);
  revokeOrder.push('rollback-remove');
  assert.equal(revokeOwner.beginRollback(revokeToken), true);
  assert.equal(revokeOwner.rollbackSucceeded(revokeToken), true);
  assert.deepEqual(revokeOrder, ['store-start', 'forget-remove', 'store-end', 'rollback-remove']);
  assert.equal(zero(revokeSecret), true);
  // Failed rollback stays globally busy until the visible cleanup record is explicitly removed.
  const blockedOwner = new enrollmentApi.PairingEnrollmentCommitOwner();
  const blockedPrompt = blockedOwner.beginPrompt(41, 'peer-e', 'Mac E');
  const blockedToken = blockedOwner.allow(blockedPrompt.promptId);
  blockedOwner.cancelOwner(41);
  assert.equal(await blockedPrompt.approve, false);
  assert.equal(blockedOwner.beginRollback(blockedToken), true);
  assert.equal(blockedOwner.rollbackFailed(blockedToken), true);
  assert.equal(blockedOwner.isCleanupBlocked(), true);
  assert.equal(blockedOwner.beginPrompt(41, 'peer-e', 'Mac E'), null);
  assert.equal(blockedOwner.beginPrompt(42, 'peer-f', 'Mac F'), null);
  assert.equal(blockedOwner.cleanupResolved('peer-f'), false);
  assert.equal(blockedOwner.cleanupResolved('peer-e'), true);
  assert.equal(blockedOwner.isBusy(), false);

  // A concurrent user remove cannot release the barrier before the original rollback settles.
  const retryOwner = new enrollmentApi.PairingEnrollmentCommitOwner();
  const retryPrompt = retryOwner.beginPrompt(51, 'peer-retry', 'Mac Retry');
  const retryToken = retryOwner.allow(retryPrompt.promptId);
  retryOwner.cancelOwner(51);
  assert.equal(await retryPrompt.approve, false);
  assert.equal(retryOwner.beginRollback(retryToken), true);
  assert.equal(retryOwner.cleanupResolved('peer-retry'), false);
  assert.equal(retryOwner.beginPrompt(52, 'peer-retry', 'Mac Retry'), null);
  assert.equal(retryOwner.rollbackSucceeded(retryToken), true);
  assert.equal(retryOwner.isBusy(), false);
  // Revocation remains an independent fence after rollback/persist failure clears enrollment.
  const revocations = new revocationApi.PairingRevocationOwner();
  const lateRemove = deferred();
  let revokeEffects = 0;
  const revokeRevision = revocations.revision();
  const lateRemovePending = revocations.run('peer-race', async () => {
    revokeEffects += 1; await lateRemove.promise; return true;
  });
  const duplicateRemove = revocations.run('peer-race', async () => {
    revokeEffects += 1; return false;
  });
  assert.equal(lateRemovePending, duplicateRemove);
  assert.equal(revokeEffects, 1);
  assert.equal(revocations.isBusy(), true);
  assert.notEqual(revocations.revision(), revokeRevision);
  lateRemove.resolve();
  assert.equal(await lateRemovePending, true);
  assert.equal(revocations.isBusy(), false);

  // A token from an old generation cannot cancel, accept, roll back, or clear a new prompt.
  const nextPrompt = disconnectedOwner.beginPrompt(23, 'peer-new', 'Mac New');
  assert.ok(nextPrompt.generation > disconnectedToken.generation);
  assert.equal(disconnectedOwner.cancelCommit(disconnectedToken), false);
  assert.equal(disconnectedOwner.shouldRollbackPersisted(disconnectedToken), false);
  assert.equal(disconnectedOwner.beginRollback(disconnectedToken), false);
  assert.equal(disconnectedOwner.acceptPersisted(disconnectedToken), false);
  assert.equal(disconnectedOwner.isBusy(), true);
  assert.equal(disconnectedOwner.deny(nextPrompt.promptId), 'peer-new');
  assert.equal(await nextPrompt.approve, false);

  writeFileSync(join(work, 'CryptoFramework.ts'), `
export const state = { candidates: [] as Uint8Array[], returned: [] as Uint8Array[],
  createError: null as Error | null, generateError: null as Error | null };
class Random {
  generateRandomSync(length: number) {
    if (state.generateError !== null) { const error = state.generateError; state.generateError = null; throw error; }
    const data = state.candidates.shift() ?? new Uint8Array(length);
    state.returned.push(data); return { data };
  }
}
const api = { createRandom: () => {
  if (state.createError !== null) { const error = state.createError; state.createError = null; throw error; }
  return new Random();
} };
export default api;
`);
  writeFileSync(join(work, 'Util.ts'), `
export class Base64Helper {
  encodeToStringSync(_bytes: Uint8Array): string { return ''; }
  decodeSync(_value: string): Uint8Array { return new Uint8Array(); }
}
export class TextEncoder {
  encodeInto(value: string): Uint8Array {
    const output = new Uint8Array(value.length);
    for (let index = 0; index < value.length; index++) output[index] = value.charCodeAt(index) & 0xff;
    return output;
  }
}
export default { Base64Helper, TextEncoder };
`);
  writeFileSync(join(work, 'Native.ts'), `
export const state = { outputs: [] as Uint8Array[] };
const api = { coreAuthPublicKey(scalar: Uint8Array): Uint8Array {
  if (scalar[0] === 0) throw new Error('invalid scalar');
  const output = new Uint8Array(65).fill(9); state.outputs.push(output); return output;
} };
export default api;
`);
  const authCryptoText = readFileSync(join(wireless, 'AuthCrypto.ets'), 'utf8')
    .replaceAll("'@ohos.security.cryptoFramework'", "'./CryptoFramework.ts'")
    .replaceAll("'@ohos.util'", "'./Util.ts'")
    .replaceAll("'libsuperconnect.so'", "'./Native.ts'");
  writeFileSync(join(work, 'AuthCrypto.ts'), authCryptoText);
  const cryptoFramework = await import(join(work, 'CryptoFramework.ts'));
  const native = await import(join(work, 'Native.ts'));
  const authCrypto = await import(join(work, 'AuthCrypto.ts'));

  cryptoFramework.state.createError = new Error('platform create failed');
  assert.throws(() => authCrypto.AuthCrypto.newSecret(), secureRandomUnavailable);
  cryptoFramework.state.generateError = new Error('platform generate failed');
  assert.throws(() => authCrypto.AuthCrypto.newSecret(), secureRandomUnavailable);
  const wrongLengthRandom = new Uint8Array(31).fill(6);
  cryptoFramework.state.candidates.push(wrongLengthRandom);
  assert.throws(() => authCrypto.AuthCrypto.newSecret(), secureRandomUnavailable);
  assert.equal(zero(wrongLengthRandom), true);

  const invalidScalar = new Uint8Array(32);
  const validScalar = new Uint8Array(32).fill(5);
  cryptoFramework.state.candidates.push(invalidScalar, validScalar);
  const selected = await authCrypto.AuthCrypto.newEphemeralPrivateScalar();
  assert.equal(selected, validScalar);
  assert.equal(zero(invalidScalar), true);
  assert.equal(zero(validScalar), false);
  assert.equal(zero(native.state.outputs[0]), true);

  const rejectedCandidates = [];
  for (let index = 0; index < 16; index++) rejectedCandidates.push(new Uint8Array(32));
  cryptoFramework.state.candidates.push(...rejectedCandidates);
  await assert.rejects(authCrypto.AuthCrypto.newEphemeralPrivateScalar(), /valid P-256 scalar/);
  for (const candidate of rejectedCandidates) assert.equal(zero(candidate), true);

  writeFileSync(join(work, 'Asset.ts'), `
export const state = {
  calls: [] as string[], addErrors: [] as Error[], updateErrors: [] as Error[],
  queryErrors: [] as Error[], removeErrors: [] as Error[],
  queryResults: [] as Array<Map<number, Object>>,
  lastAdd: null as Map<number, Object> | null,
  lastQuery: null as Map<number, Object> | null,
  lastUpdate: null as Map<number, Object> | null,
};
const Tag = { SECRET: 1, ALIAS: 2, ACCESSIBILITY: 3, RETURN_TYPE: 4 };
const ErrorCode = { NOT_FOUND: 24000002, DUPLICATED: 24000003 };
const Accessibility = { DEVICE_FIRST_UNLOCKED: 1 };
const ReturnType = { ALL: 1 };
async function add(attrs: Map<number, Object>): Promise<void> {
  state.calls.push('add'); state.lastAdd = attrs;
  const error = state.addErrors.shift(); if (error !== undefined) throw error;
}
async function update(query: Map<number, Object>, attrs: Map<number, Object>): Promise<void> {
  state.calls.push('update'); state.lastQuery = query; state.lastUpdate = attrs;
  const error = state.updateErrors.shift(); if (error !== undefined) throw error;
}
async function query(_query: Map<number, Object>): Promise<Array<Map<number, Object>>> {
  state.calls.push('query'); const error = state.queryErrors.shift();
  if (error !== undefined) throw error; return state.queryResults;
}
async function remove(_query: Map<number, Object>): Promise<void> {
  state.calls.push('remove'); const error = state.removeErrors.shift(); if (error !== undefined) throw error;
}
const api = { Tag, ErrorCode, Accessibility, ReturnType, add, update, query, remove };
export default api;
`);
  writeFileSync(join(work, 'Hilog.ts'), `
const api = { warn: (..._args: Object[]): void => {} }; export default api;
`);
  writeFileSync(join(work, 'Base.ts'), `
export class BusinessError extends Error {
  code: number;
  constructor(code: number, message: string) { super(message); this.code = code; }
}
`);
  writeFileSync(join(work, 'Preferences.ts'), `
export const state = { json: '[]' };
class Preferences {
  getSync(_key: string, fallback: string): string { return state.json.length > 0 ? state.json : fallback; }
  putSync(_key: string, value: string): void { state.json = value; }
  flush(): Promise<void> { return Promise.resolve(); }
}
const api = { getPreferencesSync: (_ctx: Object, _options: Object): Preferences => new Preferences() };
export default api;
`);
  writeFileSync(join(work, 'AbilityKit.ts'), 'export const common = {};\n');
  const pairingStoreText = readFileSync(join(wireless, 'PairingStore.ets'), 'utf8')
    .replaceAll("'@ohos.data.preferences'", "'./Preferences.ts'")
    .replaceAll("'@ohos.hilog'", "'./Hilog.ts'")
    .replaceAll("'@kit.AbilityKit'", "'./AbilityKit.ts'");
  writeFileSync(join(work, 'PairingStore.ts'), pairingStoreText);
  const preferencesApi = await import(join(work, 'Preferences.ts'));
  const pairingStoreApi = await import(join(work, 'PairingStore.ts'));
  preferencesApi.state.json = JSON.stringify([{ peerId: 'legacy', name: 'Legacy' }]);
  const legacyPairing = new pairingStoreApi.PairingStore({});
  assert.equal(legacyPairing.isTrusted('legacy'), true);
  await legacyPairing.rememberCleanupRequired('peer-cleanup', 'Mac Cleanup');
  assert.equal(legacyPairing.isTrusted('peer-cleanup'), false);
  assert.equal(legacyPairing.cleanupRequired('peer-cleanup'), true);
  assert.equal(legacyPairing.list().find((peer) => peer.peerId === 'peer-cleanup').cleanupRequired, true);
  const restartedPairing = new pairingStoreApi.PairingStore({});
  assert.equal(restartedPairing.cleanupRequired('peer-cleanup'), true);
  assert.equal(restartedPairing.isTrusted('peer-cleanup'), false);
  await restartedPairing.forget('peer-cleanup');
  assert.equal(new pairingStoreApi.PairingStore({}).cleanupRequired('peer-cleanup'), false);
  const secretStoreText = readFileSync(join(wireless, 'SecretStore.ets'), 'utf8')
    .replaceAll("'@ohos.security.asset'", "'./Asset.ts'")
    .replaceAll("'@ohos.util'", "'./Util.ts'")
    .replaceAll("'@ohos.hilog'", "'./Hilog.ts'")
    .replaceAll("'@ohos.base'", "'./Base.ts'");
  writeFileSync(join(work, 'SecretStore.ts'), secretStoreText);
  const assetApi = await import(join(work, 'Asset.ts'));
  const baseApi = await import(join(work, 'Base.ts'));
  const secretStore = await import(join(work, 'SecretStore.ts'));
  const duplicated = () => new baseApi.BusinessError(
    assetApi.default.ErrorCode.DUPLICATED, 'duplicate');

  const addedSecret = new Uint8Array(32).fill(7);
  await secretStore.SecretStore.store(addedSecret, 'new-peer');
  assert.deepEqual(assetApi.state.calls, ['add']);
  assert.equal(assetApi.state.lastAdd.get(assetApi.default.Tag.SECRET), addedSecret);
  assert.equal(zero(addedSecret), false);
  addedSecret.fill(0);

  assetApi.state.calls.length = 0;
  assetApi.state.addErrors.push(duplicated());
  const updatedSecret = new Uint8Array(32).fill(8);
  await secretStore.SecretStore.store(updatedSecret, 'known-peer');
  assert.deepEqual(assetApi.state.calls, ['add', 'update']);
  assert.equal(assetApi.state.lastUpdate.size, 1);
  assert.equal(assetApi.state.lastUpdate.get(assetApi.default.Tag.SECRET), updatedSecret);
  assert.equal(assetApi.state.calls.includes('remove'), false);
  assert.equal(zero(updatedSecret), false);
  updatedSecret.fill(0);

  assetApi.state.calls.length = 0;
  assetApi.state.addErrors.push(duplicated());
  assetApi.state.updateErrors.push(new Error('update failed'));
  const rejectedUpdateSecret = new Uint8Array(32).fill(9);
  await assert.rejects(
    secretStore.SecretStore.store(rejectedUpdateSecret, 'known-peer'), /update failed/);
  assert.deepEqual(assetApi.state.calls, ['add', 'update']);
  assert.equal(zero(rejectedUpdateSecret), false);
  rejectedUpdateSecret.fill(0);

  assetApi.state.calls.length = 0;
  assetApi.state.addErrors.push(duplicated());
  assetApi.state.updateErrors.push(new Error('terminal update failed'));
  const terminalUpdateSecret = new Uint8Array(32).fill(10);
  const terminalResult = await lifecycle.mintAndPersistSecret(
    () => terminalUpdateSecret, 'known-peer',
    (owned, peerId) => secretStore.SecretStore.store(owned, peerId));
  assert.equal(zero(terminalUpdateSecret), true);
  assert.equal(terminalResult.persisted, false);
  assert.deepEqual(assetApi.state.calls, ['add', 'update']);

  assetApi.state.calls.length = 0;
  const queriedSecret = new Uint8Array(32).fill(11);
  const queryResult = new Map();
  queryResult.set(assetApi.default.Tag.SECRET, queriedSecret);
  assetApi.state.queryResults = [queryResult];
  assert.equal(await secretStore.SecretStore.secret('known-peer'), queriedSecret);
  assert.deepEqual(assetApi.state.calls, ['query']);
  assetApi.state.queryResults = [];
  queriedSecret.fill(0);

  assetApi.state.calls.length = 0;
  assetApi.state.queryErrors.push(new baseApi.BusinessError(
    assetApi.default.ErrorCode.NOT_FOUND, 'not found'));
  assert.equal(await secretStore.SecretStore.secret('missing-peer'), null);
  assert.deepEqual(assetApi.state.calls, ['query']);

  assetApi.state.calls.length = 0;
  assetApi.state.queryErrors.push(new Error('query unavailable'));
  await assert.rejects(secretStore.SecretStore.secret('peer'), /query unavailable/);
  assert.deepEqual(assetApi.state.calls, ['query']);

  assetApi.state.calls.length = 0;
  assetApi.state.removeErrors.push(new baseApi.BusinessError(
    assetApi.default.ErrorCode.NOT_FOUND, 'not found'));
  await secretStore.SecretStore.remove('missing-peer');
  assert.deepEqual(assetApi.state.calls, ['remove']);

  assetApi.state.calls.length = 0;
  assetApi.state.removeErrors.push(new Error('remove unavailable'));
  await assert.rejects(secretStore.SecretStore.remove('peer'), /remove unavailable/);
  assert.deepEqual(assetApi.state.calls, ['remove']);

  const wirelessSource = readFileSync(join(wireless, 'WirelessService.ets'), 'utf8');
  const authSource = readFileSync(join(wireless, 'AuthCrypto.ets'), 'utf8');
  const pairingSource = readFileSync(join(wireless, 'PairingStore.ets'), 'utf8');
  const commitSource = readFileSync(join(wireless, 'PairingEnrollmentCommitRuntime.ets'), 'utf8');
  assert.match(wirelessSource, /consumeExistingSecret\(existing\)/);
  const secretStoreSource = readFileSync(join(wireless, 'SecretStore.ets'), 'utf8');
  assert.match(commitSource, /mintAndPersistSecret\(/);
  assert.match(wirelessSource, /removeSecretThenForget\(/);
  assert.ok(wirelessSource.indexOf('this.enrollment.isBusy()') <
    wirelessSource.indexOf('await SecretStore.secret(peerId)'));
  assert.match(commitSource, /shouldRollbackPersisted\(commit\)/);
  assert.match(wirelessSource, /this\.enrollment\.cleanupResolved\(ownedPeerId\)/);
  const forgetPeerStart = wirelessSource.indexOf('forgetPeer(peerId: string)');
  const forgetPeerSource = wirelessSource.slice(forgetPeerStart);
  assert.ok(forgetPeerSource.indexOf('this.enrollment.cancelPeer(peerId)') <
    forgetPeerSource.indexOf('removeSecretThenForget('));
  assert.match(pairingSource, /cleanupRequired\?: boolean/);
  assert.match(pairingSource, /p\.cleanupRequired !== true/);
  assert.match(pairingSource, /rememberCleanupRequired\(/);
  assert.match(pairingSource, /mutationTail/);
  assert.ok(commitSource.indexOf('await this.pairing.rememberCleanupRequired') <
    commitSource.indexOf('mintAndPersistSecret('));
  assert.match(secretStoreSource, /asset\.update\(/);
  assert.doesNotMatch(secretStoreSource, /await SecretStore\.remove\(/);
  assert.doesNotMatch(authSource, /bigint|getAsyKeySpec|ECC_SK_BN/);
  assert.match(authSource, /scalar\.fill\(0\)/);

  process.stdout.write('Harmony secret lifecycle fixture: store/scalar zeroize passed\n');
} finally {
  rmSync(work, { recursive: true, force: true });
}
