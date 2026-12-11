#!/usr/bin/env node
import { copyFileSync, mkdtempSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));
const root = join(here, '..', '..');
const temp = mkdtempSync(join(tmpdir(), 'sc-exact-byte-view-'));
copyFileSync(
  join(root, 'harmony', 'entry', 'src', 'main', 'ets', 'transport', 'ExactByteView.ets'),
  join(temp, 'ExactByteView.ts'),
);
const { exactArrayBuffer } = await import(join(temp, 'ExactByteView.ts'));

const bytes = (buffer) => Array.from(new Uint8Array(buffer));
const assert = (condition, message) => {
  if (!condition) throw new Error(message);
};

const whole = new Uint8Array([1, 2, 3, 4]);
assert(exactArrayBuffer(whole) === whole.buffer, 'whole view should reuse its exact buffer');

const backing = new Uint8Array([9, 10, 11, 12, 13, 14]);
const middle = backing.subarray(2, 5);
const middleBuffer = exactArrayBuffer(middle);
assert(middleBuffer.byteLength === 3, 'subarray send must have the view length only');
assert(JSON.stringify(bytes(middleBuffer)) === JSON.stringify([11, 12, 13]),
  'subarray send leaked prefix/suffix bytes');
backing[2] = 99;
assert(JSON.stringify(bytes(middleBuffer)) === JSON.stringify([11, 12, 13]),
  'copied subarray must not mutate after admission');

const prefix = backing.subarray(0, 2);
const prefixBuffer = exactArrayBuffer(prefix);
assert(prefixBuffer.byteLength === 2, 'short offset-zero view must not send the whole backing buffer');
assert(JSON.stringify(bytes(prefixBuffer)) === JSON.stringify([9, 10]),
  'short offset-zero view leaked suffix bytes');

const empty = backing.subarray(3, 3);
assert(exactArrayBuffer(empty).byteLength === 0, 'empty view must remain empty');

console.log('Harmony exact byte-view boundary: 4 fixtures passed');
