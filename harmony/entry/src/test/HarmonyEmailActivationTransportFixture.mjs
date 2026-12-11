#!/usr/bin/env node
import assert from 'node:assert/strict';
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));
const sourcePath = join(here, '..', 'main', 'ets', 'commercial',
  'CommercialEmailActivationTransport.ets');
const work = mkdtempSync(join(tmpdir(), 'sc-harmony-email-transport-'));

try {
  writeFileSync(join(work, 'NetworkKit.ts'), `
export const state = { response: { responseCode: 202, result: '{}', header: { 'content-type': 'application/json' } }, options: null, destroyed: 0 };
export const http = {
  RequestMethod: { POST: 1 }, HttpDataType: { STRING: 2 },
  createHttp: () => ({
    request: async (_endpoint, options) => { state.options = options; return state.response; },
    destroy: () => { state.destroyed += 1; },
  }),
};
`);
  const source = readFileSync(sourcePath, 'utf8').replaceAll(
    "'@kit.NetworkKit'", "'./NetworkKit.ts'");
  writeFileSync(join(work, 'CommercialEmailActivationTransport.ts'), source);
  const api = await import(join(work, 'CommercialEmailActivationTransport.ts'));
  const network = await import(join(work, 'NetworkKit.ts'));
  const transport = new api.HarmonyCommercialEmailActivationTransport(
    'https://license.example/v1/account/email/code',
    'https://license.example/v1/account/email/session');
  await transport.requestCode('{"email":"person@domain.example"}');
  assert.equal(network.state.options.maxRedirects, 0);
  assert.equal(network.state.options.header.Authorization, undefined);
  assert.equal(network.state.destroyed, 1);
  network.state.response = {
    responseCode: 200, result: '{"contract":"SC-EMAIL-ACTIVATION-v1"}',
    header: { 'content-type': 'application/json; charset=utf-8' },
  };
  await transport.verifyCode('{"requestId":"em_r","code":"123456"}');
  assert.equal(network.state.destroyed, 2);
  network.state.response = {
    responseCode: 200,
    result: JSON.stringify({ contract: 'SC-EMAIL-ACTIVATION-v1', sessionToken: 't'.repeat(2048), expiresAtUnixSeconds: 1900 }),
    header: { 'content-type': 'application/json' },
  };
  await transport.verifyCode('{"requestId":"em_r","code":"123456"}');
  assert.equal(network.state.destroyed, 3);
  network.state.response = { responseCode: 302, result: '{}', header: { 'content-type': 'application/json' } };
  await assert.rejects(transport.requestCode('{}'), /commercial_email_response_invalid/);
  assert.throws(() => new api.HarmonyCommercialEmailActivationTransport(
    'http://license.example/v1/account/email/code',
    'https://license.example/v1/account/email/session'));
  assert.throws(() => new api.HarmonyCommercialEmailActivationTransport(
    'https://one.example/v1/account/email/code',
    'https://two.example/v1/account/email/session'));
  process.stdout.write('Harmony email activation transport fixture: endpoint/status/redirect/max-token boundary passed\n');
} finally {
  rmSync(work, { recursive: true, force: true });
}
