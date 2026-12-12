import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { stripTypeScriptTypes } from 'node:module';
import vm from 'node:vm';

const read = name => readFileSync(new URL('../main/ets/' + name, import.meta.url), 'utf8');
const driver = read('session/SessionHandshakeDriver.ets');
const wireless = read('services/wireless/WirelessService.ets');
const effects = read('session/SessionHandshakePlatformEffects.ets');
const verdict = read('session/SessionWireContract.ets').split('\n')[0].replace('export ', '');
const field = driver.match(/^  private readonly origin: .*$/m)[0];
function method(source, name) {
  const start = source.search(new RegExp('^  (?:private )?async ' + name + '\\(', 'm'));
  assert.notEqual(start, -1, name);
  return source.slice(start, source.indexOf('\n  }', start) + 4);
}
const code = [
  verdict, 'class Driver {', field, method(driver, 'initialize'), '}',
  'class Pairing {', method(wireless, 'decide'), '}',
  'Object.assign(globalThis, { Driver, Pairing, AuthVerdict })',
].join('\n');
let secret = null;
const ctx = {
  CoreSessionOrigin: { MutualAuthenticationRequired: 2, TrustedLocal: 1 },
  CoreSessionEventKind: { Start: 1 },
  CoreSecureConnectionRuntime: class {
    constructor(config) { this.config = config; }
    isAvailable() { return true; }
  },
  stablePeerId: () => 'local',
  SecretStore: { secret: async () => secret },
  consumeExistingSecret: value => value !== null,
  PAIR_TIMEOUT_MS: 75000, setTimeout: () => 1,
};
vm.runInNewContext(stripTypeScriptTypes(code, {mode: 'transform'}), ctx);
for (const wired of [true, false]) {
  const state = Object.assign(new ctx.Driver(), {
    authGate: null, clientLocalhost: wired, runtime: null, ownerId: 3,
    apply: async ({kind}) => assert.equal(kind, 1),
  });
  await assert.rejects(state.initialize(), /authentication provider/);
  assert.equal(state.runtime, null);
  state.authGate = {};
  await state.initialize();
  assert.equal(state.runtime.config.origin, 2);
}
assert.doesNotMatch(driver, /legacy-local-|CoreSessionOrigin\.TrustedLocal/);
assert.match(effects, /CommitCapabilities:\s+if \(!this\.host\.runtime\(\)\.snapshot\(\)\.recordsActive\)/);
const prompts = [];
const idle = {isBusy: () => false, revision: () => 1};
const policy = Object.assign(new ctx.Pairing(), {
  pairing: { available: () => true, isTrusted: () => true, cleanupRequired: () => false },
  sessionDenied: [], enabledFlag: false, revocations: idle,
  enrollment: {...idle, beginPrompt: () => ({ promptId: 9, approve: Promise.resolve(false) })},
  onPairingRequest: (...args) => prompts.push(args),
});
const ask = (id, wired) => policy.decide(id, 'Test', wired, 1, '');
const {Refuse, Enroll, Steady} = ctx.AuthVerdict;
assert.equal((await ask('new', false)).verdict, Refuse);
assert.equal((await ask('', true)).verdict, Refuse);
assert.equal(prompts.length, 0);
const candidate = await ask('new', true);
assert.equal(candidate.verdict, Enroll);
assert.equal(await candidate.approve, false);
assert.deepEqual(prompts, [['new', 'Test', 9]]);
secret = new Uint8Array(32).fill(1);
assert.equal((await ask('known', true)).verdict, Steady);
policy.enabledFlag = true;
const pending = ask('known', false);
policy.enabledFlag = false;
assert.equal((await pending).verdict, Refuse);
assert.ok(secret.every(byte => byte === 0));
console.log('PASS TCP authentication, wired enrollment, anonymous refusal and LAN shutdown');
