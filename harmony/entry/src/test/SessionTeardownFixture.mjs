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
    'Promise<void>',
  ].join('|');
  return source
    .replace(new RegExp(`:\\s*(?:${types})(?=\\s*[,)=;{])`, 'g'), '')
    .replace(/\s+as\s+boolean/g, '');
}
function deferred() { let resolve; const promise = new Promise(r => { resolve = r; }); return {promise, resolve}; }
const sourceStop = deferred();
const managerStop = deferred();
let instances = 0;
const context = {
  sourceStop, console, Date, DisplayMode: { Fullscreen: 1, Windowed: 0 },
  uiAbilityHostContext: x => x,
  preferences: { getPreferencesSync: () => ({}) },
  WindowController: class { start() {} }, KeyboardHandler: class { reset() { this.resetCalled = true; } }, InputRouter: class {},
  createResources() {
    const id = ++instances;
    return { sourceState: 'started', listening: false, source: {stop: () => id === 1 ? sourceStop.promise : Promise.resolve()},
      manager: {stopped: false, starts: 0, currentPresentation: () => ({ generation: 0 }),
        setCaptureEnabled(state) { this.input = state; }, start() { this.starts++; }, async stop() {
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
assert.match(engine, /stop\(\): Promise<void>/);
assert.match(manager, /async stop\(\): Promise<void>[\s\S]*await this\.engine\.stop\(\)/);
assert.match(receiver, /async stop\(\): Promise<void>[\s\S]*await t\.stop\(\)/);
assert.match(env, /await this\.manager\.stop\(\)/);
const code = `
class AppEnvironment {
  static current = null;
  constructor() { Object.assign(this, createResources()); AppEnvironment.current = this; }
  ${method(env, 'detachView')}
  ${method(env, 'dispose')}
}
class Page {
  listening = false; receiverTeardown = null; attached = true; windowCtl = null;
  env = new AppEnvironment(); manager = this.env.manager;
  getUIContext() { return {getHostContext: () => ({})}; }
  appendLog() {}
  ${method(index, 'prepareEnvironment')}
  ${method(index, 'stopReceiver')}
  ${method(index, 'aboutToDisappear')}
  ${method(index, 'beginReceiving')}
}
globalThis.page = new Page(); globalThis.old = page.env;
globalThis.Environment = AppEnvironment;
`;
vm.runInNewContext(fixtureJavaScript(code), context);
const stopping = context.page.stopReceiver();
assert.equal(stopping, context.page.stopReceiver());
context.page.beginReceiving();
assert.equal(context.page.listening, false);
context.page.prepareEnvironment();
assert.equal(context.Environment.current, null, 'disposing current must detach synchronously');
assert.equal(context.page.env, null, 'start must not bind a disposing owner');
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
await stopping;
assert.equal(instances, 2, 'exactly one fresh owner after teardown');
assert.equal(context.page.manager.starts, 0, 'binding resources never starts a listener');
context.page.beginReceiving();
context.page.beginReceiving();
assert.equal(context.page.manager.starts, 1, 'start only after request, once');
assert.equal(context.page.listening, true);
const live = context.page.env;
assert.equal(live.listening, true);
context.page.aboutToDisappear();
assert.equal(live.onSourceChanged, null);
assert.equal(live.wireless.onPairingRequest, null);
assert.equal(live.manager.onStreamInfo, undefined);
assert.equal(live.manager.input, false);
assert.equal(live.manager.stopped, false, 'view disappearance stopped a user-owned session');
context.page.prepareEnvironment();
assert.equal(context.page.env, null, 'a detached view rebound application resources');
context.page.attached = true;
context.page.prepareEnvironment();
assert.equal(context.page.env, live);
assert.equal(context.page.listening, true);
const lateStop = context.page.stopReceiver();
context.page.aboutToDisappear();
await lateStop;
assert.equal(context.page.env, null);
assert.equal(instances, 2, 'late stop opened a fresh owner for a disappeared page');
console.log('PASS session stop, synchronous detach, serial teardown, one explicit listener start');
