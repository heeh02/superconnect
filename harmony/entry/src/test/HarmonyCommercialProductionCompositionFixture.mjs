#!/usr/bin/env node
import assert from 'node:assert/strict';
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));
const main = join(here, '..', 'main');
const commercial = join(main, 'ets', 'commercial');
const work = mkdtempSync(join(tmpdir(), 'sc-harmony-commercial-production-'));

const encode = (value) => Buffer.from(value).toString('base64url');
const bytes = (value) => new Uint8Array(Buffer.from(value, 'utf8'));

try {
  writeFileSync(join(work, 'Util.ts'), `
class Base64Helper {
  decodeSync(value: string): Uint8Array { return new Uint8Array(Buffer.from(value, 'base64url')); }
  encodeToStringSync(value: Uint8Array): string { return Buffer.from(value).toString('base64url'); }
}
class TextDecoder { static create(): TextDecoder { return new TextDecoder(); }
  decodeToString(value: Uint8Array): string { return Buffer.from(value).toString('utf8'); } }
class TextEncoder { encodeInto(value: string): Uint8Array {
  return new Uint8Array(Buffer.from(value, 'utf8')); } }
export default { Base64Helper, TextDecoder, TextEncoder, Type: { BASIC_URL_SAFE: 2 } };
`);
  writeFileSync(join(work, 'Ability.ts'), 'export const common = {};\n');
  writeFileSync(join(work, 'Grant.ts'), `
export interface HarmonyCommercialGrantConfiguration {}
export interface HarmonyCommercialVerificationKey {}
`);
  const configurationSource = readFileSync(join(commercial, 'CommercialConfiguration.ets'), 'utf8')
    .replaceAll("'@kit.AbilityKit'", "'./Ability.ts'")
    .replaceAll("'@ohos.util'", "'./Util.ts'")
    .replaceAll("'./CommercialGrantVerifier'", "'./Grant.ts'");
  writeFileSync(join(work, 'CommercialConfiguration.ts'), configurationSource);
  const bindingSource = readFileSync(join(commercial, 'CommercialEmailSessionBinding.ets'), 'utf8')
    .replaceAll("'@ohos.util'", "'./Util.ts'");
  writeFileSync(join(work, 'CommercialEmailSessionBinding.ts'), bindingSource);
  writeFileSync(join(work, 'Controller.ts'), `
export class CommercialActivationController {
  onAccountSession = null;
  emailCalls = [];
  commercialCalls = [];
  cancelled = 0;
  locked = true;
  configureEmailActivation(transport, factory) {
    if (this.onAccountSession === null) throw new Error('account callback not installed');
    this.emailCalls.push({ transport, factory }); this.locked = false;
  }
  configureCommercial(...args) { this.commercialCalls.push(args); }
  activationAvailable() { return this.emailCalls.length === 1; }
  cancelActivation() { this.cancelled += 1; this.locked = true; }
}
`);
  writeFileSync(join(work, 'EmailTransport.ts'), `
export class HarmonyCommercialEmailActivationTransport {
  constructor(codeEndpoint, sessionEndpoint) {
    this.codeEndpoint = codeEndpoint; this.sessionEndpoint = sessionEndpoint;
  }
}
`);
  writeFileSync(join(work, 'Email.ts'), `
export class AuthenticatedCommercialAccountSession {
  constructor(applicationUserName, sessionToken, expiresAtUnixSeconds) {
    this.applicationUserName = applicationUserName; this.sessionToken = sessionToken;
    this.expiresAtUnixSeconds = expiresAtUnixSeconds;
  }
}
`);
  writeFileSync(join(work, 'Store.ts'), 'export interface HarmonyCommercialAccountSession {}\n');
  const compositionSource = readFileSync(join(commercial, 'CommercialProductComposition.ets'), 'utf8')
    .replaceAll("'@kit.AbilityKit'", "'./Ability.ts'")
    .replaceAll("'./CommercialActivationController'", "'./Controller.ts'")
    .replaceAll("'./CommercialConfiguration'", "'./CommercialConfiguration.ts'")
    .replaceAll("'./CommercialEmailActivationTransport'", "'./EmailTransport.ts'")
    .replaceAll("'./CommercialEmailActivation'", "'./Email.ts'")
    .replaceAll("'./CommercialEmailSessionBinding'", "'./CommercialEmailSessionBinding.ts'")
    .replaceAll("'./CommercialStoreReferenceTransport'", "'./Store.ts'");
  writeFileSync(join(work, 'CommercialProductComposition.ts'), compositionSource);

  const configApi = await import(join(work, 'CommercialConfiguration.ts'));
  const bindingApi = await import(join(work, 'CommercialEmailSessionBinding.ts'));
  const compositionApi = await import(join(work, 'CommercialProductComposition.ts'));
  const controllerApi = await import(join(work, 'Controller.ts'));

  const publicKey = Buffer.alloc(65, 7); publicKey[0] = 4;
  const production = {
    contract: 'superconnect.harmony-commercial-license-config.v1',
    environment: 'PRODUCTION',
    serviceOrigin: 'https://license.superconnect.cn',
    issuer: 'https://issuer.superconnect.cn',
    audience: 'com.superconnect.harmony',
    verificationKeys: [{ keyId: 'prod-1', publicKeySEC1Base64URL: publicKey.toString('base64url') }],
  };
  const context = { resourceManager: { getRawFileContentSync: (name) => {
    assert.equal(name, 'superconnect-commercial-config.json'); return bytes(JSON.stringify(production));
  } } };
  const controller = new controllerApi.CommercialActivationController();
  assert.equal(compositionApi.HarmonyCommercialProductComposition.configure(context, controller), true);
  assert.equal(controller.emailCalls.length, 1);
  assert.equal(controller.emailCalls[0].transport.codeEndpoint,
    'https://license.superconnect.cn/v1/account/email/code');
  assert.equal(controller.emailCalls[0].transport.sessionEndpoint,
    'https://license.superconnect.cn/v1/account/email/session');

  const issued = 2_000_000_000;
  const expires = issued + 900;
  const subject = 'email_' + 'A'.repeat(43);
  const payload = JSON.stringify({ contract: 'SC-EMAIL-ACTIVATION-v1', subject,
    issuedAtUnixSeconds: issued, expiresAtUnixSeconds: expires,
    nonceBase64URL: Buffer.alloc(16, 2).toString('base64url') });
  const token = `emailv1.${encode(payload)}.${Buffer.alloc(32, 3).toString('base64url')}`;
  assert.equal(bindingApi.CommercialEmailSessionBinding.applicationUserName(token, expires), subject);
  const account = controller.emailCalls[0].factory(token, expires);
  assert.equal(account.applicationUserName, subject);
  controller.onAccountSession(account);
  assert.equal(controller.commercialCalls.length, 1);
  assert.equal(controller.commercialCalls[0][1], 'https://license.superconnect.cn/v1/store/verify');
  assert.equal(controller.commercialCalls[0][2], 'https://license.superconnect.cn/v1/grants/refresh');
  assert.equal(controller.commercialCalls[0][3], account);
  assert.equal(controller.commercialCalls[0][5], 'https://license.superconnect.cn/v1/account/delete');

  const checkedDefault = readFileSync(join(main, 'resources', 'rawfile',
    'superconnect-commercial-config.json'), 'utf8');
  const checkedValue = JSON.parse(checkedDefault);
  assert.deepEqual(checkedValue, {
    contract: 'superconnect.harmony-commercial-license-config.v1',
    environment: 'PRODUCTION',
    serviceOrigin: 'https://license-superconnect.geminihe.org',
    issuer: 'https://license-superconnect.geminihe.org',
    audience: 'com.superconnect.harmony',
    verificationKeys: [{
      keyId: 'license-key-v1',
      publicKeySEC1Base64URL:
        'BKi7lXkWEqjWnqhkkN4b8xmrTOXIEgbjlNcClcghnvd2AXPj7HWak8e2BLavCtncqd0-EAPoDQJUxrpxxnCpGWY',
    }],
  });
  assert.equal(configApi.HarmonyCommercialConfiguration.parse(checkedDefault).productionReady(), true);
  const checkedController = new controllerApi.CommercialActivationController();
  const checkedContext = { resourceManager: { getRawFileContentSync: () => bytes(checkedDefault) } };
  assert.equal(compositionApi.HarmonyCommercialProductComposition.configure(
    checkedContext, checkedController), true);
  assert.equal(checkedController.emailCalls[0].transport.codeEndpoint,
    'https://license-superconnect.geminihe.org/v1/account/email/code');
  assert.equal(checkedController.emailCalls[0].transport.sessionEndpoint,
    'https://license-superconnect.geminihe.org/v1/account/email/session');

  const unconfigured = JSON.stringify({
    contract: 'superconnect.harmony-commercial-license-config.v1',
    environment: 'UNCONFIGURED',
    serviceOrigin: '',
    issuer: '',
    audience: 'com.superconnect.harmony',
    verificationKeys: [],
  });
  assert.equal(configApi.HarmonyCommercialConfiguration.parse(unconfigured).productionReady(), false);
  const unconfiguredController = new controllerApi.CommercialActivationController();
  const unconfiguredContext = { resourceManager: { getRawFileContentSync: () => bytes(unconfigured) } };
  assert.equal(compositionApi.HarmonyCommercialProductComposition.configure(
    unconfiguredContext, unconfiguredController), false);
  assert.equal(unconfiguredController.locked, true);
  assert.equal(unconfiguredController.emailCalls.length, 0);

  for (const invalid of [
    { ...production, audience: 'com.superconnect.other' },
    { ...production, serviceOrigin: 'http://license.superconnect.cn' },
    { ...production, verificationKeys: [] },
    { ...production, unexpected: true },
  ]) {
    assert.throws(() => configApi.HarmonyCommercialConfiguration.parse(JSON.stringify(invalid)));
  }
  const wrongController = new controllerApi.CommercialActivationController();
  assert.equal(compositionApi.HarmonyCommercialProductComposition.configure({
    resourceManager: { getRawFileContentSync: () => bytes(JSON.stringify({
      ...production, audience: 'com.superconnect.other',
    })) },
  }, wrongController), false);
  assert.equal(wrongController.locked, true);
  assert.equal(wrongController.emailCalls.length, 0);
  const missingController = new controllerApi.CommercialActivationController();
  assert.equal(compositionApi.HarmonyCommercialProductComposition.configure({
    resourceManager: { getRawFileContentSync: () => { throw new Error('missing'); } },
  }, missingController), false);
  assert.equal(missingController.locked, true);
  const rawEmailPayload = JSON.stringify({ contract: 'SC-EMAIL-ACTIVATION-v1',
    subject: 'person@domain.example', issuedAtUnixSeconds: issued,
    expiresAtUnixSeconds: expires, nonceBase64URL: Buffer.alloc(16, 2).toString('base64url') });
  assert.equal(controller.emailCalls[0].factory(
    `emailv1.${encode(rawEmailPayload)}.${Buffer.alloc(32, 3).toString('base64url')}`, expires), null);
  assert.throws(() => bindingApi.CommercialEmailSessionBinding.applicationUserName(
    `emailv1.${encode(payload)}.${Buffer.alloc(31, 3).toString('base64url')}`, expires));

  const index = readFileSync(join(main, 'ets', 'pages', 'Index.ets'), 'utf8');
  assert.match(index, /HarmonyCommercialProductComposition\.configure\(ctx, this\.commercialActivation\)/);
  process.stdout.write('Harmony production commercial composition fixture passed\n');
} finally {
  rmSync(work, { recursive: true, force: true });
}
