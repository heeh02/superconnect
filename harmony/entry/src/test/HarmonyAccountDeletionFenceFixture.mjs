#!/usr/bin/env node
import assert from 'node:assert/strict';
import { mkdtempSync, rmSync, writeFileSync, readFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));
const commercial = join(here, '..', 'main', 'ets', 'commercial');
const work = mkdtempSync(join(tmpdir(), 'sc-harmony-account-delete-fence-'));

try {
  writeFileSync(join(work, 'Cache.ts'), 'export class AssetCommercialGrantCache {}\n');
  writeFileSync(join(work, 'Key.ts'), 'export class HuksCommercialDeviceKey {}\n');
  writeFileSync(join(work, 'Base.ts'), 'export class BusinessError extends Error { code = 0; }\n');
  writeFileSync(join(work, 'Util.ts'), `
export class TextDecoder {
  static create(_name: string): TextDecoder { return new TextDecoder(); }
  decodeToString(value: Uint8Array): string { return Buffer.from(value).toString('utf8'); }
}
export class TextEncoder {
  encodeInto(value: string): Uint8Array { return new Uint8Array(Buffer.from(value, 'utf8')); }
}
export default { TextDecoder, TextEncoder };
`);
  writeFileSync(join(work, 'Asset.ts'), `
export const state = { values: new Map() };
const Tag = { ALIAS: 1, SECRET: 2, RETURN_TYPE: 3, ACCESSIBILITY: 4 };
const ErrorCode = { NOT_FOUND: 404, DUPLICATED: 409 };
const failure = (code) => { const error = new Error(); error.code = code; return error; };
const keyOf = (value) => Buffer.from(value).toString('hex');
const asset = {
  Tag, ErrorCode, ReturnType: { ALL: 1 }, Accessibility: { DEVICE_FIRST_UNLOCKED: 1 },
  query: async (query) => {
    const value = state.values.get(keyOf(query.get(Tag.ALIAS)));
    if (value === undefined) throw failure(404);
    return [new Map([[Tag.SECRET, value.slice()]])];
  },
  add: async (attributes) => {
    const key = keyOf(attributes.get(Tag.ALIAS));
    if (state.values.has(key)) throw failure(409);
    state.values.set(key, attributes.get(Tag.SECRET).slice());
  },
  remove: async (query) => {
    const key = keyOf(query.get(Tag.ALIAS));
    if (!state.values.delete(key)) throw failure(404);
  },
};
export default asset;
`);
  const fenceSource = readFileSync(join(commercial, 'CommercialDeletionFence.ets'), 'utf8')
    .replaceAll("'@ohos.base'", "'./Base.ts'")
    .replaceAll("'@ohos.security.asset'", "'./Asset.ts'")
    .replaceAll("'@ohos.util'", "'./Util.ts'");
  writeFileSync(join(work, 'Fence.ts'), fenceSource);
  writeFileSync(join(work, 'Grant.ts'), `
export class CommercialGrantVerifier {
  static verify() { return { grant: 1, expiresAtUnixSeconds: 2000001000 }; }
}
`);
  const source = readFileSync(join(commercial, 'CommercialAccessRuntime.ets'), 'utf8')
    .replaceAll("'@ohos.util'", "'./Util.ts'")
    .replaceAll("'./CommercialGrantCache'", "'./Cache.ts'")
    .replaceAll("'./CommercialDeviceKey'", "'./Key.ts'")
    .replaceAll("'./CommercialGrantVerifier'", "'./Grant.ts'")
    .replaceAll("'./CommercialDeletionFence'", "'./Fence.ts'");
  writeFileSync(join(work, 'CommercialAccessRuntime.ts'), source);
  const api = await import(join(work, 'CommercialAccessRuntime.ts'));
  const fenceApi = await import(join(work, 'Fence.ts'));
  class FailingCache {
    constructor() {
      this.value = {
        token: new Uint8Array([116, 111, 107, 101, 110]),
        deviceThumbprintSHA256: new Uint8Array(32).fill(7),
        lastTrustedServerUnixSeconds: 2000000001,
      };
      this.loads = 0; this.removes = 0;
    }
    async load() { this.loads += 1; return this.value; }
    async store(value) { this.value = { token: value.token.slice(),
      deviceThumbprintSHA256: value.deviceThumbprintSHA256.slice(),
      lastTrustedServerUnixSeconds: value.lastTrustedServerUnixSeconds }; }
    async remove() { this.removes += 1; throw new Error('asset remove unavailable'); }
  }
  const key = { async loadOrCreate() {
    return { publicKeySEC1: new Uint8Array(65).fill(4), thumbprintSHA256: new Uint8Array(32).fill(7) };
  } };
  const config = {
    issuer: 'https://license.example', audience: 'com.superconnect.harmony',
    verificationKeys: [{ keyId: 'k1', publicKeySEC1: new Uint8Array(65).fill(4) }],
  };
  const cache = new FailingCache();
  const fence = new fenceApi.AssetCommercialDeletionFence();
  const runtime = new api.HarmonyCommercialAccessRuntime(config, key, cache, fence);

  await runtime.markAccountDeleted();
  assert.equal(await fence.isSet(), true);
  await assert.rejects(runtime.revoke(), /commercial_grant_revoke_failed/);
  assert.equal(cache.removes, 1);

  // A new runtime instance sees the durable deletion fence before touching the stale grant.
  const restarted = new api.HarmonyCommercialAccessRuntime(config, key, cache, fence);
  assert.equal(await restarted.restoreCachedGrant(2000000010), null);
  assert.equal(cache.loads, 0);

  // A later provider-verified server grant is the only path that clears the fence.
  await restarted.acceptAuthenticatedServerGrant('new-server-grant', 2000000011, 2000000012);
  assert.equal(await fence.isSet(), false);

  process.stdout.write('Harmony account deletion fence fixture: cache failure/restart isolation passed\n');
} finally {
  rmSync(work, { recursive: true, force: true });
}
