#!/usr/bin/env node
import { copyFileSync, mkdtempSync, readFileSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));
const root = join(here, '..', '..');
const vectors = JSON.parse(readFileSync(join(here, 'udp-auxiliary-private-vectors.json'), 'utf8'));
const source = join(
  root,
  'harmony', 'entry', 'src', 'standard', 'ets', 'services', 'connection',
  'AuxiliaryChannelLifecycle.ets',
);
const temp = mkdtempSync(join(tmpdir(), 'sc-udp-lifecycle-arkts-'));
const modulePath = join(temp, 'AuxiliaryChannelLifecycle.ts');
copyFileSync(source, modulePath);
const lifecycleModule = await import(modulePath);
const controllerSource = join(
  root,
  'harmony', 'entry', 'src', 'standard', 'ets', 'services', 'connection',
  'UdpAuxiliaryController.ets',
);
const controllerPath = join(temp, 'UdpAuxiliaryController.ts');
const controllerText = readFileSync(controllerSource, 'utf8')
  .replaceAll("'./AuxiliaryChannelLifecycle'", "'./AuxiliaryChannelLifecycle.ts'");
writeFileSync(controllerPath, controllerText);
const controllerModule = await import(controllerPath);

const eventKinds = {
  start: lifecycleModule.AuxiliaryEventKind.Start,
  stop: lifecycleModule.AuxiliaryEventKind.Stop,
  workerReady: lifecycleModule.AuxiliaryEventKind.WorkerReady,
  workerFailed: lifecycleModule.AuxiliaryEventKind.WorkerFailed,
  workerTimedOut: lifecycleModule.AuxiliaryEventKind.WorkerTimedOut,
  runtimeFailed: lifecycleModule.AuxiliaryEventKind.RuntimeFailed,
  fallbackReady: lifecycleModule.AuxiliaryEventKind.FallbackReady,
  fallbackFailed: lifecycleModule.AuxiliaryEventKind.FallbackFailed,
};
const stateNames = {
  [lifecycleModule.AuxiliaryStateKind.Disabled]: 'disabled',
  [lifecycleModule.AuxiliaryStateKind.StartingWorker]: 'startingWorker',
  [lifecycleModule.AuxiliaryStateKind.WorkerReady]: 'workerReady',
  [lifecycleModule.AuxiliaryStateKind.StartingFallback]: 'startingFallback',
  [lifecycleModule.AuxiliaryStateKind.FallbackReady]: 'fallbackReady',
  [lifecycleModule.AuxiliaryStateKind.Failed]: 'failed',
};
const actionNames = {
  [lifecycleModule.AuxiliaryActionKind.StartWorker]: 'startWorker',
  [lifecycleModule.AuxiliaryActionKind.StartFallback]: 'startFallback',
  [lifecycleModule.AuxiliaryActionKind.StopAdapter]: 'stopAdapter',
  [lifecycleModule.AuxiliaryActionKind.PublishPort]: 'publishPort',
  [lifecycleModule.AuxiliaryActionKind.RenegotiateTcp]: 'renegotiateTcp',
};

const actionString = (action) => {
  const name = actionNames[action.kind];
  switch (action.kind) {
    case lifecycleModule.AuxiliaryActionKind.StartWorker:
      return `${name}:${action.generation}`;
    case lifecycleModule.AuxiliaryActionKind.StartFallback:
      return `${name}:${action.generation}:${action.port}`;
    case lifecycleModule.AuxiliaryActionKind.StopAdapter:
      return `${name}:${action.adapterId}`;
    case lifecycleModule.AuxiliaryActionKind.PublishPort:
      return `${name}:${action.port}`;
    default:
      return name;
  }
};

let passed = 0;
for (const vector of vectors.cases) {
  const lifecycle = new lifecycleModule.AuxiliaryChannelLifecycle();
  const actions = [];
  for (const event of vector.events) {
    actions.push(...lifecycle.apply({
      kind: eventKinds[event.type],
      generation: event.generation,
      adapterId: event.adapterId ?? 0,
      port: event.port ?? 0,
    }).map(actionString));
  }
  const actual = JSON.stringify({
    actions,
    state: stateNames[lifecycle.stateKind()],
    generation: lifecycle.currentGeneration(),
    advertisedPort: lifecycle.currentAdvertisedPort(),
  });
  const expected = JSON.stringify({
    actions: vector.expectedActions,
    state: vector.expectedState,
    generation: vector.expectedGeneration,
    advertisedPort: vector.expectedAdvertisedPort,
  });
  if (actual !== expected) {
    throw new Error(`${vector.name}\nactual:   ${actual}\nexpected: ${expected}`);
  }
  passed += 1;
}

console.log(`UDP auxiliary lifecycle ArkTS: ${passed} vectors passed`);

class FakeAdapter {
  constructor(adapterId) {
    this.adapterId = adapterId;
    this.onFrame = null;
    this.onNeedKeyframe = null;
    this.onRuntimeFailure = null;
    this.sources = [];
    this.sourceAtStart = '';
    this.preferredPort = -1;
    this.stopCount = 0;
    this.resolveStart = null;
  }

  start(_bindAddress, preferredPort) {
    this.sourceAtStart = this.sources.at(-1) ?? '';
    this.preferredPort = preferredPort;
    return new Promise((resolve) => { this.resolveStart = resolve; });
  }

  setExpectedSource(source) { this.sources.push(source); }
  notifyKeyframeReceived() {}
  stop() { this.stopCount += 1; }
  resolve(port) { this.resolveStart(port); }
  failRuntime() { this.onRuntimeFailure(); }
}

class FakeHost {
  constructor() {
    this.nextId = 100;
    this.workers = [];
    this.fallbacks = [];
    this.published = [];
    this.renegotiations = 0;
    this.timers = new Map();
    this.nextTimer = 0;
  }

  createWorker() {
    const adapter = new FakeAdapter(++this.nextId);
    this.workers.push(adapter);
    return adapter;
  }

  createFallback() {
    const adapter = new FakeAdapter(++this.nextId);
    this.fallbacks.push(adapter);
    return adapter;
  }

  onFrame(_frame, _isKeyframe) {}
  onNeedKeyframe() {}
  publishPort(port) { this.published.push(port); }
  renegotiateTcp() { this.renegotiations += 1; }
  log(_message) {}
  setTimer(callback, _delayMs) {
    const id = ++this.nextTimer;
    this.timers.set(id, callback);
    return id;
  }
  clearTimer(id) { this.timers.delete(id); }
  fireTimer(id) {
    const callback = this.timers.get(id);
    this.timers.delete(id);
    callback();
  }
}

const flushPromises = async () => {
  await Promise.resolve();
  await Promise.resolve();
};
const assertFixture = (name, actual, expected) => {
  if (JSON.stringify(actual) !== JSON.stringify(expected)) {
    throw new Error(`${name}\nactual:   ${JSON.stringify(actual)}\nexpected: ${JSON.stringify(expected)}`);
  }
};

{
  const host = new FakeHost();
  const controller = new controllerModule.UdpAuxiliaryController(host);
  controller.start('192.168.1.20');
  controller.setExpectedSource('192.168.1.2');
  const worker = host.workers[0];
  controller.stop();
  worker.resolve(8890);
  await flushPromises();
  assertFixture('controller-stop-invalidates-pending-worker', {
    sourceAtStart: worker.sourceAtStart,
    latestSource: worker.sources.at(-1),
    stopCount: worker.stopCount,
    published: host.published,
    currentAdapterId: controller.currentAdapterId(),
    advertisedPort: controller.currentAdvertisedPort(),
  }, {
    sourceAtStart: '',
    latestSource: '192.168.1.2',
    stopCount: 1,
    published: [0],
    currentAdapterId: 0,
    advertisedPort: 0,
  });
}

{
  const host = new FakeHost();
  const controller = new controllerModule.UdpAuxiliaryController(host);
  controller.setExpectedSource('10.0.0.7');
  controller.start('10.0.0.8');
  const worker = host.workers[0];
  worker.resolve(0);
  await flushPromises();
  const fallback = host.fallbacks[0];
  assertFixture('controller-applies-source-before-fallback-start', {
    workerSource: worker.sourceAtStart,
    fallbackSource: fallback.sourceAtStart,
    preferredPort: fallback.preferredPort,
  }, {
    workerSource: '10.0.0.7',
    fallbackSource: '10.0.0.7',
    preferredPort: 0,
  });
  fallback.resolve(8892);
  await flushPromises();
  assertFixture('controller-publishes-startup-fallback', {
    published: host.published,
    currentAdapterId: controller.currentAdapterId(),
  }, {
    published: [8892],
    currentAdapterId: fallback.adapterId,
  });
}

{
  const host = new FakeHost();
  const controller = new controllerModule.UdpAuxiliaryController(host);
  controller.start('172.16.0.2');
  const worker = host.workers[0];
  host.fireTimer(1);
  const fallback = host.fallbacks[0];
  worker.resolve(8890);
  fallback.resolve(8891);
  await flushPromises();
  assertFixture('controller-timeout-stops-late-worker', {
    workerStops: worker.stopCount,
    fallbackPreferredPort: fallback.preferredPort,
    published: host.published,
  }, {
    workerStops: 1,
    fallbackPreferredPort: 0,
    published: [8891],
  });
}

{
  const host = new FakeHost();
  const controller = new controllerModule.UdpAuxiliaryController(host);
  controller.setExpectedSource('192.168.50.3');
  controller.start('192.168.50.4');
  const worker = host.workers[0];
  worker.resolve(8890);
  await flushPromises();
  worker.failRuntime();
  const fallback = host.fallbacks[0];
  assertFixture('controller-runtime-fallback-retains-source-and-port', {
    source: fallback.sourceAtStart,
    preferredPort: fallback.preferredPort,
  }, {
    source: '192.168.50.3',
    preferredPort: 8890,
  });
  fallback.resolve(8890);
  await flushPromises();
  assertFixture('controller-same-port-fallback-does-not-renegotiate', {
    published: host.published,
    renegotiations: host.renegotiations,
  }, {
    published: [8890],
    renegotiations: 0,
  });
}

{
  const host = new FakeHost();
  const controller = new controllerModule.UdpAuxiliaryController(host);
  controller.start('192.168.60.4');
  const worker = host.workers[0];
  worker.resolve(8890);
  await flushPromises();
  worker.failRuntime();
  const fallback = host.fallbacks[0];
  fallback.resolve(8891);
  await flushPromises();
  assertFixture('controller-port-mismatch-forces-tcp-renegotiation', {
    fallbackStops: fallback.stopCount,
    published: host.published,
    renegotiations: host.renegotiations,
  }, {
    fallbackStops: 1,
    published: [8890, 0],
    renegotiations: 1,
  });
}

console.log('UDP auxiliary controller ArkTS: 5 fixtures passed');
