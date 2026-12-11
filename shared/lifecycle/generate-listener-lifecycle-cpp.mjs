#!/usr/bin/env node
import { readFileSync, writeFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));
const output = process.argv[2];
if (!output) throw new Error('usage: generate-listener-lifecycle-cpp.mjs <output.h>');
const vectors = JSON.parse(readFileSync(join(here, 'session-admission-vectors.json'), 'utf8'));

const eventKinds = {
  appStarted: 'SC_LISTENER_EVENT_APP_STARTED',
  appStopped: 'SC_LISTENER_EVENT_APP_STOPPED',
  wirelessEndpointAvailable: 'SC_LISTENER_EVENT_WIRELESS_ENDPOINT_AVAILABLE',
  wirelessEndpointChanged: 'SC_LISTENER_EVENT_WIRELESS_ENDPOINT_CHANGED',
  wirelessEndpointUnavailable: 'SC_LISTENER_EVENT_WIRELESS_ENDPOINT_UNAVAILABLE',
  bindSucceeded: 'SC_LISTENER_EVENT_BIND_SUCCEEDED',
  bindFailed: 'SC_LISTENER_EVENT_BIND_FAILED',
  timerFired: 'SC_LISTENER_EVENT_TIMER_FIRED',
};
const routeKinds = {
  none: 'SC_LISTENER_ROUTE_NONE',
  wired: 'SC_LISTENER_ROUTE_WIRED',
  wireless: 'SC_LISTENER_ROUTE_WIRELESS',
};
const statusKinds = {
  appStarted: 'SC_LISTENER_STATUS_APP_STARTED',
  appStopped: 'SC_LISTENER_STATUS_APP_STOPPED',
  binding: 'SC_LISTENER_STATUS_BINDING',
  listening: 'SC_LISTENER_STATUS_LISTENING',
  retryScheduled: 'SC_LISTENER_STATUS_RETRY_SCHEDULED',
  endpointUnavailable: 'SC_LISTENER_STATUS_ENDPOINT_UNAVAILABLE',
  routeStopped: 'SC_LISTENER_STATUS_ROUTE_STOPPED',
  identifierSpaceExhausted: 'SC_LISTENER_STATUS_IDENTIFIER_SPACE_EXHAUSTED',
};

function eventFields(event) {
  const route = event.route ?? (event.type.startsWith('wireless') ? 'wireless' : 'none');
  return [
    eventKinds[event.type], routeKinds[route], event.generation ?? 0,
    event.attempt ?? 0, event.token ?? 0,
  ];
}

function effectFields(encoded) {
  const fields = encoded.split(':');
  switch (fields[0]) {
    case 'start':
      return ['SC_LISTENER_EFFECT_START_LISTENER', routeKinds[fields[1]], '0', '0',
        fields[2], fields[3], '0', '0'];
    case 'stop':
      return ['SC_LISTENER_EFFECT_STOP_LISTENER', routeKinds[fields[1]], '0', '0',
        '0', fields[2], '0', '0'];
    case 'arm':
      return ['SC_LISTENER_EFFECT_ARM_TIMER', routeKinds[fields[1]], '0', '0',
        '0', '0', fields[2], fields[3]];
    case 'cancel':
      return ['SC_LISTENER_EFFECT_CANCEL_TIMER', routeKinds[fields[1]], '0', '0',
        '0', '0', fields[2], '0'];
    case 'status':
      return ['SC_LISTENER_EFFECT_STATUS', routeKinds[fields[1]], statusKinds[fields[2]], fields[7],
        fields[3], fields[4], fields[5], fields[6]];
    default:
      throw new Error(`unknown listener effect ${encoded}`);
  }
}

const lines = [
  '#pragma once',
  '#include <cstddef>',
  '#include <cstdint>',
  '#include <iterator>',
  '#include "superconnect_listener_lifecycle.h"',
  '',
  'struct SharedListenerEvent {',
  '  uint32_t type; uint32_t route; uint64_t endpoint; uint64_t attempt; uint64_t timer;',
  '};',
  'struct SharedListenerEffect {',
  '  uint32_t type; uint32_t route; uint32_t status; uint32_t backoffStep;',
  '  uint64_t endpoint; uint64_t attempt; uint64_t timer; uint64_t delayMs;',
  '};',
  'struct SharedListenerCase {',
  '  const char* name; bool wiredEnabled; uint64_t firstOperationId;',
  '  const uint64_t* retryDelays; std::size_t retryDelayCount;',
  '  const SharedListenerEvent* events; std::size_t eventCount;',
  '  const SharedListenerEffect* effects; std::size_t effectCount;',
  '};',
  '',
];

vectors.listenerCoreCases.forEach((vector, index) => {
  lines.push(`inline constexpr uint64_t kSharedListenerDelays${index}[] = {`);
  lines.push(`  ${vector.retryDelaysMs.map((value) => `UINT64_C(${value})`).join(', ')},`);
  lines.push('};');
  lines.push(`inline constexpr SharedListenerEvent kSharedListenerEvents${index}[] = {`);
  for (const event of vector.events) {
    const fields = eventFields(event);
    if (!fields[0] || !fields[1]) throw new Error(`unknown listener event ${JSON.stringify(event)}`);
    lines.push(`  {${fields[0]}, ${fields[1]}, UINT64_C(${fields[2]}), UINT64_C(${fields[3]}), UINT64_C(${fields[4]})},`);
  }
  lines.push('};');
  lines.push(`inline constexpr SharedListenerEffect kSharedListenerEffects${index}[] = {`);
  for (const effect of vector.expectedEffects) {
    const fields = effectFields(effect);
    if (fields.some((field) => field === undefined)) throw new Error(`invalid listener effect ${effect}`);
    lines.push(`  {${fields[0]}, ${fields[1]}, ${fields[2]}, ${fields[3]}, UINT64_C(${fields[4]}), UINT64_C(${fields[5]}), UINT64_C(${fields[6]}), UINT64_C(${fields[7]})},`);
  }
  lines.push('};');
});

lines.push('inline constexpr SharedListenerCase kSharedListenerCases[] = {');
vectors.listenerCoreCases.forEach((vector, index) => {
  lines.push(
    `  {${JSON.stringify(vector.name)}, ${vector.wiredEnabled}, UINT64_C(${vector.firstOperationId}), ` +
    `kSharedListenerDelays${index}, std::size(kSharedListenerDelays${index}), ` +
    `kSharedListenerEvents${index}, std::size(kSharedListenerEvents${index}), ` +
    `kSharedListenerEffects${index}, std::size(kSharedListenerEffects${index})},`,
  );
});
lines.push('};');
writeFileSync(output, `${lines.join('\n')}\n`);
