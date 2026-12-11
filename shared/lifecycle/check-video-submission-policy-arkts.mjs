#!/usr/bin/env node
import { copyFileSync, mkdtempSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));
const root = join(here, '..', '..');
const source = join(
  root,
  'harmony', 'entry', 'src', 'main', 'ets', 'services', 'connection',
  'VideoSubmissionPolicy.ets',
);
const temp = mkdtempSync(join(tmpdir(), 'sc-video-submission-arkts-'));
const modulePath = join(temp, 'VideoSubmissionPolicy.ts');
copyFileSync(source, modulePath);
const policyModule = await import(modulePath);

const {
  NativeVideoPushResult,
  VideoMetadataKind,
  VideoSubmissionPath,
  VideoSubmissionPolicy,
} = policyModule;

const assertFixture = (name, actual, expected) => {
  if (JSON.stringify(actual) !== JSON.stringify(expected)) {
    throw new Error(`${name}\nactual:   ${JSON.stringify(actual)}\nexpected: ${JSON.stringify(expected)}`);
  }
};

const v2 = (path, isKeyframe, hi, lo) => ({
  path,
  isKeyframe,
  metadataKind: VideoMetadataKind.ValidV2,
  epochHi: hi,
  epochLo: lo,
});

const outcomeFacts = (policy, outcome, pushCalls) => ({
  pushCalls,
  accepted: outcome.accepted,
  requestAnchor: outcome.requestAnchor,
  anchorReason: outcome.anchorReason,
  notifyKeyframe: outcome.notifyKeyframe,
  streaming: outcome.streaming,
  countUdp: outcome.countUdp,
  epochCommitted: outcome.epochCommitted,
  activeEpochHi: policy.activeEpochHi(),
  activeEpochLo: policy.activeEpochLo(),
});

const policy = new VideoSubmissionPolicy();
let pushes = 0;
let outcome = policy.submit(
  v2(VideoSubmissionPath.Tcp, true, 7, 11),
  () => { pushes += 1; return NativeVideoPushResult.DecoderNotReady; },
);
assertFixture('unconfigured-tcp-idr-does-not-falsely-anchor', outcomeFacts(policy, outcome, pushes), {
  pushCalls: 1,
  accepted: false,
  requestAnchor: true,
  anchorReason: 'decoder_not_ready',
  notifyKeyframe: false,
  streaming: false,
  countUdp: false,
  epochCommitted: false,
  activeEpochHi: -1,
  activeEpochLo: -1,
});

pushes = 0;
outcome = policy.submit(
  v2(VideoSubmissionPath.Tcp, true, 7, 11),
  () => { pushes += 1; return NativeVideoPushResult.Accepted; },
);
assertFixture('accepted-tcp-idr-commits-anchor', outcomeFacts(policy, outcome, pushes), {
  pushCalls: 1,
  accepted: true,
  requestAnchor: false,
  anchorReason: '',
  notifyKeyframe: true,
  streaming: true,
  countUdp: false,
  epochCommitted: true,
  activeEpochHi: 7,
  activeEpochLo: 11,
});

pushes = 0;
outcome = policy.submit(
  v2(VideoSubmissionPath.Udp, false, 7, 11),
  () => { pushes += 1; return NativeVideoPushResult.DroppedAwaitingKeyframe; },
);
assertFixture('awaiting-p-frame-does-not-publish-streaming', outcomeFacts(policy, outcome, pushes), {
  pushCalls: 1,
  accepted: false,
  requestAnchor: true,
  anchorReason: 'decoder_awaiting_keyframe',
  notifyKeyframe: false,
  streaming: false,
  countUdp: false,
  epochCommitted: false,
  activeEpochHi: 7,
  activeEpochLo: 11,
});

pushes = 0;
outcome = policy.submit(
  v2(VideoSubmissionPath.Udp, false, 7, 12),
  () => { pushes += 1; return NativeVideoPushResult.Accepted; },
);
assertFixture('stale-udp-epoch-never-enters-native', outcomeFacts(policy, outcome, pushes), {
  pushCalls: 0,
  accepted: false,
  requestAnchor: true,
  anchorReason: 'stale_epoch',
  notifyKeyframe: false,
  streaming: false,
  countUdp: false,
  epochCommitted: false,
  activeEpochHi: 7,
  activeEpochLo: 11,
});

pushes = 0;
outcome = policy.submit({
  path: VideoSubmissionPath.Tcp,
  isKeyframe: true,
  metadataKind: VideoMetadataKind.Malformed,
  epochHi: 0,
  epochLo: 0,
}, () => { pushes += 1; return NativeVideoPushResult.Accepted; });
assertFixture('malformed-meta-never-enters-native', outcomeFacts(policy, outcome, pushes), {
  pushCalls: 0,
  accepted: false,
  requestAnchor: true,
  anchorReason: 'malformed_meta',
  notifyKeyframe: false,
  streaming: false,
  countUdp: false,
  epochCommitted: false,
  activeEpochHi: 7,
  activeEpochLo: 11,
});

for (const failure of [
  [NativeVideoPushResult.InputFailure, 'decoder_input_failure'],
  [NativeVideoPushResult.Backlog, 'decoder_backlog'],
]) {
  const candidate = new VideoSubmissionPolicy();
  pushes = 0;
  outcome = candidate.submit(
    v2(VideoSubmissionPath.Tcp, true, 21, 34),
    () => { pushes += 1; return failure[0]; },
  );
  assertFixture(`native-${failure[1]}-does-not-commit-anchor`, outcomeFacts(candidate, outcome, pushes), {
    pushCalls: 1,
    accepted: false,
    requestAnchor: true,
    anchorReason: failure[1],
    notifyKeyframe: false,
    streaming: false,
    countUdp: false,
    epochCommitted: false,
    activeEpochHi: -1,
    activeEpochLo: -1,
  });
}

pushes = 0;
outcome = policy.submit(
  v2(VideoSubmissionPath.Udp, false, 7, 11),
  () => { pushes += 1; return NativeVideoPushResult.Accepted; },
);
assertFixture('accepted-active-udp-frame-publishes-streaming', outcomeFacts(policy, outcome, pushes), {
  pushCalls: 1,
  accepted: true,
  requestAnchor: false,
  anchorReason: '',
  notifyKeyframe: false,
  streaming: true,
  countUdp: true,
  epochCommitted: false,
  activeEpochHi: 7,
  activeEpochLo: 11,
});

policy.reset();
assertFixture('reset-clears-active-epoch', {
  activeEpochHi: policy.activeEpochHi(),
  activeEpochLo: policy.activeEpochLo(),
}, {
  activeEpochHi: -1,
  activeEpochLo: -1,
});

console.log('Harmony video submission policy: 8 fixtures passed');
