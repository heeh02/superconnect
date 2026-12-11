#!/usr/bin/env node
import { mkdtempSync, readFileSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));
const root = join(here, '..', '..');
const sourceDir = join(
  root, 'harmony', 'entry', 'src', 'main', 'ets', 'services', 'connection',
);
const temp = mkdtempSync(join(tmpdir(), 'sc-admission-timer-arkts-'));
writeFileSync(join(temp, 'AdmissionContract.ts'),
  readFileSync(join(sourceDir, 'AdmissionContract.ets'), 'utf8'));
writeFileSync(join(temp, 'AdmissionTimerDriver.ts'),
  readFileSync(join(sourceDir, 'AdmissionTimerDriver.ets'), 'utf8')
    .replaceAll("from './AdmissionContract'", "from './AdmissionContract.ts'"));

let nextHandle = 1;
const callbacks = new Map();
const cleared = [];
globalThis.setTimeout = (callback) => {
  const handle = nextHandle++;
  callbacks.set(handle, callback);
  return handle;
};
globalThis.clearTimeout = (handle) => { cleared.push(handle); };

const contract = await import(join(temp, 'AdmissionContract.ts'));
const timerModule = await import(join(temp, 'AdmissionTimerDriver.ts'));
const fired = [];
const driver = new timerModule.AdmissionTimerDriver((owner, low, high) => {
  fired.push([owner, low, high]);
});
const action = (kind, tokenLow, timerKind = contract.AdmissionTimerKind.None) => ({
  kind, id: 7, tokenLow, tokenHigh: 3, timerKind,
  timeoutMs: kind === contract.AdmissionActionKind.ArmTimer ? 10000 : 0,
});

driver.execute(action(contract.AdmissionActionKind.ArmTimer, 11,
  contract.AdmissionTimerKind.Authentication));
const staleCallback = callbacks.get(1);
driver.execute(action(contract.AdmissionActionKind.CancelTimer, 11));
driver.execute(action(contract.AdmissionActionKind.ArmTimer, 12,
  contract.AdmissionTimerKind.Pairing));
staleCallback();
if (fired.length !== 0) throw new Error('replaced timer callback was not stale');
driver.execute(action(contract.AdmissionActionKind.CancelTimer, 99));
callbacks.get(2)();
if (JSON.stringify(fired) !== JSON.stringify([[7, 12, 3]]) ||
    JSON.stringify(cleared) !== JSON.stringify([1])) {
  throw new Error(`exact timer token regression: fired=${JSON.stringify(fired)} cleared=${cleared}`);
}
driver.dispose();
console.log('Harmony admission timer driver: exact token replacement passed');
