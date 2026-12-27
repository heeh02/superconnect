import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { stripTypeScriptTypes } from 'node:module';
import vm from 'node:vm';

const read = path => readFileSync(new URL('../main/ets/' + path, import.meta.url), 'utf8');
const source = read('services/FullscreenNotification.ets')
  .replace(/^import .*$/gm, '')
  .replace('export class', 'class');
const runtime = stripTypeScriptTypes(source, { mode: 'transform' });
const calls = [];
let allow = null;
let published = null;
const context = {
  notificationManager: {
    ContentType: { NOTIFICATION_CONTENT_BASIC_TEXT: 1 },
    requestEnableNotification: () => { calls.push('permission'); return new Promise(r => { allow = r; }); },
    publish: () => { calls.push('publish'); return new Promise(r => { published = r; }); },
    cancel: () => { calls.push('cancel'); return Promise.resolve(); },
  },
  wantAgent: {
    OperationType: { START_ABILITY: 1 },
    WantAgentFlags: { UPDATE_PRESENT_FLAG: 1 },
    getWantAgent: async () => ({}),
  },
};
vm.runInNewContext(runtime + '\nglobalThis.owner = FullscreenNotification;', context);
const owner = context.owner;
const ability = { abilityInfo: { bundleName: 'com.superconnect.pad' } };
const turn = () => new Promise(resolve => setImmediate(resolve));
assert.deepEqual(calls, []);
owner.show(ability);
await turn();
assert.deepEqual(calls, ['permission']);
owner.cancel();
allow();
await turn();
assert.deepEqual(calls, ['permission', 'cancel'], 'late permission opened a retired notification');
owner.show(ability);
await turn();
assert.deepEqual(calls, ['permission', 'cancel', 'publish']);
owner.cancel();
await turn();
assert.equal(calls.at(-1), 'publish', 'cancel raced an in-flight publish');
published();
await turn();
assert.deepEqual(calls, ['permission', 'cancel', 'publish', 'cancel']);
console.log('PASS fullscreen permission and notification lifecycle remain bound to the displayed session');
