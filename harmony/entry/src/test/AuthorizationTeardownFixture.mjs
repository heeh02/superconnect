import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

const root = new URL('../main/ets/', import.meta.url);
const read = name => readFileSync(new URL(name, root), 'utf8');
function method(source, name) {
  const match = source.match(new RegExp('^  (?:private )?(?:async )?' + name + '\\(', 'm'));
  assert.ok(match, name);
  const end = source.indexOf('\n  }', match.index);
  return source.slice(match.index, end + 4).replace('private ', '');
}
function fixtureJavaScript(source) {
  const types = [
    'void', 'boolean', 'number', 'string', 'Object',
    'common\\.UIAbilityContext\\s*\\|\\s*undefined', 'ConnectionManager',
    'ReceiverPresentationSnapshot', 'ReceiverProgressSnapshot', 'StreamInfo',
    'Promise<void>', 'CommercialLicenseExchange(?:\\s*\\|\\s*null)?',
    'CommercialAccessSnapshot', 'HarmonyVerifiedCommercialGrant',
  ].join('|');
  return source
    .replace(new RegExp(`:\\s*(?:${types})(?=\\s*[,)=;{])`, 'g'), '')
    .replace(/\s+as\s+boolean/g, '');
}
function deferred() { let resolve; const promise = new Promise(r => { resolve = r; }); return {promise, resolve}; }
const sourceStop = deferred();
const managerStop = deferred();
const refresh = deferred();
let instances = 0;
const context = {
  sourceStop, refresh, console, Date,
  uiAbilityHostContext: x => x,
  preferences: { getPreferencesSync: () => ({}) },
  WindowController: class { start() {} }, KeyboardHandler: class {}, InputRouter: class {},
  CommercialAccessStage: {EnrollingDevice: 1, RefreshingGrant: 2, Authorized: 3},
  allDeviceAuthorized: () => true,
  createResources() {
    const id = ++instances;
    return { sourceState: 'started', source: {stop: () => id === 1 ? sourceStop.promise : Promise.resolve()},
      manager: {stopped: false, async stop() {
        this.stopped = true;
        if (id === 1) await managerStop.promise;
      }, sender() {}},
      wireless: {disposed: false, dispose() { this.disposed = true; }, enabled: () => false,
        wifiIpv4: () => '', currentPort: () => 0} };
  },
};
const index = read('pages/Index.ets');
const env = read('app/AppEnvironment.ets');
const engine = read('services/connection/ConnectionEngine.ets');
const manager = read('services/ConnectionManager.ets');
const receiver = read('services/connection/role/ReceiverConnection.ets');
const gate = read('commercial/CommercialAccessGate.ets');
assert.match(engine, /stop\(\): Promise<void>/);
assert.match(manager, /async stop\(\): Promise<void>[\s\S]*await this\.engine\.stop\(\)/);
assert.match(receiver, /async stop\(\): Promise<void>[\s\S]*await t\.stop\(\)/);
assert.match(env, /await this\.manager\.stop\(\)/);
const code = `
class AppEnvironment {
  static current = null;
  constructor() { Object.assign(this, createResources()); AppEnvironment.current = this; }
  ${method(env, 'dispose')}
}
class Page {
  commercialAuthorized = true; receiverStarted = true; receiverTeardown = null;
  env = new AppEnvironment(); manager = this.env.manager;
  getUIContext() { return {getHostContext: () => ({})}; }
  appendLog() {}
  ${method(index, 'startReceiverIfAuthorized')}
  ${method(index, 'stopReceiver')}
}
class Gate {
  current = {accountAuthenticated: true, canCast: true}; refreshId = 0; refreshInFlight = false;
  exchange = {enroll: async () => {}, refresh: () => refresh.promise};
  nextRefreshId() { return ++this.refreshId; }
  copyCurrent() { return {...this.current}; }
  publish(snapshot) {
    this.current = snapshot; page.commercialAuthorized = snapshot.canCast;
    if (snapshot.canCast) page.startReceiverIfAuthorized();
    else if (page.receiverStarted) page.stopReceiver();
  }
  ${method(gate, 'restoreAccountGrant')}
  ${method(gate, 'beginSignedGrantRefresh')}
  ${method(gate, 'performRefresh')}
}
globalThis.page = new Page(); globalThis.old = page.env;
globalThis.gate = new Gate(); globalThis.Environment = AppEnvironment;
`;
vm.runInNewContext(fixtureJavaScript(code), context);
context.gate.restoreAccountGrant();
await Promise.resolve();
context.refresh.resolve({grant: 2});
await new Promise(resolve => setImmediate(resolve));
assert.equal(context.page.commercialAuthorized, true, 'actual restore pipeline must publish true before stop settles');
assert.equal(context.Environment.current, null, 'disposing current must detach synchronously');
assert.equal(context.page.env, null, 'restore must not bind a disposing owner');
assert.equal(instances, 1, 'no replacement owner before source stop settles');
sourceStop.resolve();
await new Promise(resolve => setImmediate(resolve));
assert.equal(context.old.manager.stopped, true);
assert.equal(context.old.wireless.disposed, false, 'wireless owner must outlive pending listener close');
assert.equal(context.page.env, null);
assert.equal(instances, 1, 'no replacement owner before receiver transport stop settles');
managerStop.resolve();
await new Promise(resolve => setImmediate(resolve));
assert.equal(context.old.wireless.disposed, true);
assert.notEqual(context.page.env, context.old);
assert.equal(context.page.manager.stopped, false);
assert.equal(context.page.env.wireless.disposed, false);
assert.equal(context.page.receiverStarted, true);
assert.equal(instances, 2, 'exactly one fresh owner bound after teardown');
console.log('PASS actual restore false→true during pending Source stop: synchronous detach, serial teardown, one fresh binding');
