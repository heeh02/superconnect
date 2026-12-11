#!/usr/bin/env node
import assert from 'node:assert/strict';
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));
const root = join(here, '..', 'main', 'ets');
const commercial = join(root, 'commercial');
const work = mkdtempSync(join(tmpdir(), 'sc-harmony-email-gui-red-'));

try {
  // This is deliberately the first RED assertion: the baseline has no platform-owned
  // SC-EMAIL-ACTIVATION owner at all.
  const activationSource = join(commercial, 'CommercialEmailActivation.ets');
  const activationText = readFileSync(activationSource, 'utf8');
  const stateText = readFileSync(join(commercial, 'CommercialAccessState.ets'), 'utf8');
  assert.ok(activationText.length > 0,
    'RED: CommercialEmailActivation.ets must exist before activation implementation');

  const index = readFileSync(join(root, 'pages', 'Index.ets'), 'utf8');
  const gate = readFileSync(join(commercial, 'CommercialAccessGate.ets'), 'utf8');
  const composition = readFileSync(join(commercial, 'CommercialProductComposition.ets'), 'utf8');
  const locked = readFileSync(join(commercial, 'CommercialLockedView.ets'), 'utf8');
  const edge = readFileSync(join(root, 'ui', 'FullscreenExitHandle.ets'), 'utf8');
  const edgeContainer = readFileSync(join(root, 'ui', 'FullscreenEdgeHandles.ets'), 'utf8');
  const idle = readFileSync(join(root, 'ui', 'IdleView.ets'), 'utf8');
  const environment = readFileSync(join(root, 'app', 'AppEnvironment.ets'), 'utf8');
  const session = readFileSync(join(root, 'session', 'Session.ets'), 'utf8');

  assert.match(activationText, /SC-EMAIL-ACTIVATION-v1/);
  assert.match(stateText, /requesting-email-code/);
  assert.match(stateText, /awaiting-email-code/);
  assert.match(activationText, /generation/);
  assert.match(activationText, /sessionToken/);
  assert.match(activationText, /applicationUserName/);
  assert.match(stateText, /authorized/);
  assert.match(stateText, /RequestingEmailCode/);
  assert.match(stateText, /AwaitingEmailCode/);
  assert.match(stateText, /AccountAuthenticated/);
  assert.match(stateText, /EnrollingDevice/);
  assert.match(stateText, /RefreshingGrant/);
  assert.match(index, /commercialStage/);
  assert.match(index, /restoreCachedGrant/);
  assert.match(index, /HarmonyCommercialProductComposition\.configure/);
  assert.match(composition, /configureEmailActivation/);
  assert.match(composition, /onAccountSession/);
  assert.match(composition, /configureCommercial/);
  assert.match(gate, /new HarmonyCommercialAccessRuntime\(null\)/);
  assert.match(gate, /canCast\s*[:=]\s*false/);
  assert.match(locked, /TextInput/);
  assert.match(locked, /验证码|email|Email/);
  assert.match(edge, /onHover|onTouch|onKeyEvent|reveal|revealed|opacity/);
  assert.match(edgeContainer, /FullscreenExitHandle/);
  assert.match(idle, /无线模式 \(Wi‑Fi\)/);
  assert.match(idle, /onToggleWireless/);
  assert.match(environment, /ReceiverConnection/);
  assert.match(environment, /readonly source: SourceConnectionOwner/);
  assert.match(environment, /new SourceConnectionOwner/);
  assert.doesNotMatch(session, /codecs\s*=\s*\['hevc',\s*'h264'\]/,
    'RED: H.264-only wire must not advertise unimplemented HEVC');
  assert.doesNotMatch(session, /hdr\s*=\s*\{\s*hlg:\s*false,\s*pq:\s*true\s*\}/,
    'RED: H.264-only wire must not advertise unimplemented PQ');

  writeFileSync(join(work, 'marker.txt'), 'red assertions reached');
  process.stdout.write('Harmony email/gui/capability contract fixture passed\n');
} finally {
  rmSync(work, { recursive: true, force: true });
}
