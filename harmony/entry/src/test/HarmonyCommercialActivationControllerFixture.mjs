#!/usr/bin/env node
import assert from 'node:assert/strict';
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));
const commercial = join(here, '..', 'main', 'ets', 'commercial');
const work = mkdtempSync(join(tmpdir(), 'sc-harmony-commercial-controller-'));

try {
  writeFileSync(join(work, 'CommercialAccessState.ts'), readFileSync(
    join(commercial, 'CommercialAccessState.ets'), 'utf8'));
  writeFileSync(join(work, 'Superconnect.ts'),
    'export default { commercialVerifierAvailable: () => false };\n');
  writeFileSync(join(work, 'Coordinator.ts'), `
  export const AppGalleryPurchaseStateKind = { Failed: 6 };
  export function unverifiedAppGalleryPurchaseCatalog() {
    return { verified: false, currency: '', supporterMicroPrice: 0, allDeviceMicroPrice: 0 };
  }
  export const state = { restoreCalls: 0 };
  export class AppGalleryPurchaseCoordinator {
    onDeletionAvailabilityChanged = null;
    state() { return { kind: 6 }; }
    accountDeletionAvailable() { return true; }
    async restore() { state.restoreCalls += 1; }
    reset() {}
  }
  `);
  writeFileSync(join(work, 'Iap.ts'), 'export class AppGalleryIapEffect {}\n');
  writeFileSync(join(work, 'Store.ts'), 'export class CommercialStoreReferenceTransport {}\n');
  writeFileSync(join(work, 'Runtime.ts'), `
export const state = { revokeFails: false, fenceSets: 0 };
export class HarmonyCommercialAccessRuntime {
  constructor() {}
  async restoreCachedGrant() { return null; }
  async revoke() { if (state.revokeFails) throw new Error('cache remove failed'); }
  async markAccountDeleted() { state.fenceSets += 1; }
}
`);
  writeFileSync(join(work, 'Cache.ts'), 'export class AssetCommercialGrantCache {}\n');
  writeFileSync(join(work, 'Key.ts'), 'export class HuksCommercialDeviceKey {}\n');
  writeFileSync(join(work, 'Exchange.ts'), `
  export const state = { enrollCalls: 0, refreshCalls: 0 };
  export class CommercialLicenseExchange {
    constructor() {}
    async enroll() { state.enrollCalls += 1; }
    async refresh() { state.refreshCalls += 1; return {}; }
  }
  `);
  writeFileSync(join(work, 'Transport.ts'), 'export class CommercialLicenseTransport {}\n');
  writeFileSync(join(work, 'Deletion.ts'), `
export const state = { calls: 0 };
export class HarmonyCommercialAccountDeletionTransport {
  constructor(_endpoint, _account) {}
  async deleteAccount() { state.calls += 1; }
}
`);
  writeFileSync(join(work, 'Email.ts'), `
export const state = { account: null };
export class CommercialEmailActivationOwner {
  constructor() {}
  dispose() {}
  cancel() {}
  accountSession() { return state.account; }
}
`);
  writeFileSync(join(work, 'Projection.ts'),
    'export function allDeviceAuthorized(_grant) { return false; }\n');

  let gate = readFileSync(join(commercial, 'CommercialAccessGate.ets'), 'utf8')
    .replaceAll("'libsuperconnect.so'", "'./Superconnect.ts'")
    .replaceAll("'./AppGalleryPurchaseCoordinator'", "'./Coordinator.ts'")
    .replaceAll("'./AppGalleryIapEffect'", "'./Iap.ts'")
    .replaceAll("'./CommercialStoreReferenceTransport'", "'./Store.ts'")
    .replaceAll("'./CommercialAccessRuntime'", "'./Runtime.ts'")
    .replaceAll("'./CommercialGrantCache'", "'./Cache.ts'")
    .replaceAll("'./CommercialDeviceKey'", "'./Key.ts'")
    .replaceAll("'./CommercialLicenseExchange'", "'./Exchange.ts'")
    .replaceAll("'./CommercialLicenseTransport'", "'./Transport.ts'")
    .replaceAll("'./CommercialAccountDeletionTransport'", "'./Deletion.ts'")
    .replaceAll("'./CommercialAccessState'", "'./CommercialAccessState.ts'")
    .replaceAll("'./CommercialSourceAccessProjection'", "'./Projection.ts'")
    .replaceAll("'./CommercialEmailActivation'", "'./Email.ts'");
  writeFileSync(join(work, 'CommercialAccessGate.ts'), gate);
  const controller = readFileSync(join(commercial, 'CommercialActivationController.ets'), 'utf8')
    .replaceAll("'./AppGalleryPurchaseCoordinator'", "'./Coordinator.ts'")
    .replaceAll("'./CommercialAccessGate'", "'./CommercialAccessGate.ts'")
    .replaceAll("'./CommercialAccessState'", "'./CommercialAccessState.ts'")
    .replaceAll("'./CommercialStoreReferenceTransport'", "'./Store.ts'")
    .replaceAll("'./CommercialGrantVerifier'", "'./Grant.ts'")
    .replaceAll("'./CommercialEmailActivation'", "'./Email.ts'")
    .replaceAll("'@kit.AbilityKit'", "'./Ability.ts'");
  writeFileSync(join(work, 'CommercialActivationController.ts'), controller);
  writeFileSync(join(work, 'Grant.ts'), 'export interface HarmonyCommercialGrantConfiguration {}\n');
  writeFileSync(join(work, 'Ability.ts'), 'export interface common {}\n');
  const api = await import(join(work, 'CommercialActivationController.ts'));
  const states = await import(join(work, 'CommercialAccessState.ts'));
  const email = await import(join(work, 'Email.ts'));
  const deletion = await import(join(work, 'Deletion.ts'));
  const runtime = await import(join(work, 'Runtime.ts'));
  const exchange = await import(join(work, 'Exchange.ts'));
  const coordinator = await import(join(work, 'Coordinator.ts'));
  const controllerApi = new api.CommercialActivationController();
  assert.equal(controllerApi.state().stage, states.CommercialAccessStage.Locked);
  assert.equal(controllerApi.activationAvailable(), false);
  assert.equal(await controllerApi.restoreCachedGrant(), false);
  assert.equal(controllerApi.state().canCast, false);

  const account = { applicationUserName: 'account-binding-1',
    authorizationHeaders: async () => ({ Authorization: 'Bearer session-a' }) };
  const otherAccount = { applicationUserName: 'account-binding-2',
    authorizationHeaders: async () => ({ Authorization: 'Bearer session-b' }) };
  controllerApi.configureEmailActivation({}, () => account);
  // The gate must not bind a Store/license flow before the email owner has supplied this session.
  assert.throws(() => controllerApi.configureCommercial({},
    'https://license.example/v1/store/verify', 'https://license.example/v1/grants/refresh',
    otherAccount, { audience: 'com.superconnect.harmony' }),
    /commercial_account_session_not_authenticated/);
  email.state.account = account;
  assert.throws(() => controllerApi.configureCommercial({},
    'https://license.example/v1/store/verify', 'https://license.example/v1/grants/refresh',
    otherAccount, { audience: 'com.superconnect.harmony' }),
    /commercial_account_session_not_authenticated/);
  controllerApi.configureCommercial({},
    'https://license.example/v1/store/verify', 'https://license.example/v1/grants/refresh',
    account, { audience: 'com.superconnect.harmony' }, 'https://license.example/v1/account/delete');
  assert.equal(controllerApi.state().stage, states.CommercialAccessStage.AccountAuthenticated);

  // Existing paid accounts must restore from the authenticated service ledger without querying
  // AppGallery again. This regression keeps the companion/receiver restore path account-ledger based.
  controllerApi.restoreAccountGrant();
  await Promise.resolve(); await Promise.resolve(); await Promise.resolve();
  assert.equal(exchange.state.enrollCalls, 1);
  assert.equal(exchange.state.refreshCalls, 1);
  assert.equal(coordinator.state.restoreCalls, 0);
  assert.equal(controllerApi.state().stage, states.CommercialAccessStage.Authorized);
  assert.equal(controllerApi.state().canCast, true);

  assert.equal(controllerApi.accountDeletionAvailable(), true);
  assert.equal(await controllerApi.deleteAccount(), true);
  assert.equal(deletion.state.calls, 1);
  assert.equal(controllerApi.state().stage, states.CommercialAccessStage.Locked);
  assert.equal(controllerApi.state().canCast, false);
  assert.equal(runtime.state.fenceSets, 1);

  const index = readFileSync(join(commercial, '..', 'pages', 'Index.ets'), 'utf8');
  const accountPage = readFileSync(join(commercial, '..', 'ui', 'ProductAccountPage.ets'), 'utf8');
  const locked = readFileSync(join(commercial, 'CommercialLockedView.ets'), 'utf8');
  assert.match(index, /ProductAccountPage\(\{ controller: this\.commercialActivation/);
  assert.match(accountPage, /onRestoreAccount:.*restoreAccountGrant/);
  assert.match(locked, /恢复账号中的已购权益（无需再次付款）/);
  assert.match(locked, /恢复 AppGallery 购买（备用）/);

  const failingController = new api.CommercialActivationController();
  failingController.configureEmailActivation({}, () => account);
  failingController.configureCommercial({},
    'https://license.example/v1/store/verify', 'https://license.example/v1/grants/refresh',
    account, { audience: 'com.superconnect.harmony' }, 'https://license.example/v1/account/delete');
  runtime.state.revokeFails = true;
  assert.equal(await failingController.deleteAccount(), false);
  assert.equal(failingController.state().stage, states.CommercialAccessStage.Locked);
  assert.match(failingController.state().detail, /缓存清理失败/);
  assert.equal(deletion.state.calls, 2);
  process.stdout.write('Harmony commercial activation controller fixture: authenticated deletion composition passed\n');
} finally {
  rmSync(work, { recursive: true, force: true });
}
