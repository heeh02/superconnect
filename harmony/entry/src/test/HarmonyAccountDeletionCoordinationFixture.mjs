#!/usr/bin/env node
import assert from 'node:assert/strict';
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));
const commercial = join(here, '..', 'main', 'ets', 'commercial');
const work = mkdtempSync(join(tmpdir(), 'sc-harmony-delete-coordination-'));

async function drain() {
  for (let index = 0; index < 16; index += 1) await Promise.resolve();
}

try {
  writeFileSync(join(work, 'CommercialAccessState.ts'), readFileSync(
    join(commercial, 'CommercialAccessState.ets'), 'utf8'));
  writeFileSync(join(work, 'Superconnect.ts'),
    'export default { commercialVerifierAvailable: () => false };\n');
  writeFileSync(join(work, 'Coordinator.ts'), readFileSync(
    join(commercial, 'AppGalleryPurchaseCoordinator.ets'), 'utf8'));
  writeFileSync(join(work, 'Iap.ts'), `
export class AppGalleryIapEffect {
  constructor(_context) {}
  async loadProducts() { return []; }
  async purchase(productId, applicationUserName) {
    return { kind: 1, reference: { purchaseToken: 'purchase-token', purchaseOrderId: 'order-1',
      productId, applicationUserName, kind: 1, requiresFinish: false } };
  }
  async restore(applicationUserName) { return [{ purchaseToken: 'restore-token',
    purchaseOrderId: 'restore-order', productId: 'com.superconnect.commercial.supporter6.v1',
    applicationUserName, kind: 1, requiresFinish: false }]; }
  async finish() {}
}
`);
  writeFileSync(join(work, 'Store.ts'), `
export const state = { calls: 0, wait: null };
export class CommercialStoreReferenceTransport {
  constructor(_endpoint, _account) {}
  async verify(_reference) {
    state.calls += 1;
    return await new Promise((resolve, reject) => { state.wait = { resolve, reject }; });
  }
}
export interface HarmonyCommercialAccountSession {}
`);
  writeFileSync(join(work, 'Runtime.ts'), `
export class HarmonyCommercialAccessRuntime {
  constructor() {}
  async restoreCachedGrant() { return null; }
  async markAccountDeleted() {}
  async revoke() {}
}
`);
  writeFileSync(join(work, 'Cache.ts'), 'export class AssetCommercialGrantCache {}\n');
  writeFileSync(join(work, 'Key.ts'), 'export class HuksCommercialDeviceKey {}\n');
  writeFileSync(join(work, 'Exchange.ts'), `
export class CommercialLicenseExchange {
  constructor() {}
  async enroll() {}
  async refresh() { return {}; }
}
`);
  writeFileSync(join(work, 'Transport.ts'), 'export class CommercialLicenseTransport {}\n');
  writeFileSync(join(work, 'Deletion.ts'), `
export const state = { calls: 0 };
export class HarmonyCommercialAccountDeletionTransport {
  constructor() {}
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
  const controllerSource = readFileSync(join(commercial, 'CommercialActivationController.ets'), 'utf8')
    .replaceAll("'./AppGalleryPurchaseCoordinator'", "'./Coordinator.ts'")
    .replaceAll("'./CommercialAccessGate'", "'./CommercialAccessGate.ts'")
    .replaceAll("'./CommercialAccessState'", "'./CommercialAccessState.ts'")
    .replaceAll("'./CommercialStoreReferenceTransport'", "'./Store.ts'")
    .replaceAll("'./CommercialGrantVerifier'", "'./Grant.ts'")
    .replaceAll("'./CommercialEmailActivation'", "'./Email.ts'")
    .replaceAll("'@kit.AbilityKit'", "'./Ability.ts'");
  writeFileSync(join(work, 'CommercialActivationController.ts'), controllerSource);
  writeFileSync(join(work, 'Grant.ts'), 'export interface HarmonyCommercialGrantConfiguration {}\n');
  writeFileSync(join(work, 'Ability.ts'), 'export interface common {}\n');

  const api = await import(join(work, 'CommercialActivationController.ts'));
  const email = await import(join(work, 'Email.ts'));
  const store = await import(join(work, 'Store.ts'));
  const deletion = await import(join(work, 'Deletion.ts'));
  const account = { applicationUserName: 'email_' + 'A'.repeat(43),
    authorizationHeaders: async () => ({ Authorization: 'Bearer session' }) };
  const configure = () => {
    const controller = new api.CommercialActivationController();
    controller.configureEmailActivation({}, () => account);
    email.state.account = account;
    controller.configureCommercial({}, 'https://license.superconnect.cn/v1/store/verify',
      'https://license.superconnect.cn/v1/grants/refresh', account,
      { audience: 'com.superconnect.harmony' },
      'https://license.superconnect.cn/v1/account/delete');
    return controller;
  };

  const successful = configure();
  const purchase = successful.restorePurchase();
  await drain();
  assert.equal(store.state.calls, 1);
  assert.equal(successful.accountDeletionAvailable(), false);
  assert.equal(await successful.deleteAccount(), false);
  assert.equal(deletion.state.calls, 0);
  store.state.wait.resolve({ verified: true, changed: true,
    authenticatedServerTimeUnixSeconds: 2000000000 });
  await purchase; await drain();
  assert.equal(successful.accountDeletionAvailable(), true);
  assert.equal(await successful.deleteAccount(), true);
  assert.equal(deletion.state.calls, 1);

  store.state.wait = null;
  const failed = configure();
  const rejectedPurchase = failed.restorePurchase();
  await drain();
  assert.equal(failed.accountDeletionAvailable(), false);
  assert.equal(await failed.deleteAccount(), false);
  assert.equal(deletion.state.calls, 1);
  store.state.wait.reject(new Error('store verification failed'));
  await rejectedPurchase; await drain();
  assert.equal(failed.accountDeletionAvailable(), true);
  assert.equal(await failed.deleteAccount(), true);
  assert.equal(deletion.state.calls, 2);

  process.stdout.write('Harmony account deletion coordination fixture passed\n');
} finally {
  rmSync(work, { recursive: true, force: true });
}
