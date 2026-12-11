import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';
const root = new URL('../main/ets/', import.meta.url);
const home = readFileSync(new URL('ui/ProductHome.ets', root), 'utf8');
assert.doesNotMatch(home, /在线更新将在后续批次接入 AppGallery/, 'settings still has no native update consumer');
console.log('PASS settings has a native update consumer');
const source = readFileSync(new URL('ui/AppGalleryUpdatePanel.ets', root), 'utf8');
function method(name) {
  const start = source.indexOf('  private async ' + name + '(');
  return source.slice(start, source.indexOf('\n  }', start) + 4).replace('private ', '');
}
function fixtureJavaScript(source) {
  return source.replace(/:\s*Promise<void>(?=\s*\{)/g, '');
}
let checkResult = {updateAvailable: 1, versionName: '1.1'};
let fail = false, dialogs = 0, currentVersion = 1000004;
const api = {
  UpdateAvailableCode: {LATER_VERSION_EXIST: 1, LATER_VERSION_NOT_EXIST: 0},
  ShowUpdateResultCode: {SHOW_DIALOG_SUCCESS: 0},
  async checkAppUpdate() { if (fail) throw Error('network'); return checkResult; },
  async showUpdateDialog() { dialogs++; return 0; },
};
const context = {updateManager: api, Date, uiAbilityHostContext: x => x,
  bundleManager: {BundleFlag: {GET_BUNDLE_INFO_DEFAULT: 0}, async getBundleInfoForSelf() {
    return {versionCode: currentVersion, versionName: '1.0'};
  }}};
vm.runInNewContext(fixtureJavaScript(`class Panel {
  alive = true; busy = false; available = false; sessionActive = false; versionCode = 0; dialogVersionCode = 0;
  status = '尚未检查更新'; getUIContext() { return {getHostContext: () => ({})}; }
  ${method('readVersion')} ${method('check')} ${method('showDialog')}
} globalThis.panel = new Panel();`), context);
const p = context.panel;
await p.readVersion(); await p.check();
assert.equal(p.available, true); assert.equal(dialogs, 0, 'check must not open installation UI');
p.sessionActive = true; await p.showDialog(); assert.equal(dialogs, 0);
assert.match(p.status, /投屏结束后/);
p.sessionActive = false; await p.showDialog(); assert.equal(dialogs, 1);
assert.doesNotMatch(p.status, /^已更新/);
await p.readVersion(); assert.match(p.status, /未变化/);
await p.showDialog(); currentVersion++; await p.readVersion(); assert.match(p.status, /^已更新/);
checkResult = {updateAvailable: 0}; await p.check(); assert.equal(p.available, false);
fail = true; await p.check(); assert.match(p.status, /无法检查/); assert.equal(p.busy, false);
assert.doesNotMatch(source, /\.stop\(|\.dispose\(|https:\/\//);
assert.match(home, /sessionActive: this.listening \|\| this.receiving \|\| !sourceStateIsInactive/);
assert.match(readFileSync(new URL('entryability/EntryAbility.ets', root), 'utf8'), /onForeground.*pxUpdateForeground/);
console.log('PASS actual SDK consumer methods: check/result/error, active-session dialog gate, dialog is not success, returned version readback');
