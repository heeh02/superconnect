#!/usr/bin/env node
import assert from 'node:assert/strict';
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));
const commercial = join(here, '..', 'main', 'ets', 'commercial');
const work = mkdtempSync(join(tmpdir(), 'sc-harmony-appgallery-'));

try {
  const coordinatorSource = readFileSync(join(commercial, 'AppGalleryPurchaseCoordinator.ets'), 'utf8');
  writeFileSync(join(work, 'AppGalleryPurchaseCoordinator.ts'), coordinatorSource);
  const api = await import(join(work, 'AppGalleryPurchaseCoordinator.ts'));
  const supporter = 'com.superconnect.commercial.supporter6.v1';
  const allDevice = 'com.superconnect.commercial.all-device66.v1';
  const account = 'account-binding-1';
  const reference = (token, product = supporter, user = account, requiresFinish = false) => ({
    purchaseToken: token,
    purchaseOrderId: `order-${token}`,
    productId: product,
    applicationUserName: user,
    kind: api.AppGalleryProductKind.NonConsumable,
    requiresFinish,
  });
  const events = [];
  const verifiedCatalog = {
    verified: true, currency: 'CNY', supporterMicroPrice: 28000000, allDeviceMicroPrice: 68000000,
  };
  class Effect {
    products = [
      { id: supporter, displayName: '支持档', displayPrice: 'CNY 28.00',
        currency: 'CNY', microPrice: 28000000, kind: 1 },
      { id: allDevice, displayName: '全设备互联档', displayPrice: 'CNY 68.00',
        currency: 'CNY', microPrice: 68000000, kind: 1 },
    ];
    purchaseResult = { kind: api.AppGalleryPurchaseResultKind.Verified, reference: reference('purchase') };
    restored = [];
    finished = [];
    accounts = [];
    loadCalls = 0;
    purchaseCalls = [];
    async loadProducts() { this.loadCalls += 1; return this.products; }
    async purchase(product, user) {
      this.purchaseCalls.push(product); this.accounts.push(user); return this.purchaseResult;
    }
    async restore(user) { this.accounts.push(user); return this.restored; }
    async finish(value) { this.events.push(`finish:${value.purchaseToken}`); this.finished.push(value.purchaseToken); }
  }
  class Server {
    accepted = true;
    references = [];
    async verify(value) {
      this.events.push(`verify:${value.purchaseToken}`);
      this.references.push(value.purchaseToken);
      return { verified: this.accepted, changed: true, authenticatedServerTimeUnixSeconds: 2000000000 };
    }
  }

  // Historical ¥6/¥66 catalogue data is an explicit negative case. Stable product IDs do not
  // authorize a price, and a rejected catalogue must never reach the provider purchase effect.
  const oldPriceEffect = new Effect(); const oldPriceServer = new Server();
  oldPriceEffect.products = [
    { id: supporter, displayName: '支持档', displayPrice: '¥6.00',
      currency: 'CNY', microPrice: 6000000, kind: 1 },
    { id: allDevice, displayName: '全设备互联档', displayPrice: '¥66.00',
      currency: 'CNY', microPrice: 66000000, kind: 1 },
  ];
  const oldPriceCoordinator = new api.AppGalleryPurchaseCoordinator(
    oldPriceEffect, oldPriceServer, account, verifiedCatalog);
  await oldPriceCoordinator.loadProducts();
  assert.equal(oldPriceCoordinator.state().kind, api.AppGalleryPurchaseStateKind.Failed);
  await oldPriceCoordinator.purchase(supporter);
  assert.deepEqual(oldPriceEffect.purchaseCalls, []);

  // Production uses the unverified contract even if the provider returns strings that look like
  // the target prices. New purchase remains closed, while historical AppGallery restore survives.
  const unverifiedEffect = new Effect(); const unverifiedServer = new Server();
  const unverifiedEvents = [];
  unverifiedEffect.events = unverifiedEvents; unverifiedServer.events = unverifiedEvents;
  unverifiedEffect.restored = [reference('legacy-restore', allDevice, account, true)];
  const unverifiedCoordinator = new api.AppGalleryPurchaseCoordinator(
    unverifiedEffect, unverifiedServer, account, api.unverifiedAppGalleryPurchaseCatalog());
  let unverifiedRefreshes = 0;
  unverifiedCoordinator.onSignedGrantRefreshRequired = () => { unverifiedRefreshes += 1; };
  await unverifiedCoordinator.loadProducts();
  assert.equal(unverifiedEffect.loadCalls, 0);
  assert.equal(unverifiedCoordinator.state().kind, api.AppGalleryPurchaseStateKind.Failed);
  await unverifiedCoordinator.purchase(supporter);
  assert.deepEqual(unverifiedEffect.purchaseCalls, []);
  assert.equal(unverifiedCoordinator.restoreAvailable(), true);
  await unverifiedCoordinator.restore();
  assert.deepEqual(unverifiedServer.references, ['legacy-restore']);
  assert.deepEqual(unverifiedEffect.finished, ['legacy-restore']);
  assert.equal(unverifiedRefreshes, 1);

  class FailingLoadEffect extends Effect {
    async loadProducts() { this.loadCalls += 1; throw new Error('catalog unavailable'); }
  }
  const failingLoadEffect = new FailingLoadEffect();
  const failingLoadCoordinator = new api.AppGalleryPurchaseCoordinator(
    failingLoadEffect, new Server(), account, verifiedCatalog);
  await failingLoadCoordinator.loadProducts();
  assert.equal(failingLoadCoordinator.state().kind, api.AppGalleryPurchaseStateKind.Failed);
  await failingLoadCoordinator.purchase(supporter);
  assert.deepEqual(failingLoadEffect.purchaseCalls, []);
  assert.equal(failingLoadCoordinator.restoreAvailable(), true);

  const effect = new Effect(); const server = new Server();
  effect.events = events; server.events = events;
  const coordinator = new api.AppGalleryPurchaseCoordinator(effect, server, account, verifiedCatalog);
  let refreshes = 0; coordinator.onSignedGrantRefreshRequired = () => { refreshes += 1; };
  await coordinator.loadProducts();
  assert.equal(coordinator.state().kind, api.AppGalleryPurchaseStateKind.Ready);
  assert.equal(coordinator.newPurchaseAvailable(), true);
  await coordinator.purchase(supporter);
  assert.deepEqual(server.references, ['purchase']);
  assert.deepEqual(effect.finished, ['purchase']);
  assert.equal(refreshes, 1);
  assert.equal(coordinator.state().kind, api.AppGalleryPurchaseStateKind.AwaitingSignedGrant);

  await coordinator.loadProducts();
  server.accepted = false; effect.purchaseResult = {
    kind: api.AppGalleryPurchaseResultKind.Verified, reference: reference('rejected'),
  };
  await coordinator.purchase(supporter);
  assert.deepEqual(effect.finished, ['purchase']);
  assert.equal(refreshes, 1);
  assert.equal(coordinator.state().kind, api.AppGalleryPurchaseStateKind.Failed);

  await coordinator.loadProducts();
  server.accepted = true; effect.purchaseResult = {
    kind: api.AppGalleryPurchaseResultKind.Verified, reference: reference('wrong-account', supporter, 'other'),
  };
  await coordinator.purchase(supporter);
  assert.deepEqual(server.references, ['purchase', 'rejected']);
  assert.deepEqual(effect.finished, ['purchase']);

  await coordinator.loadProducts();
  effect.purchaseResult = { kind: api.AppGalleryPurchaseResultKind.Cancelled, reference: null };
  const callsBeforeCancel = effect.purchaseCalls.length;
  await coordinator.purchase(supporter);
  assert.equal(coordinator.state().kind, api.AppGalleryPurchaseStateKind.Cancelled);
  assert.equal(effect.purchaseCalls.length, callsBeforeCancel + 1);
  assert.equal(coordinator.restoreAvailable(), true);
  await coordinator.purchase(supporter);
  assert.equal(coordinator.state().kind, api.AppGalleryPurchaseStateKind.Failed);
  assert.equal(effect.purchaseCalls.length, callsBeforeCancel + 1);

  effect.restored = [
    reference('restore-current', allDevice),
    reference('restore-unfinished', allDevice),
    reference('restore-unfinished', allDevice, account, true),
  ];
  await coordinator.restore();
  assert.deepEqual(server.references, ['purchase', 'rejected', 'restore-current', 'restore-unfinished']);
  assert.deepEqual(effect.finished, ['purchase', 'restore-unfinished']);
  assert.deepEqual(events.slice(-3), [
    'verify:restore-current', 'verify:restore-unfinished', 'finish:restore-unfinished',
  ]);
  assert.equal(refreshes, 2);
  assert.equal(coordinator.state().verifiedTransactions, 2);

  writeFileSync(join(work, 'NetworkKit.ts'), 'export const http = {};\n');
  const transportSource = readFileSync(join(commercial, 'CommercialStoreReferenceTransport.ets'), 'utf8')
    .replaceAll("'@kit.NetworkKit'", "'./NetworkKit.ts'")
    .replaceAll("'./AppGalleryPurchaseCoordinator'", "'./AppGalleryPurchaseCoordinator.ts'");
  writeFileSync(join(work, 'CommercialStoreReferenceTransport.ts'), transportSource);
  const transport = await import(join(work, 'CommercialStoreReferenceTransport.ts'));
  const validResponse = '{"contract":"SC-LICENSE-HTTP-v1","verified":true,"changed":true,"authenticatedServerTimeUnixSeconds":2000000000}';
  assert.equal(transport.CommercialStoreReferenceTransport.decode(validResponse).verified, true);
  assert.throws(() => transport.CommercialStoreReferenceTransport.decode(
    '{"contract":"SC-LICENSE-HTTP-v1","verified":false,"verified":true,"changed":true,"authenticatedServerTimeUnixSeconds":2000000000}'));
  assert.throws(() => transport.CommercialStoreReferenceTransport.decode(
    '{"contract":"SC-LICENSE-HTTP-v1","verified":true,"changed":true,"authenticatedServerTimeUnixSeconds":2000000000,"grant":"supporter"}'));

  writeFileSync(join(work, 'IAPKit.ts'), `
export const state = { responses: new Map(), queries: [] };
export const iap = { ProductType: { NONCONSUMABLE: 1 }, ProductStatus: { VALID: 0 },
  PurchaseQueryType: { CURRENT_ENTITLEMENT: 2, UNFINISHED: 1 }, IAPErrorCode: { USER_CANCELED: 1001860000 },
  queryPurchases: async (_context, options) => {
    state.queries.push(options.queryType);
    return { purchaseDataList: state.responses.get(options.queryType) ?? [], continuationToken: undefined };
  } };
`);
  writeFileSync(join(work, 'AbilityKit.ts'), 'export const common = {};\n');
  writeFileSync(join(work, 'Util.ts'), `
class Base64Helper { decodeSync(value: string): Uint8Array { return new Uint8Array(Buffer.from(value, 'base64url')); } }
Base64Helper.prototype.encodeToStringSync = function(value) { return Buffer.from(value).toString('base64url'); };
class TextDecoder { static create(): TextDecoder { return new TextDecoder(); }
  decodeToString(value: Uint8Array): string { return Buffer.from(value).toString('utf8'); } }
class TextEncoder { encodeInto(value: string): Uint8Array { return new Uint8Array(Buffer.from(value, 'utf8')); } }
const util = { Base64Helper, TextDecoder, TextEncoder, Type: { BASIC_URL_SAFE: 2 } }; export default util;
`);
  const iapSource = readFileSync(join(commercial, 'AppGalleryIapEffect.ets'), 'utf8')
    .replaceAll("'@kit.IAPKit'", "'./IAPKit.ts'")
    .replaceAll("'@kit.AbilityKit'", "'./AbilityKit.ts'")
    .replaceAll("'@ohos.util'", "'./Util.ts'")
    .replaceAll("'./AppGalleryPurchaseCoordinator'", "'./AppGalleryPurchaseCoordinator.ts'");
  writeFileSync(join(work, 'AppGalleryIapEffect.ts'), iapSource);
  const iapApi = await import(join(work, 'AppGalleryIapEffect.ts'));
  const payload = Buffer.from(JSON.stringify({ purchaseToken: 'opaque-token', purchaseOrderId: 'order-1',
    productId: supporter, productType: 1, developerPayload: account })).toString('base64url');
  const purchaseData = JSON.stringify({ jwsPurchaseOrder: `e30.${payload}.AA` });
  assert.equal(iapApi.AppGalleryIapEffect.reference(purchaseData, account).purchaseToken, 'opaque-token');
  assert.throws(() => iapApi.AppGalleryIapEffect.reference(purchaseData, 'other'));
  assert.throws(() => iapApi.AppGalleryIapEffect.reference(
    JSON.stringify({ jwsPurchaseOrder: `e30.${payload}=.AA` }), account));
  const unfinishedPayload = Buffer.from(JSON.stringify({ purchaseToken: 'unfinished-token',
    purchaseOrderId: 'unfinished-order', productId: allDevice, productType: 1,
    developerPayload: account })).toString('base64url');
  const iapEffect = new iapApi.AppGalleryIapEffect({});
  const iapState = await import(join(work, 'IAPKit.ts'));
  iapState.state.responses.set(2, [purchaseData]);
  iapState.state.responses.set(1, [JSON.stringify({ jwsPurchaseOrder: `e30.${unfinishedPayload}.AA` })]);
  const restoredReferences = await iapEffect.restore(account);
  assert.deepEqual(restoredReferences.map((value) => [value.purchaseToken, value.requiresFinish]), [
    ['opaque-token', false], ['unfinished-token', true],
  ]);
  assert.deepEqual(iapState.state.queries, [2, 1]);

  writeFileSync(join(work, 'Superconnect.ts'), `
export const state = { token: null as Uint8Array | null, status: 0, trusted: 0 };
const api = { commercialGrantVerify: (token: Uint8Array, _key: Uint8Array, _issuer: string,
  _audience: string, _thumbprint: Uint8Array, _now: number, trusted: number) => {
  state.token = token; state.trusted = trusted; return { status: state.status, grant: 1, validity: 1,
    expiresAtUnixSeconds: 2000259205, offlineGraceUntilUnixSeconds: 2001468805, grantVersion: 1 };
} }; export default api;
`);
  const grantSource = readFileSync(join(commercial, 'CommercialGrantVerifier.ets'), 'utf8')
    .replaceAll("'@ohos.util'", "'./Util.ts'")
    .replaceAll("'libsuperconnect.so'", "'./Superconnect.ts'");
  writeFileSync(join(work, 'CommercialGrantVerifier.ts'), grantSource);
  const grantApi = await import(join(work, 'CommercialGrantVerifier.ts'));
  const native = await import(join(work, 'Superconnect.ts'));
  const licenseHeader = Buffer.from(JSON.stringify({ alg: 'ES256', typ: 'SC-LICENSE-v1', kid: 'k1' }))
    .toString('base64url');
  const licenseToken = `${licenseHeader}.e30.AA`;
  const verified = grantApi.CommercialGrantVerifier.verify(licenseToken, {
    issuer: 'https://license.superconnect.test', audience: 'com.superconnect.harmony',
    verificationKeys: [{ keyId: 'k1', publicKeySEC1: new Uint8Array(65).fill(4) }],
  }, new Uint8Array(32).fill(9), 2000000006, 2000000005);
  assert.equal(verified.grant, grantApi.HarmonyCommercialRuntimeGrant.Supporter);
  assert.equal(native.state.token.every((value) => value === 0), true);
  const duplicateHeader = Buffer.from('{"alg":"ES256","typ":"SC-LICENSE-v1","kid":"k1","kid":"k2"}')
    .toString('base64url');
  assert.throws(() => grantApi.CommercialGrantVerifier.verify(`${duplicateHeader}.e30.AA`, {
    issuer: 'https://license.superconnect.test', audience: 'com.superconnect.harmony',
    verificationKeys: [{ keyId: 'k1', publicKeySEC1: new Uint8Array(65).fill(4) }],
  }, new Uint8Array(32), 2000000006, 2000000005));
  native.state.status = 12;
  assert.throws(() => grantApi.CommercialGrantVerifier.verify(licenseToken, {
    issuer: 'https://license.superconnect.test', audience: 'com.superconnect.harmony',
    verificationKeys: [{ keyId: 'k1', publicKeySEC1: new Uint8Array(65).fill(4) }],
  }, new Uint8Array(32), 2000000006, 2000000005));

  writeFileSync(join(work, 'Huks.ts'), `
export const state = { exists: false, message: null as Uint8Array | null };
const huks = {
  HuksTag: { HUKS_TAG_ALGORITHM: 1, HUKS_TAG_KEY_SIZE: 2, HUKS_TAG_PURPOSE: 3, HUKS_TAG_DIGEST: 4 },
  HuksKeyAlg: { HUKS_ALG_ECC: 2 }, HuksKeySize: { HUKS_ECC_KEY_SIZE_256: 256 },
  HuksKeyPurpose: { HUKS_KEY_PURPOSE_SIGN: 4 }, HuksKeyDigest: { HUKS_DIGEST_SHA256: 12 },
  hasKeyItem: async () => state.exists, generateKeyItem: async () => { state.exists = true; },
  exportKeyItem: async () => ({ outData: new Uint8Array(65).fill(4) }),
  initSession: async () => ({ handle: 1 }),
  finishSession: async (_handle: number, options: { inData?: Uint8Array }) => {
    state.message = options.inData ?? null; return { outData: new Uint8Array(64).fill(0x80) };
  }, abortSession: async () => {},
}; export default huks;
`);
  writeFileSync(join(work, 'Crypto.ts'), `
class Md { updateSync(_value: Object): void {} digestSync(): { data: Uint8Array } {
  return { data: new Uint8Array(32).fill(7) }; } }
const cryptoFramework = { createMd: (_name: string): Md => new Md() }; export default cryptoFramework;
`);
  const deviceSource = readFileSync(join(commercial, 'CommercialDeviceKey.ets'), 'utf8')
    .replaceAll("'@ohos.security.cryptoFramework'", "'./Crypto.ts'")
    .replaceAll("'@ohos.security.huks'", "'./Huks.ts'");
  writeFileSync(join(work, 'CommercialDeviceKey.ts'), deviceSource);
  const deviceApi = await import(join(work, 'CommercialDeviceKey.ts'));
  const device = new deviceApi.HuksCommercialDeviceKey();
  const identity = await device.loadOrCreate();
  assert.equal(identity.publicKeySEC1.length, 65);
  assert.equal(identity.thumbprintSHA256.every((value) => value === 7), true);
  const signature = await device.sign(new Uint8Array([1, 2, 3]));
  assert.equal(signature[0], 0x30);
  assert.ok(signature.length >= 70 && signature.length <= 72);

  writeFileSync(join(work, 'Base.ts'), 'export class BusinessError extends Error { code: number = 0; }\n');
  writeFileSync(join(work, 'Asset.ts'), `
export const state = { secret: null as Uint8Array | null };
const Tag = { ALIAS: 1, SECRET: 2, RETURN_TYPE: 3, ACCESSIBILITY: 4 };
const ErrorCode = { NOT_FOUND: 404, DUPLICATED: 409 };
const failure = (code: number) => { const error: Error & { code?: number } = new Error(); error.code = code; return error; };
const asset = { Tag, ErrorCode, ReturnType: { ALL: 1 }, Accessibility: { DEVICE_FIRST_UNLOCKED: 1 },
  query: async () => { if (state.secret === null) throw failure(404); return [new Map([[Tag.SECRET, state.secret.slice()]])]; },
  add: async (value: Map<number, Object>) => { if (state.secret !== null) throw failure(409);
    state.secret = (value.get(Tag.SECRET) as Uint8Array).slice(); },
  update: async (_query: Map<number, Object>, value: Map<number, Object>) => {
    state.secret = (value.get(Tag.SECRET) as Uint8Array).slice(); },
  remove: async () => { if (state.secret === null) throw failure(404); state.secret = null; },
}; export default asset;
`);
  const cacheSource = readFileSync(join(commercial, 'CommercialGrantCache.ets'), 'utf8')
    .replaceAll("'@ohos.base'", "'./Base.ts'")
    .replaceAll("'@ohos.security.asset'", "'./Asset.ts'")
    .replaceAll("'@ohos.util'", "'./Util.ts'");
  writeFileSync(join(work, 'CommercialGrantCache.ts'), cacheSource);
  const cacheApi = await import(join(work, 'CommercialGrantCache.ts'));
  const cache = new cacheApi.AssetCommercialGrantCache();
  await cache.store({ token: new Uint8Array(Buffer.from(licenseToken)),
    deviceThumbprintSHA256: new Uint8Array(32).fill(7), lastTrustedServerUnixSeconds: 2000000005 });
  const cached = await cache.load();
  assert.equal(cached.lastTrustedServerUnixSeconds, 2000000005);
  await assert.rejects(cache.store({ token: new Uint8Array(Buffer.from(licenseToken)),
    deviceThumbprintSHA256: new Uint8Array(32).fill(8), lastTrustedServerUnixSeconds: 2000000006 }));
  assert.equal(await cache.load(), null);

  const runtimeSource = readFileSync(join(commercial, 'CommercialAccessRuntime.ets'), 'utf8')
    .replaceAll("'@ohos.util'", "'./Util.ts'")
    .replaceAll("'./CommercialGrantCache'", "'./CommercialGrantCache.ts'")
    .replaceAll("'./CommercialDeviceKey'", "'./CommercialDeviceKey.ts'")
    .replaceAll("'./CommercialGrantVerifier'", "'./CommercialGrantVerifier.ts'")
    .replaceAll("'./CommercialDeletionFence'", "'./CommercialDeletionFence.ts'");
  writeFileSync(join(work, 'CommercialDeletionFence.ts'), `
export interface HarmonyCommercialDeletionFence {
  isSet(): Promise<boolean>; set(): Promise<void>; clear(): Promise<void>;
}
export class AssetCommercialDeletionFence implements HarmonyCommercialDeletionFence {
  async isSet() { return false; }
  async set() {}
  async clear() {}
}
`);
  writeFileSync(join(work, 'CommercialAccessRuntime.ts'), runtimeSource);
  const runtimeApi = await import(join(work, 'CommercialAccessRuntime.ts'));
  class FakeKey {
    identity = { publicKeySEC1: new Uint8Array(65).fill(4), thumbprintSHA256: new Uint8Array(32).fill(7) };
    async loadOrCreate() { return this.identity; }
    async sign() { return new Uint8Array([1]); }
  }
  class FakeCache {
    value = null; removals = 0;
    async load() { return this.value; }
    async store(value) { this.value = { token: value.token.slice(),
      deviceThumbprintSHA256: value.deviceThumbprintSHA256.slice(),
      lastTrustedServerUnixSeconds: value.lastTrustedServerUnixSeconds }; }
    async remove() { this.value = null; this.removals += 1; }
  }
  const runtimeCache = new FakeCache(); const runtimeKey = new FakeKey();
  runtimeCache.value = { token: new Uint8Array(Buffer.from(licenseToken)),
    deviceThumbprintSHA256: new Uint8Array(32).fill(7), lastTrustedServerUnixSeconds: 2000000100 };
  const runtime = new runtimeApi.HarmonyCommercialAccessRuntime({
    issuer: 'https://license.superconnect.test', audience: 'com.superconnect.harmony',
    verificationKeys: [{ keyId: 'k1', publicKeySEC1: new Uint8Array(65).fill(4) }],
  }, runtimeKey, runtimeCache, new (class {
    async isSet() { return false; }
    async set() {}
    async clear() {}
  })());
  native.state.status = 0;
  await runtime.acceptAuthenticatedServerGrant(licenseToken, 2000000005, 2000000006);
  assert.equal(native.state.trusted, 2000000100);
  runtimeCache.value.deviceThumbprintSHA256.fill(8);
  assert.equal(await runtime.restoreCachedGrant(2000000101), null);
  assert.equal(runtimeCache.value, null);

  const proofSource = readFileSync(join(commercial, 'CommercialDeviceProof.ets'), 'utf8')
    .replaceAll("'@ohos.util'", "'./Util.ts'")
    .replaceAll("'./CommercialDeviceKey'", "'./CommercialDeviceKey.ts'");
  writeFileSync(join(work, 'CommercialDeviceProof.ts'), proofSource);
  const proofApi = await import(join(work, 'CommercialDeviceProof.ts'));
  const vector = JSON.parse(readFileSync(join(here, '..', '..', '..', '..',
    'commercial', 'test-vectors', 'sc-device-proof-v1.json'), 'utf8'));
  const fromHex = (value) => new Uint8Array(Buffer.from(value, 'hex'));
  const vectorMessage = proofApi.CommercialDeviceProof.message({
    challengeId: vector.challengeId, operation: proofApi.HarmonyDeviceProofOperation.Refresh,
    audience: vector.audience, nonce: fromHex(vector.nonceHex),
    expiresAtUnixSeconds: vector.expiresAtUnixSeconds,
  }, fromHex(vector.publicKeySEC1Hex));
  assert.equal(Buffer.from(vectorMessage).toString('hex'), vector.messageHex);
  vectorMessage.fill(0);

  const wireSource = readFileSync(join(commercial, 'CommercialLicenseServiceWire.ets'), 'utf8')
    .replaceAll("'@ohos.util'", "'./Util.ts'")
    .replaceAll("'./CommercialDeviceProof'", "'./CommercialDeviceProof.ts'");
  writeFileSync(join(work, 'CommercialLicenseServiceWire.ts'), wireSource);
  const wireApi = await import(join(work, 'CommercialLicenseServiceWire.ts'));
  const nonce = Buffer.alloc(32, 0x22).toString('base64url');
  const challenge = JSON.stringify({ contract: 'SC-LICENSE-HTTP-v1', operation: 'refresh',
    audience: 'com.superconnect.harmony', challengeId: 'refresh-harmony-1', nonceBase64URL: nonce,
    expiresAtUnixSeconds: 2000000122, authenticatedServerTimeUnixSeconds: 2000000002 });
  assert.equal(wireApi.CommercialLicenseServiceWire.challenge(challenge,
    wireApi.HarmonyLicenseOperation.Refresh, 'com.superconnect.harmony').nonce.length, 32);
  assert.throws(() => wireApi.CommercialLicenseServiceWire.challenge(
    challenge.replace('"operation":"refresh"', '"operation":"refresh","operation":"enroll"'),
    wireApi.HarmonyLicenseOperation.Refresh, 'com.superconnect.harmony'));

  const exchangeSource = readFileSync(join(commercial, 'CommercialLicenseExchange.ets'), 'utf8')
    .replaceAll("'./CommercialAccessRuntime'", "'./CommercialAccessRuntime.ts'")
    .replaceAll("'./CommercialDeviceKey'", "'./CommercialDeviceKey.ts'")
    .replaceAll("'./CommercialDeviceProof'", "'./CommercialDeviceProof.ts'")
    .replaceAll("'./CommercialGrantVerifier'", "'./CommercialGrantVerifier.ts'")
    .replaceAll("'./CommercialLicenseServiceWire'", "'./CommercialLicenseServiceWire.ts'");
  writeFileSync(join(work, 'CommercialLicenseExchange.ts'), exchangeSource);
  const exchangeApi = await import(join(work, 'CommercialLicenseExchange.ts'));
  class ExchangeKey extends FakeKey {
    async sign() { return fromHex(vector.signatureDERHex); }
  }
  class ExchangeTransport {
    operations = [];
    async requestChallenge(body) {
      const request = JSON.parse(body); this.operations.push(request.operation);
      return JSON.stringify({ contract: 'SC-LICENSE-HTTP-v1', operation: request.operation,
        audience: 'com.superconnect.harmony', challengeId: `${request.operation}-harmony-1`,
        nonceBase64URL: nonce, expiresAtUnixSeconds: 2000000122,
        authenticatedServerTimeUnixSeconds: 2000000002 });
    }
    async submitEnrollment() { return JSON.stringify({ contract: 'SC-LICENSE-HTTP-v1',
      deviceKeyThumbprintBase64URL: Buffer.alloc(32, 7).toString('base64url'), changed: true,
      authenticatedServerTimeUnixSeconds: 2000000002 }); }
    async submitRefresh() { return JSON.stringify({ contract: 'SC-LICENSE-HTTP-v1', token: licenseToken,
      authenticatedServerTimeUnixSeconds: 2000000005 }); }
  }
  const exchangeCache = new FakeCache(); const exchangeKey = new ExchangeKey();
  const exchangeRuntime = new runtimeApi.HarmonyCommercialAccessRuntime({
    issuer: 'https://license.superconnect.test', audience: 'com.superconnect.harmony',
    verificationKeys: [{ keyId: 'k1', publicKeySEC1: new Uint8Array(65).fill(4) }],
  }, exchangeKey, exchangeCache, new (class {
    async isSet() { return false; }
    async set() {}
    async clear() {}
  })());
  const exchangeTransport = new ExchangeTransport();
  const exchange = new exchangeApi.CommercialLicenseExchange(
    exchangeRuntime, exchangeKey, exchangeTransport, 'com.superconnect.harmony');
  await exchange.enroll();
  await exchange.refresh(2000000006);
  assert.deepEqual(exchangeTransport.operations, ['enroll', 'refresh']);
  assert.equal(exchangeCache.value.lastTrustedServerUnixSeconds, 2000000005);

  const gate = readFileSync(join(commercial, 'CommercialAccessGate.ets'), 'utf8');
  assert.match(gate, /new HarmonyCommercialAccessRuntime\(null\)/);
  assert.match(gate, /const verified: HarmonyVerifiedCommercialGrant \| null = await this\.runtime\.restoreCachedGrant\(now\)/);
  assert.doesNotMatch(gate, /return true|commercialAuthorized\s*=\s*true/);
  assert.match(gate, /unverifiedAppGalleryPurchaseCatalog\(\)/);
  const lockedView = readFileSync(join(commercial, 'CommercialLockedView.ets'), 'utf8');
  assert.doesNotMatch(lockedView, /支持档 · ¥6'/);
  assert.doesNotMatch(lockedView, /全设备互联 · ¥66'/);
  assert.match(lockedView, /正式购买暂未开放/);
  assert.match(lockedView, /purchaseEnabled/);
  assert.match(lockedView, /restoreEnabled/);
  assert.match(lockedView, /已公开 FOSS 预览是独立发行/);
  assert.match(lockedView, /自提需求服务 · ¥666/);
  const reviewNotes = readFileSync(join(here, '..', '..', '..', 'store',
    'review-notes-zh-Hans.md'), 'utf8');
  assert.doesNotMatch(reviewNotes, /CNY 6\.00|CNY 66\.00/);
  assert.match(reviewNotes, /CNY 28\.00 \/ 68\.00/);
  assert.match(reviewNotes, /均为一次性/);
  assert.match(reviewNotes, /新购买保持关闭/);
  process.stdout.write('Harmony AppGallery purchase/restore delivery fixture passed\n');
} finally {
  rmSync(work, { recursive: true, force: true });
}
