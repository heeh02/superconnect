import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import vm from 'node:vm';
const root = new URL('../main/', import.meta.url);
const read = p => readFileSync(new URL(p, root), 'utf8');
function fixtureJavaScript(source) {
  const types = [
    'void', 'string', 'resourceManager\\.ResourceManager(?:\\s*\\|\\s*null)?',
  ].join('|');
  return source
    .replace(/^import type .*;\n/m, '')
    .replace(new RegExp(`:\\s*(?:${types})(?=\\s*[,)=;{])`, 'g'), '');
}
const keys = [...read('ets/ui/ReceiverDisplayModeContract.generated.ets').matchAll(/static readonly \w+: string = '(\w+)';/g)].map(m => m[1]);
const context = {};
vm.runInNewContext(fixtureJavaScript(read('ets/ui/ExperienceCopy.ets').replaceAll('export ', '') +
  '\nglobalThis.lookup = experienceText; globalThis.bind = bindExperienceResources;'), context);
for (const locale of ['base','en_US']) {
  const values = new Map(JSON.parse(read('resources/' + locale + '/element/string.json')).string.map(v => [v.name,v.value]));
  context.bind({getStringByNameSync: key => values.get(key)});
  for (const key of keys) { assert.ok(context.lookup(key)); assert.notEqual(context.lookup(key), key); }
}
for (const file of ['ProductHome','SourceSharePanel','WindowedView','RestoreHandle']) {
  const source = read('ets/ui/' + file + '.ets');
  assert.match(source, /experienceText\(Copy\./, file + ' must resolve shared keys');
  assert.match(source, /Theme.controlMinHeight/, file + ' must use shared height');
}
assert.match(read('ets/presentation/ReceiverPresentationCopy.ets'), /experienceText\(snapshot.control === ControlOwnership.Remote \? Copy.active : Copy.viewOnly\)/);
assert.match(read('ets/ui/SourceSharePanel.ets'), /experienceText\(Copy.invalidAddress\)/);
assert.match(read('ets/ui/RestoreHandle.ets'), /accessibilityText\(experienceText\(Copy.restoreControls\)\)/);
console.log('PASS shared keys resolve through native zh/en resources and real controls consume keys/height');
