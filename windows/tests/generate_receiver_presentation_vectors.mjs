#!/usr/bin/env node
import { readFileSync, writeFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));
const output = process.argv[2];
if (!output) throw new Error('usage: generate_receiver_presentation_vectors.mjs <output.h>');
const document = JSON.parse(readFileSync(
  join(here, '../../shared/lifecycle/receiver-presentation-vectors.json'),
  'utf8',
));
if (document.schemaVersion !== 1) throw new Error('unsupported receiver presentation schema');

const facts = {
  listener_starting: 'listenerBinding',
  listener_listening: 'listenerListening',
  listener_rebinding: 'listenerRebinding',
  listener_retry_scheduled: 'listenerRetryScheduled',
  listener_failed: 'listenerFailed',
  admission_accepted: 'admissionAccepted',
  admission_awaiting_approval: 'admissionAwaitingApproval',
  admission_authenticated: 'admissionApproved',
  admission_rejected: 'admissionRejected',
  capability_committed: 'capabilityCommitted',
  session_ready: 'sessionReady',
  session_closed: 'sessionClosed',
  session_failed: 'sessionFailed',
  media_configured: 'mediaConfigured',
  media_awaiting_anchor: 'mediaAwaitingAnchor',
  media_anchor_decoded: 'mediaAnchorDecoded',
  media_anchor_presented: 'mediaAnchorPresented',
  media_recovery_started: 'mediaRecoveryStarted',
  media_healthy: 'mediaHealthy',
  media_degraded: 'mediaDegraded',
  media_failed: 'mediaFailed',
  media_progress: 'mediaProgress',
  input_local: 'inputLocal',
  input_arming: 'inputArming',
  input_remote: 'inputRemote',
  input_releasing: 'inputReleasing',
  input_unavailable: 'inputUnavailable',
  input_failed: 'inputFailed',
};
const phases = {
  idle: 'idle', listening: 'listening', authenticating: 'authenticating',
  awaiting_approval: 'awaitingApproval', preparing_media: 'preparingMedia',
  awaiting_anchor: 'awaitingAnchor', streaming: 'streaming', recovering: 'recovering',
  degraded: 'degraded', failed: 'failed',
};
const controls = {
  unavailable: 'unavailable', local: 'local', arming: 'arming', remote: 'remote',
  releasing: 'releasing',
};
const tones = {
  neutral: 'neutral', busy: 'busy', waiting: 'waiting', success: 'success',
  failure: 'failure',
};
const reasons = {
  none: 'none', wireless_endpoint_changed: 'wirelessEndpointChanged',
  listener_retry: 'listenerRetry', listener_bind_failed: 'listenerBindFailed',
  decoder_backlog: 'decoderBacklog', decoder_input_failure: 'decoderInputFailure',
  decoder_fatal: 'decoderFatal', decoder_rebuild_failed: 'decoderRebuildFailed',
  udp_fallback: 'udpFallback', session_closed: 'sessionClosed',
  session_failed: 'sessionFailed', software_video_path: 'softwareVideoPath',
  input_failure: 'inputFailure', approval_rejected: 'approvalRejected',
};
const actions = {
  none: 'none', rebind_wireless_listener: 'rebindWirelessListener',
  retry_listener: 'retryListener', request_anchor: 'requestAnchor',
  rebuild_decoder_and_request_anchor: 'rebuildDecoderAndRequestAnchor',
  fall_back_to_reliable_transport: 'fallBackToReliableTransport',
  resume_listening: 'resumeListening',
};
const resolve = (map, key, label) => {
  const value = map[key];
  if (!value) throw new Error(`unknown ${label}: ${key}`);
  return value;
};

const lines = [
  '#pragma once',
  '#include "presentation/receiver_presentation.hpp"',
  '#include <cstddef>',
  '#include <cstdint>',
  '#include <iterator>',
  '',
  'struct SharedReceiverPresentationStep {',
  '  superconnect::ReceiverPresentationEvent event;',
  '  bool accepted;',
  '};',
  'struct SharedReceiverPresentationExpected {',
  '  superconnect::ReceiverPhase phase;',
  '  superconnect::ReceiverInputState control;',
  '  superconnect::ReceiverPresentationTone tone;',
  '  superconnect::ReceiverPresentationReason reason;',
  '  superconnect::ReceiverPresentationAction action;',
  '  superconnect::ReceiverPresentationReason noticeReason;',
  '  superconnect::ReceiverPresentationAction noticeAction;',
  '  uint64_t generation;',
  '  uint32_t videoWidth;',
  '  uint32_t videoHeight;',
  '  bool listenerReady;',
  '  bool anchorDecoded;',
  '  bool anchorPresented;',
  '  bool showsVideo;',
  '};',
  'struct SharedReceiverPresentationTrace {',
  '  const char* name;',
  '  const SharedReceiverPresentationStep* steps;',
  '  std::size_t stepCount;',
  '  SharedReceiverPresentationExpected expected;',
  '};',
  '',
];

document.traces.forEach((trace, traceIndex) => {
  if (trace.events.length !== trace.accepted.length) {
    throw new Error(`acceptance length mismatch: ${trace.name}`);
  }
  lines.push(`inline constexpr SharedReceiverPresentationStep kSharedPresentationSteps${traceIndex}[] = {`);
  trace.events.forEach((event, eventIndex) => {
    const fact = resolve(facts, event.kind, 'event');
    const reason = resolve(reasons, event.reason ?? 'none', 'reason');
    const listenerRouteFlag = event.kind === 'listener_rebinding' && event.first !== 0;
    const first = event.kind === 'listener_rebinding' ? 0 : (event.first ?? 0);
    const flag = listenerRouteFlag || event.primary === true || event.zeroCopy === true;
    lines.push(
      `  {{superconnect::ReceiverPresentationFact::${fact}, UINT64_C(${event.generation ?? 0}), ` +
      `${first}, ${event.second ?? 0}, ${flag ? 'true' : 'false'}, ${event.third ?? 0}, ` +
      `UINT64_C(${event.revision ?? 0}), superconnect::ReceiverPresentationReason::${reason}}, ` +
      `${trace.accepted[eventIndex] ? 'true' : 'false'}},`,
    );
  });
  lines.push('};');
});

lines.push('inline constexpr SharedReceiverPresentationTrace kSharedReceiverPresentationTraces[] = {');
document.traces.forEach((trace, traceIndex) => {
  const expected = trace.expected;
  lines.push(
    `  {${JSON.stringify(trace.name)}, kSharedPresentationSteps${traceIndex}, ` +
    `std::size(kSharedPresentationSteps${traceIndex}), {` +
    `superconnect::ReceiverPhase::${resolve(phases, expected.phase, 'phase')}, ` +
    `superconnect::ReceiverInputState::${resolve(controls, expected.control, 'control')}, ` +
    `superconnect::ReceiverPresentationTone::${resolve(tones, expected.tone, 'tone')}, ` +
    `superconnect::ReceiverPresentationReason::${resolve(reasons, expected.reason, 'reason')}, ` +
    `superconnect::ReceiverPresentationAction::${resolve(actions, expected.action, 'action')}, ` +
    `superconnect::ReceiverPresentationReason::${resolve(reasons, expected.noticeReason ?? 'none', 'notice reason')}, ` +
    `superconnect::ReceiverPresentationAction::${resolve(actions, expected.noticeAction ?? 'none', 'notice action')}, ` +
    `UINT64_C(${expected.generation}), ${expected.videoWidth}, ${expected.videoHeight}, ` +
    `${expected.listenerReady}, ${expected.anchorDecoded}, ${expected.anchorPresented}, ` +
    `${expected.showsVideo}}},`,
  );
});
lines.push('};');

writeFileSync(output, `${lines.join('\n')}\n`);
