#!/usr/bin/env node
import assert from 'node:assert/strict';
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));
const main = join(here, '..', 'main', 'ets');
const work = mkdtempSync(join(tmpdir(), 'sc-harmony-ui-api18-'));

try {
  const hostSource = readFileSync(join(main, 'ui', 'UIAbilityHostContext.ets'), 'utf8');
  writeFileSync(join(work, 'UIAbilityHostContext.ts'), hostSource.replace(
    "import type { common } from '@kit.AbilityKit';", ''));
  const host = await import(join(work, 'UIAbilityHostContext.ts'));
  assert.equal(host.uiAbilityHostContext(undefined), undefined);
  assert.equal(host.uiAbilityHostContext({}), undefined);
  const ability = { abilityInfo: { bundleName: 'com.superconnect.pad' } };
  assert.equal(host.uiAbilityHostContext(ability), ability);

  const floating = readFileSync(join(main, 'components', 'FloatingBall.ets'), 'utf8');
  assert.match(floating, /this\.getUIContext\(\)\.animateTo\(\{ duration: 220, curve: Curve\.EaseOut \}, \(\): void => \{\s*this\.ballX = tx;\s*this\.ballY = ty;/);
  assert.doesNotMatch(floating, /(^|[^.A-Za-z0-9_])animateTo\(/m);

  const index = readFileSync(join(main, 'pages', 'Index.ets'), 'utf8');
  assert.match(index, /uiAbilityHostContext\(this\.getUIContext\(\)\.getHostContext\(\)\)/);
  assert.doesNotMatch(index, /\bgetContext\(/);
  const guard = index.indexOf('if (ctx === undefined)');
  const effects = index.indexOf('new WindowController(ctx');
  assert.ok(guard >= 0 && effects > guard);

  const undefinedGuard = hostSource.indexOf('if (context === undefined)');
  const checkedCast = hostSource.indexOf('context as common.UIAbilityContext');
  const runtimeCheck = hostSource.indexOf('abilityContext.abilityInfo === undefined');
  assert.ok(undefinedGuard >= 0 && checkedCast > undefinedGuard && runtimeCheck > checkedCast);

  const forgetStart = index.indexOf('private async forgetPeer(peerId: string): Promise<void>');
  const forgetEnd = index.indexOf('\n  }', forgetStart);
  const forget = index.slice(forgetStart, forgetEnd);
  assert.match(forget, /if \(!await wireless\.forgetPeer\(peerId\)\)/);
  assert.ok(forget.indexOf('await wireless.forgetPeer(peerId)') <
    forget.indexOf('this.pairedPeers = wireless.pairedPeers()'));
  assert.match(forget, /catch \(e\)/);

  const panel = readFileSync(join(main, 'ui', 'ControlPanel.ets'), 'utf8');
  const peersStart = panel.indexOf('ForEach(this.pairedPeers');
  const peersEnd = panel.indexOf("this.Section('触控板手势')", peersStart);
  const peers = panel.slice(peersStart, peersEnd);
  assert.match(peers, /if \(p\.cleanupRequired === true\) \{\s*Text\('配对未完成，请重试移除'\)/);
  assert.match(peers, /fontColor\(p\.cleanupRequired === true \? Theme\.busy : Theme\.primaryText\)/);
  assert.match(peers, /Button\('移除'\)[\s\S]*onForgetPeer\?\.\(p\.peerId\)/);

  process.stdout.write('Harmony UI API18 fixture: context, animation, secure forget and cleanup warning paths passed\n');
} finally {
  rmSync(work, { recursive: true, force: true });
}
