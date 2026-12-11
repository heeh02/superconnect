#!/usr/bin/env node
import assert from 'node:assert/strict';
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));
const source = join(here, '..', 'main', 'ets', 'commercial',
  'CommercialAccountDeletionTransport.ets');
const work = mkdtempSync(join(tmpdir(), 'sc-harmony-account-delete-'));

try {
  writeFileSync(join(work, 'NetworkKit.ts'), `
export const state = { options: null, response: { responseCode: 204, result: '' }, destroyed: 0 };
export const http = {
  RequestMethod: { POST: 1 }, HttpDataType: { STRING: 2 },
  createHttp: () => ({
    request: async (_endpoint, options) => { state.options = options; return state.response; },
    destroy: () => { state.destroyed += 1; },
  }),
};
`);
  writeFileSync(join(work, 'CommercialAccountDeletionTransport.ts'), readFileSync(source, 'utf8')
    .replaceAll("'@kit.NetworkKit'", "'./NetworkKit.ts'"));
  const api = await import(join(work, 'CommercialAccountDeletionTransport.ts'));
  const network = await import(join(work, 'NetworkKit.ts'));
  const account = {
    authorizationHeaders: async () => ({ Authorization: 'Bearer session-1' }),
  };
  const transport = new api.HarmonyCommercialAccountDeletionTransport(
    'https://license.example/v1/account/delete', account);

  await transport.deleteAccount();
  assert.equal(network.state.options.method, 1);
  assert.equal(network.state.options.extraData, '{"confirm":true}');
  assert.equal(network.state.options.header.Authorization, 'Bearer session-1');
  assert.equal(network.state.options.maxRedirects, 0);
  assert.equal(network.state.destroyed, 1);

  network.state.response = { responseCode: 200, result: '' };
  await assert.rejects(transport.deleteAccount(), /commercial_account_deletion_rejected/);
  network.state.response = { responseCode: 204, result: '{"deleted":true}' };
  await assert.rejects(transport.deleteAccount(), /commercial_account_deletion_rejected/);
  assert.equal(network.state.destroyed, 3);

  for (const endpoint of [
    'http://license.example/v1/account/delete',
    'https://license.example/v1/account/delete/',
    'https://license.example/v1/account/delete?x=1',
    'https://license.example/v1/account/delete#fragment',
    'https://license..example/v1/account/delete',
  ]) {
    assert.throws(() => new api.HarmonyCommercialAccountDeletionTransport(endpoint, account),
      /commercial_account_deletion_endpoint_invalid/);
  }

  process.stdout.write('Harmony account deletion fixture: exact authenticated 204 contract passed\n');
} finally {
  rmSync(work, { recursive: true, force: true });
}
