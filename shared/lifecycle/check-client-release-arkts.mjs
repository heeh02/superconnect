#!/usr/bin/env node
import { copyFileSync, mkdtempSync, readFileSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));
const root = join(here, '..', '..');
const sourceDir = join(root, 'harmony', 'entry', 'src', 'main', 'ets', 'services', 'connection');
const temp = mkdtempSync(join(tmpdir(), 'sc-client-release-arkts-'));
copyFileSync(join(sourceDir, 'AdmissionContract.ets'), join(temp, 'AdmissionContract.ts'));
writeFileSync(join(temp, 'ClientReleaseLifecycle.ts'),
  readFileSync(join(sourceDir, 'ClientReleaseLifecycle.ets'), 'utf8')
    .replaceAll("from './AdmissionContract'", "from './AdmissionContract.ts'"));

const admission = await import(join(temp, 'AdmissionContract.ts'));
const release = await import(join(temp, 'ClientReleaseLifecycle.ts'));
const assertEqual = (name, actual, expected) => {
  if (JSON.stringify(actual) !== JSON.stringify(expected)) {
    throw new Error(`${name}\nactual:   ${JSON.stringify(actual)}\nexpected: ${JSON.stringify(expected)}`);
  }
};
const terminal = (kind, id) => ({
  kind, id, tokenLow: 0, tokenHigh: 0,
  timerKind: admission.AdmissionTimerKind.None, timeoutMs: 0,
});
const streamingState = () => ({
  epoch: 'stream-A', status: 'Streaming', udpWatch: true,
  decoderGeneration: 9, mediaResetCount: 0, cancelledPairings: [],
});
const route = (lifecycle, state, action) => {
  const event = release.releaseEventForAdmissionAction(action);
  if (event === null) return;
  for (const effect of lifecycle.apply(event)) {
    if (effect.kind === release.ClientReleaseActionKind.CancelPairing) {
      state.cancelledPairings.push(effect.ownerId);
    } else if (effect.kind === release.ClientReleaseActionKind.ResetMedia) {
      state.epoch = null; state.udpWatch = false;
      state.decoderGeneration += 1; state.mediaResetCount += 1;
    } else if (effect.kind === release.ClientReleaseActionKind.PublishListening) {
      state.status = 'Listening';
    }
  }
};

for (const [name, kind] of [
  ['pending-close-preserves-active-media', admission.AdmissionActionKind.PendingReleased],
  ['pending-timeout-preserves-active-media', admission.AdmissionActionKind.PendingReleased],
  ['auth-race-reject-preserves-active-media', admission.AdmissionActionKind.RejectBusy],
]) {
  const lifecycle = new release.ClientReleaseLifecycle();
  const state = streamingState();
  route(lifecycle, state, terminal(kind, 2));
  route(lifecycle, state, terminal(admission.AdmissionActionKind.Close, 2));
  assertEqual(name, state, {
    epoch: 'stream-A', status: 'Streaming', udpWatch: true,
    decoderGeneration: 9, mediaResetCount: 0, cancelledPairings: [2],
  });
}

{
  const lifecycle = new release.ClientReleaseLifecycle();
  const state = streamingState();
  route(lifecycle, state, terminal(admission.AdmissionActionKind.ActiveReleased, 1));
  route(lifecycle, state, terminal(admission.AdmissionActionKind.Close, 1));
  assertEqual('active-release-resets-media', state, {
    epoch: null, status: 'Listening', udpWatch: false,
    decoderGeneration: 10, mediaResetCount: 1, cancelledPairings: [1],
  });
}

console.log('Harmony client release lifecycle: 4 fixtures passed');
