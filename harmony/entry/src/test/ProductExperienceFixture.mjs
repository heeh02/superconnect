import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';
import { stripTypeScriptTypes } from 'node:module';
const root = new URL('../main/ets/', import.meta.url);
const read = p => readFileSync(new URL(p, root), 'utf8');
let failures = 0;
function check(name, run) { try { run(); console.log('PASS', name); } catch (e) { failures++; console.error('RED', name, e.message); } }
check('empty endpoint reports field error without starting capture', () => {
  const source = read('ui/SourceSharePanel.ets');
  const body = source.split('private start(): void {')[1].split('\n  private stop')[0].replace(/\n  }\s*$/, '');
  const js = body.replace(
    /: (number|boolean|Object|void|SourceConnectionOwner \| null|SourceCaptureSize|display\.Display)/g, '');
  const state = { address: '', portText: '8888', owner: {}, addressError: '', portError: '', validateEndpoint() { this.addressError = '请输入有效的设备地址'; return false; } };
  vm.runInNewContext('(function(){' + js + '})', { focusControl: {requestFocus() {} } }).call(state);
  assert.ok(state.addressError.length > 0, 'empty address silently returned');
});
check('Back navigation does not stop source on view disappearance', () => {
  const body = read('ui/SourceSharePanel.ets').split('aboutToDisappear(): void {')[1]?.split('\n  }')[0] ?? '';
  assert.doesNotMatch(body, /owner\?\.stop\(/);
});
check('production endpoint validator rejects malformed input and preserves fields', () => {
  const source = read('ui/SourceSharePanel.ets');
  const body = source.split('private validateEndpoint(): boolean {')[1]?.split('\n  }')[0];
  assert.ok(body, 'missing native field validation');
  const validate = vm.runInNewContext('(function(){' + body.replace(/: (boolean|number|string)/g, '') + '})',
    { experienceText: key => key, Copy: {invalidAddress: 'address error', invalidPort: 'port error'} });
  for (const [address, portText, expected] of [['', '8888', false], ['192。168。1。2', '8888', false],
    ['999.1.1.1', '8888', false], ['192.168.1.2', '0', false], ['192.168.1.2', '65536', false],
    ['192.168.1.2', 'abc', false], ['192.168.1.2', '8888', true]]) {
    const state = {address, portText, addressError: '', portError: '', environment: null};
    assert.equal(validate.call(state), expected);
    assert.equal(state.address, address); assert.equal(state.portText, portText);
  }
});
check('source capture geometry preserves phone and tablet orientation', () => {
  const source = read('ui/SourceSharePanel.ets');
  assert.match(source, /display\.getDefaultDisplaySync\(\)/);
  assert.match(source, /owner\.start\(this\.address, port, size\.width, size\.height\)/);
  assert.doesNotMatch(source, /owner\.start\(this\.address, port, 1920, 1080\)/);
  const match = source.match(
    /export function sourceCaptureSize\(screenWidth: number, screenHeight: number\): SourceCaptureSize \{[\s\S]*?\n\}/);
  assert.ok(match, 'missing source capture size helper');
  const code = match[0].replace('export ', '')
    .replace(/: (number|SourceCaptureSize)/g, '');
  const size = vm.runInNewContext(code + '; sourceCaptureSize');
  assert.equal(JSON.stringify(size(1320, 2856)), JSON.stringify({width: 886, height: 1920}));
  assert.equal(JSON.stringify(size(2880, 1920)), JSON.stringify({width: 1920, height: 1280}));
  assert.equal(JSON.stringify(size(0, Number.NaN)), JSON.stringify({width: 1920, height: 1080}));
});
check('returning to devices releases view input and preserves source owner', () => {
  const source = read('pages/Index.ets');
  const body = source.split('private navigate(page: string): void {')[1].split('\n  }')[0];
  const actions = [];
  const state = { displayMode: 0, inputDisabled: false, page: 'source',
    env: { source: { stop() { actions.push('stop'); } } },
    manager: { setCaptureEnabled(value) { actions.push(value); } } };
  vm.runInNewContext('(function(page){' + body + '})', {DisplayMode: {Fullscreen: 1}}).call(state, 'devices');
  assert.equal(state.page, 'devices'); assert.equal(state.inputDisabled, true);
  assert.deepEqual(actions, [false]);
});
check('receiver session end disables input UI and releases native capture', () => {
  const source = read('pages/Index.ets');
  const terminal = source.match(/if \(snapshot\.generation === 0\) \{[\s\S]*?\n      \}/);
  assert.ok(terminal, 'missing terminal presentation input reset');
  const actions = [];
  const state = { inputDisabled: false,
    manager: { setCaptureEnabled(value, reason) { actions.push([value, reason]); } },
    kbd: { reset() { actions.push('kbd-reset'); } } };
  vm.runInNewContext('(function(snapshot){' + terminal[0] + '})', {})
    .call(state, { generation: 0 });
  assert.equal(state.inputDisabled, true);
  assert.deepEqual(actions, [[false, 'session_closed'], 'kbd-reset']);
});
check('restore affordance has name, focus and 48vp target', () => {
  const source = read('ui/RestoreHandle.ets');
  assert.match(source, /accessibilityText\(experienceText\(Copy.restoreControls\)\)/);
  assert.match(source, /focusable\(true\)/);
  assert.match(source, /width\(Theme.controlMinHeight\)\.height\(Theme.controlMinHeight\)/);
  assert.match(source, /KEYCODE_ENTER/); assert.match(source, /KEYCODE_SPACE/);
});
check('streaming headline does not claim control without Remote ownership', () => {
  const source = read('presentation/ReceiverPresentationCopy.ets');
  const part = source.split('case ReceiverPhase.Streaming:')[1].split('break;')[0];
  assert.match(part, /snapshot.control === ControlOwnership.Remote/);
  assert.doesNotMatch(part, /headline = '投屏与输入协作进行中'/);
});
// Execute the production methods with isolated session and platform stand-ins.
function owner(file, names, globals = {}) {
  const text = read(file);
  const methods = names.map(name => {
    const offset = text.search(new RegExp('^  (?:private )?' + name + '\\(', 'm'));
    assert.notEqual(offset, -1, name);
    const end = text.indexOf('\n  }', offset);
    return text.slice(offset, end + 4);
  });
  const code = 'class Owner {\n' + methods.join('\n') + '\n}\nnew Owner()';
  return vm.runInNewContext(stripTypeScriptTypes(code, {mode:'transform'}), globals);
}
check('only an authenticated ready remote-control owner can send touch or IME', () => {
  const writes = [], resets = [];
  let remote = true, records = true, ready = true;
  const handshake = Object.assign(owner('session/SessionHandshakeDriver.ets', ['canReturnInput']), {
    disposed: false, failed: false, isReady: () => ready, hasAuthenticatedRecords: () => records,
    capability: {canReturnInput: () => remote},
  });
  const session = Object.assign(owner('session/Session.ets',
    ['canReturnInput', 'sendPreparedFrame', 'sendControlBytes'], {Channel:{CONTROL: 1}}), {
    handshake, disposed: false,
    outbound: {
      sendPrepared(bytes) { writes.push(bytes[0]); return true; },
      sendOrdinary(channel, flags, payload) { resets.push(payload); return true; },
    },
  });
  const socket = Object.assign(owner('transport/TcpClientSocketOwner.ets',
    ['canReturnInput', 'sendFrame']), { currentOwnerId: 7, readyOwnerId: 5, currentSession: session, log() {} });
  const input = () => { for (const channel of [2, 1]) socket.sendFrame(Uint8Array.of(channel)); };
  input();
  assert.equal(socket.canReturnInput(), false);
  socket.readyOwnerId = 7;
  ready = false; input();
  ready = true; remote = false; input();
  remote = true; records = false; input();
  records = true; handshake.failed = true; input();
  handshake.failed = false; handshake.disposed = true; input();
  handshake.disposed = false; session.disposed = true; input();
  assert.deepEqual(writes, []);
  session.disposed = false;
  handshake.hasAuthenticatedRecords = () => { throw new Error('invalid native state'); };
  input();
  assert.deepEqual(writes, []);
  handshake.hasAuthenticatedRecords = () => true;
  assert.equal(socket.canReturnInput(), true);
  input();
  assert.deepEqual(writes, [2, 1]);
  remote = false;
  session.sendControlBytes('reset');
  assert.deepEqual(resets, ['reset'], 'revoking control does not block reset');
});
check('view-only cannot arm the native input driver or hide the pointer', () => {
  let admitted = false;
  const actions = [];
  const receiver = Object.assign(owner('services/connection/role/ReceiverConnection.ets',
    ['canReturnInput', 'setInputCaptureEnabled']), {
    transport: {canReturnInput: () => admitted},
    inputOwnership: {isAvailable: () => true, setCaptureEnabled: enabled => actions.push(enabled)},
  });
  const manager = Object.assign(owner('services/ConnectionManager.ets', ['setCaptureEnabled'],
    {pointer:{setPointerVisibleSync: visible => actions.push(visible)}}), {
    engine: receiver, canReturnInput: () => receiver.canReturnInput(), senderImpl: {flushAndReset() {}},
  });
  manager.setCaptureEnabled(true);
  admitted = true;
  manager.setCaptureEnabled(true);
  manager.setCaptureEnabled(false);
  assert.deepEqual(actions, [false,true, true,false, false,true]);
});
check('losing a session clears consent before a replacement peer can connect', () => {
  let arms = 0;
  const model = Object.assign(owner('input/ReceiverInputOwnershipDriver.ets',
    ['connectionLost', 'transportConnected'], {CoreInputOwnershipState: {Local: 0}}), {
    transportActive:true, captureRequested:true, state:0, generation:0,
    wire:{dropAndReset() {}}, begin() { arms++; },
  });
  model.connectionLost();
  model.transportConnected();
  assert.equal(model.captureRequested, false);
  assert.equal(arms, 0);
});
process.exitCode = failures ? 1 : 0;
