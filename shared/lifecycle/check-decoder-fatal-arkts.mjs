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
  'DecoderFatalLifecycle.ets',
);
const temp = mkdtempSync(join(tmpdir(), 'sc-decoder-fatal-arkts-'));
const modulePath = join(temp, 'DecoderFatalLifecycle.ts');
copyFileSync(source, modulePath);
const lifecycleModule = await import(modulePath);

const {
  DecoderFatalActionKind,
  DecoderFatalEventKind,
  DecoderFatalLifecycle,
  DecoderFatalStateKind,
} = lifecycleModule;

const assertEqual = (name, actual, expected) => {
  const actualJson = JSON.stringify(actual);
  const expectedJson = JSON.stringify(expected);
  if (actualJson !== expectedJson) {
    throw new Error(`${name}\nactual:   ${actualJson}\nexpected: ${expectedJson}`);
  }
};

const event = (kind, generation, replacementGeneration = 0, errorCode = 0) => ({
  kind,
  generation,
  replacementGeneration,
  errorCode,
});

const state = new DecoderFatalLifecycle();
assertEqual('initial', state.snapshot(), {
  kind: DecoderFatalStateKind.Inactive,
  generation: 0,
  errorCode: 0,
});

assertEqual('configured', state.apply(event(DecoderFatalEventKind.Configured, 7)), []);
assertEqual('initial-anchor', state.apply(event(DecoderFatalEventKind.AnchorAccepted, 7)), []);
assertEqual('active', state.snapshot(), {
  kind: DecoderFatalStateKind.Active,
  generation: 7,
  errorCode: 0,
});

assertEqual('first-fatal-rebuilds', state.apply(event(DecoderFatalEventKind.Fatal, 7, 0, -19)), [
  { kind: DecoderFatalActionKind.RebuildCodec, generation: 7, errorCode: -19 },
]);
assertEqual('duplicate-fatal-coalesces', state.apply(event(DecoderFatalEventKind.Fatal, 7, 0, -20)), []);
assertEqual('late-old-fatal-is-stale', state.apply(event(DecoderFatalEventKind.Fatal, 6, 0, -21)), []);

assertEqual('failed-rebuild', state.apply(event(DecoderFatalEventKind.RebuildFinished, 7, 0)), []);
assertEqual('failed-state', state.snapshot(), {
  kind: DecoderFatalStateKind.RebuildFailed,
  generation: 7,
  errorCode: -19,
});
assertEqual('failed-generation-does-not-loop', state.apply(event(DecoderFatalEventKind.Fatal, 7, 0, -22)), []);

assertEqual('fresh-config-after-failure-requests-anchor',
  state.apply(event(DecoderFatalEventKind.Configured, 8)), [
    { kind: DecoderFatalActionKind.RequestReliableAnchor, generation: 8, errorCode: 0 },
  ]);
assertEqual('fresh-anchor', state.apply(event(DecoderFatalEventKind.AnchorAccepted, 8)), []);

assertEqual('second-fatal', state.apply(event(DecoderFatalEventKind.Fatal, 8, 0, -30)), [
  { kind: DecoderFatalActionKind.RebuildCodec, generation: 8, errorCode: -30 },
]);
assertEqual('successful-rebuild-requests-anchor',
  state.apply(event(DecoderFatalEventKind.RebuildFinished, 8, 9)), [
    { kind: DecoderFatalActionKind.RequestReliableAnchor, generation: 9, errorCode: 0 },
  ]);
assertEqual('old-completion-cannot-replace-new-generation',
  state.apply(event(DecoderFatalEventKind.RebuildFinished, 8, 10)), []);
assertEqual('late-old-error-after-success', state.apply(event(DecoderFatalEventKind.Fatal, 8, 0, -31)), []);
assertEqual('new-generation-awaits-anchor', state.snapshot(), {
  kind: DecoderFatalStateKind.AwaitingAnchor,
  generation: 9,
  errorCode: 0,
});
assertEqual('new-generation-anchor', state.apply(event(DecoderFatalEventKind.AnchorAccepted, 9)), []);
assertEqual('new-generation-active', state.snapshot(), {
  kind: DecoderFatalStateKind.Active,
  generation: 9,
  errorCode: 0,
});

state.apply(event(DecoderFatalEventKind.Reset, 0));
assertEqual('reset-invalidates-late-fatal', state.apply(event(DecoderFatalEventKind.Fatal, 9, 0, -40)), []);
assertEqual('reset', state.snapshot(), {
  kind: DecoderFatalStateKind.Inactive,
  generation: 0,
  errorCode: 0,
});

const delayedSurface = new DecoderFatalLifecycle();
assertEqual('config-before-surface-has-no-generation',
  delayedSurface.apply(event(DecoderFatalEventKind.Configured, 0)), []);
assertEqual('native-event-supplies-late-surface-generation',
  delayedSurface.apply(event(DecoderFatalEventKind.Fatal, 12, 0, -50)), [
    { kind: DecoderFatalActionKind.RebuildCodec, generation: 12, errorCode: -50 },
  ]);
delayedSurface.apply(event(DecoderFatalEventKind.Reset, 0));
assertEqual('reset-clears-config-armed-latch',
  delayedSurface.apply(event(DecoderFatalEventKind.Fatal, 12, 0, -51)), []);

console.log('Harmony decoder fatal lifecycle: 21 fixtures passed');
