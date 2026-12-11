#!/usr/bin/env node
import { readFileSync, writeFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));
const output = process.argv[2];
if (!output) throw new Error('usage: generate-session-admission-cpp.mjs <output.h>');
const vectors = JSON.parse(readFileSync(join(here, 'session-admission-vectors.json'), 'utf8'));

const eventKinds = {
  accepted: 'SC_ADMISSION_EVENT_ACCEPTED',
  pairingPrompt: 'SC_ADMISSION_EVENT_PAIRING_PROMPT',
  authenticated: 'SC_ADMISSION_EVENT_AUTHENTICATED',
  timedOut: 'SC_ADMISSION_EVENT_TIMED_OUT',
  closed: 'SC_ADMISSION_EVENT_CLOSED',
};
const actionKinds = {
  startAuthTimer: ['SC_ADMISSION_EFFECT_ARM_TIMER', 'SC_ADMISSION_TIMER_AUTHENTICATION'],
  startPairingTimer: ['SC_ADMISSION_EFFECT_ARM_TIMER', 'SC_ADMISSION_TIMER_PAIRING'],
  claim: ['SC_ADMISSION_EFFECT_CLAIM', 'SC_ADMISSION_TIMER_NONE'],
  rejectBusy: ['SC_ADMISSION_EFFECT_REJECT_BUSY', 'SC_ADMISSION_TIMER_NONE'],
  rejectCapacity: ['SC_ADMISSION_EFFECT_REJECT_CAPACITY', 'SC_ADMISSION_TIMER_NONE'],
  close: ['SC_ADMISSION_EFFECT_CLOSE', 'SC_ADMISSION_TIMER_NONE'],
};

const lines = [
  '#pragma once',
  '#include <cstddef>',
  '#include <cstdint>',
  '#include <iterator>',
  '',
  'struct SharedAdmissionEvent { uint32_t kind; uint64_t owner; };',
  'struct SharedAdmissionAction { uint32_t kind; uint32_t timerKind; uint64_t owner; uint64_t timeoutMs; };',
  'struct SharedAdmissionCase {',
  '  const char* name;',
  '  const SharedAdmissionEvent* events;',
  '  std::size_t eventCount;',
  '  const SharedAdmissionAction* actions;',
  '  std::size_t actionCount;',
  '  uint64_t activeOwner;',
  '  uint32_t pendingCount;',
  '};',
  '',
  `inline constexpr uint32_t kSharedAdmissionMaxPending = ${vectors.maxPending};`,
];

vectors.cases.forEach((vector, index) => {
  lines.push(`inline constexpr SharedAdmissionEvent kSharedEvents${index}[] = {`);
  for (const event of vector.events) {
    const kind = eventKinds[event.type];
    if (!kind) throw new Error(`unknown event ${event.type}`);
    lines.push(`  {${kind}, UINT64_C(${event.id})},`);
  }
  lines.push('};');
  lines.push(`inline constexpr SharedAdmissionAction kSharedActions${index}[] = {`);
  for (const encoded of vector.expectedActions) {
    const [name, owner, timeout = '0'] = encoded.split(':');
    const mapping = actionKinds[name];
    if (!mapping) throw new Error(`unknown action ${name}`);
    lines.push(`  {${mapping[0]}, ${mapping[1]}, UINT64_C(${owner}), UINT64_C(${timeout})},`);
  }
  lines.push('};');
});

lines.push('inline constexpr SharedAdmissionCase kSharedAdmissionCases[] = {');
vectors.cases.forEach((vector, index) => {
  const active = vector.expectedActive ?? 0;
  lines.push(
    `  {${JSON.stringify(vector.name)}, kSharedEvents${index}, std::size(kSharedEvents${index}), ` +
    `kSharedActions${index}, std::size(kSharedActions${index}), UINT64_C(${active}), ` +
    `${vector.expectedPending.length}},`,
  );
});
lines.push('};');
writeFileSync(output, `${lines.join('\n')}\n`);
