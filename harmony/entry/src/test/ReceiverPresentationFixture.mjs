#!/usr/bin/env node
import assert from 'node:assert/strict';
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));
const sourceRoot = join(here, '..', 'main', 'ets');
const presentationRoot = join(sourceRoot, 'presentation');
const work = mkdtempSync(join(tmpdir(), 'sc-harmony-presentation-ui-'));

try {
  writeFileSync(join(work, 'ReceiverDisplayModeContract.generated.ts'), readFileSync(
    join(sourceRoot, 'ui', 'ReceiverDisplayModeContract.generated.ets'), 'utf8'));
  writeFileSync(join(work, 'ExperienceCopy.ts'), readFileSync(join(sourceRoot, 'ui', 'ExperienceCopy.ets'), 'utf8'));
  const { bindExperienceResources } = await import(join(work, 'ExperienceCopy.ts'));
  const strings = JSON.parse(readFileSync(join(sourceRoot, '..', 'resources', 'base', 'element', 'string.json'), 'utf8'));
  const values = new Map(strings.string.map(item => [item.name, item.value]));
  bindExperienceResources({ getStringByNameSync: name => values.get(name) });
  for (const name of ['ReceiverPresentationTypes', 'ReceiverPresentationCopy', 'ReceiverLayout']) {
    writeFileSync(join(work, `${name}.ts`), readFileSync(
      join(presentationRoot, `${name}.ets`), 'utf8')
      .replaceAll("'./ReceiverPresentationTypes'", "'./ReceiverPresentationTypes.ts'")
      .replaceAll("'../ui/ExperienceCopy'", "'./ExperienceCopy.ts'")
      .replaceAll("'../ui/ReceiverDisplayModeContract.generated'",
                  "'./ReceiverDisplayModeContract.generated.ts'"));
  }
  const types = await import(join(work, 'ReceiverPresentationTypes.ts'));
  const { receiverPresentationCopy } = await import(join(work, 'ReceiverPresentationCopy.ts'));
  const { receiverLayout } = await import(join(work, 'ReceiverLayout.ts'));
  const snapshot = (values) => ({ ...types.receiverPresentationInitialSnapshot(), ...values });

  let copy = receiverPresentationCopy(snapshot({
    phase: types.ReceiverPhase.Streaming, anchorDecoded: true, showsVideo: true,
  }));
  assert.match(copy.headline, /投屏/);
  assert.match(copy.headline, /仅查看/);
  assert.doesNotMatch(copy.detail, /render|扫描确认|ABI/);
  for (const control of [types.ControlOwnership.Unavailable, types.ControlOwnership.Local,
    types.ControlOwnership.Arming, types.ControlOwnership.Releasing]) {
    assert.match(receiverPresentationCopy(snapshot({ phase: types.ReceiverPhase.Streaming, control })).headline, /仅查看/);
  }
  assert.match(receiverPresentationCopy(snapshot({ phase: types.ReceiverPhase.Streaming,
    control: types.ControlOwnership.Remote })).headline, /输入协作中/);

  copy = receiverPresentationCopy(snapshot({
    phase: types.ReceiverPhase.Recovering,
    control: types.ControlOwnership.Local,
    reason: types.PresentationReason.DecoderFatal,
    autoAction: types.PresentationAutoAction.RebuildDecoderAndRequestAnchor,
  }));
  assert.match(copy.detail, /解码器/);
  assert.match(copy.autoAction, /自动重建/);
  assert.equal(copy.controlHint.includes('Right Alt'), false);
  assert.match(copy.controlHint, /控制已暂停/);

  copy = receiverPresentationCopy(snapshot({
    phase: types.ReceiverPhase.Degraded,
    reason: types.PresentationReason.UdpFallback,
    autoAction: types.PresentationAutoAction.FallBackToReliableTransport,
    noticeReason: types.PresentationReason.WirelessEndpointChanged,
    noticeAction: types.PresentationAutoAction.RebindWirelessListener,
  }));
  assert.match(copy.detail, /可靠传输/);
  assert.match(copy.autoAction, /自动切换/);
  assert.match(copy.notice, /无线网络已变化/);
  assert.match(copy.noticeAction, /自动重新绑定/);

  copy = receiverPresentationCopy(snapshot({
    phase: types.ReceiverPhase.Failed,
    reason: types.PresentationReason.DecoderRebuildFailed,
  }));
  assert.match(copy.detail, /重建失败/);

  const landscape = receiverLayout(1280, 800, 1.5);
  assert.equal(landscape.compact, false);
  assert.ok(landscape.previewWidth <= 1280 && landscape.previewHeight <= 800);
  assert.ok(landscape.previewWidth <= 1280 * 0.78 + 1);
  assert.ok(landscape.previewHeight <= 800 * 0.72 + 1);
  assert.ok(Math.abs(landscape.previewWidth / landscape.previewHeight - 1.5) < 0.02);
  const portrait = receiverLayout(720, 1280, 1.5);
  assert.ok(portrait.previewWidth <= 720 && portrait.previewHeight <= 1280);
  const split = receiverLayout(420, 360, 16 / 10);
  assert.equal(split.compact, true);
  assert.ok(split.cardWidth >= 280 && split.cardWidth <= 388);
  assert.ok(split.panelHeight >= 240 && split.panelHeight <= 328);
  const invalid = receiverLayout(0, Number.NaN, -1);
  assert.ok(Number.isFinite(invalid.previewWidth) && invalid.previewWidth > 0);
  const tiny = receiverLayout(180, 120, 1.6);
  assert.ok(tiny.cardWidth <= 180 && tiny.panelWidth <= 180 && tiny.panelHeight <= 120);

  const themeSource = readFileSync(join(sourceRoot, 'ui', 'Theme.ets'), 'utf8');
  const themeBridge = readFileSync(join(presentationRoot, 'PresentationTheme.ets'), 'utf8');
  const tokens = JSON.parse(readFileSync(
    join(here, '..', '..', '..', '..', 'ui', 'theme-tokens.json'), 'utf8'));
  for (const token of [tokens.colors.accentLight, tokens.colors.canvasLight,
                       tokens.colors.surfaceLight, tokens.colors.outlineLight]) {
    assert.ok(themeSource.includes(token));
  }
  assert.match(themeBridge, /Theme\.(ok|waiting|busy|neutral|accent)/);
  assert.equal(/#[0-9A-Fa-f]{6,8}/.test(themeBridge), false);
  process.stdout.write('ReceiverPresentation UI copy/layout/theme fixture passed\n');
} finally {
  rmSync(work, { recursive: true, force: true });
}
