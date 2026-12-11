#!/usr/bin/env node
import assert from 'node:assert/strict';
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));
const main = join(here, '..', 'main');
const commercial = join(main, 'ets', 'commercial');
const work = mkdtempSync(join(tmpdir(), 'sc-harmony-source-grant-gate-'));
try {
  writeFileSync(join(work, 'Grant.ts'), `
export enum HarmonyCommercialRuntimeGrant { Supporter = 1, AllDevice = 2 }
`);
  const projection = readFileSync(join(commercial, 'CommercialSourceAccessProjection.ets'), 'utf8')
    .replaceAll("'./CommercialGrantVerifier'", "'./Grant.ts'");
  writeFileSync(join(work, 'Projection.ts'), projection);
  const grant = await import(join(work, 'Grant.ts'));
  const api = await import(join(work, 'Projection.ts'));
  assert.equal(api.allDeviceAuthorized(grant.HarmonyCommercialRuntimeGrant.Supporter), false);
  assert.equal(api.allDeviceAuthorized(null), false);
  assert.equal(api.allDeviceAuthorized(grant.HarmonyCommercialRuntimeGrant.AllDevice), true);

  const gate = readFileSync(join(commercial, 'CommercialAccessGate.ets'), 'utf8');
  const state = readFileSync(join(commercial, 'CommercialAccessState.ets'), 'utf8');
  const index = readFileSync(join(main, 'ets', 'pages', 'Index.ets'), 'utf8');
  const panel = readFileSync(join(main, 'ets', 'ui', 'SourceSharePanel.ets'), 'utf8');
  const home = readFileSync(join(main, 'ets', 'ui', 'ProductHome.ets'), 'utf8');
  assert.match(gate, /allDeviceAuthorized\(verified\.grant\)/);
  assert.match(state, /allDeviceAuthorized: boolean/);
  assert.match(home, /this\.allDeviceAuthorized && this\.environment !== null/);
  assert.match(index, /allDeviceAuthorized: this\.commercialAllDeviceAuthorized/);
  assert.match(panel, /this\.environment\?\.source \?\? null/);
  assert.match(panel, /if \(!this\.allDeviceAuthorized\) \{ return; \}/);
  assert.match(panel, /enabled\(this\.owner !== null\)/);
  process.stdout.write('PASS: Harmony Source hidden for Supporter and enabled only for verified AllDevice grant\n');
} finally {
  rmSync(work, { recursive: true, force: true });
}
