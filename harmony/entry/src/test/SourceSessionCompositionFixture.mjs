#!/usr/bin/env node
import assert from 'node:assert/strict';
import { mkdtempSync, readFileSync, rmSync, writeFileSync as writeTextFile } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));
const ets = join(here, '..', 'main', 'ets');
const session = join(ets, 'session');
const owner = readFileSync(join(ets, 'services', 'connection', 'role', 'SourceConnectionOwner.ets'), 'utf8');
const socket = readFileSync(join(ets, 'transport', 'SourceTcpSocketOwner.ets'), 'utf8');
const writer = readFileSync(join(ets, 'transport', 'OrderedSocketWriter.ets'), 'utf8');
const driver = readFileSync(join(session, 'SessionHandshakeDriver.ets'), 'utf8');
const effects = readFileSync(join(session, 'SessionHandshakePlatformEffects.ets'), 'utf8');
const sourceEffects = readFileSync(join(session, 'SourceSessionHandshakeEffects.ets'), 'utf8');
const capability = readFileSync(join(session, 'SourceCapabilityDriver.ets'), 'utf8');
const sessionSource = readFileSync(join(session, 'Session.ets'), 'utf8');
const display = readFileSync(join(session, 'SessionDisplayCapabilities.ets'), 'utf8');
const wire = readFileSync(join(session, 'SourceSessionWireEffects.ets'), 'utf8');
const page = readFileSync(join(ets, 'pages', 'Index.ets'), 'utf8');
const panel = readFileSync(join(ets, 'ui', 'SourceSharePanel.ets'), 'utf8');
const ability = readFileSync(join(ets, 'entryability', 'EntryAbility.ets'), 'utf8');
const backgroundOwner = readFileSync(join(ets, 'services', 'SourceBackgroundTaskOwner.ets'), 'utf8');
const module = readFileSync(join(here, '..', 'main', 'module.json5'), 'utf8');
const workQueue = readFileSync(join(ets, 'services', 'connection', 'SourceVideoWorkQueue.ets'), 'utf8');
const recoveryRuntime = readFileSync(join(session, 'SourceRecoveryRuntime.ets'), 'utf8');
const mediaSender = readFileSync(join(session, 'SourceSessionMediaSender.ets'), 'utf8');
const controlRouter = readFileSync(join(session, 'SessionRecoveryControlRouter.ets'), 'utf8');
const recoveryDriver = readFileSync(join(ets, 'services', 'connection', 'role',
  'SourceRecoveryDriver.ets'), 'utf8');
const networkPath = readFileSync(join(ets, 'services', 'connection', 'role',
  'SourceNetworkPathOwner.ets'), 'utf8');
const recoveryNative = readFileSync(join(ets, '..', 'cpp', 'CoreConnectionRecoveryActiveBridge.cpp'), 'utf8');
const recoveryNapi = readFileSync(join(ets, '..', 'cpp', 'CoreConnectionRecoveryNapi.cpp'), 'utf8');
const mediaNative = readFileSync(join(ets, '..', 'cpp', 'CoreMediaRecoveryActiveBridge.cpp'), 'utf8');
const mediaNapi = readFileSync(join(ets, '..', 'cpp', 'CoreMediaRecoveryNapi.cpp'), 'utf8');
const connectionFixture = readFileSync(join(ets, '..', '..', 'test', 'cpp',
  'CoreConnectionRecoveryActiveBridgeTest.cpp'), 'utf8');
const mediaFixture = readFileSync(join(ets, '..', '..', 'test', 'cpp',
  'CoreMediaRecoveryActiveBridgeTest.cpp'), 'utf8');
const nativeInit = readFileSync(join(ets, '..', 'cpp', 'napi_init.cpp'), 'utf8');
const nativeCmake = readFileSync(join(ets, '..', 'cpp', 'CMakeLists.txt'), 'utf8');

function runtimeJavaScript(source) {
  const types = [
    'boolean', 'number', 'string', 'void', 'Object', 'Error', 'Uint8Array',
    'ProductCapabilityProfileV2', 'SourceConnectionHooks', 'AuthGate', 'SourceConnectionOwner',
    'SourceTcpSocketOwner', 'Session', 'SourceVideoWorkQueue',
    'SourceConnectionRecoveryDriver', 'SourceNetworkPathOwner',
    'SourceMediaRecoveryDriver', 'SourceBackgroundTaskOwner', 'SourceRecoveryEndpoint',
    'SourceCaptureEvent', 'SourceVideoWorkItem\\[\\]', 'SourceVideoWorkItem', 'RecoveryAnchorIdentity',
    'KeyframeRequestReason', 'Promise<(?:void|boolean)>', 'common\\.UIAbilityContext',
    'SourceBackgroundTaskCancelled', 'Want', 'wantAgent\\.WantAgentInfo', 'WantAgent',
    'backgroundTaskManager\\.ContinuousTaskRequest',
    'backgroundTaskManager\\.ContinuousTaskNotification',
    'backgroundTaskManager\\.ContinuousTaskCancelInfo', 'SourceCaptureSize',
  ].join('|');
  return source
    .replace(/^import type[\s\S]*?;\n?/gm, '')
    .replace(/^export interface [^{]+\{[\s\S]*?^\}\n?/gm, '')
    .replace(/^export type .*;\s*$/gm, '')
    .replace(/\b(?:private|public|protected|readonly)\s+/g, '')
    .replace(/:\s*\(\([^)]*\)\s*=>\s*void\)\s*\|\s*null(?=\s*[=;])/g, '')
    .replace(/:\s*\([^)]*\)\s*=>\s*(?:void|boolean|Promise<void>)/g, '')
    .replace(new RegExp(':\\s*(?:' + types + ')(?:\\s*\\|\\s*(?:null|undefined))?'
      + '(?=\\s*[,)=;{])', 'g'), '')
    .replace(/new Promise<(?:void|boolean)>/g, 'new Promise')
    .replace(/\s+as\s+SourceVideoWorkItem/g, '')
    .replace(/\s+as\s+Record<string,\s*Object>/g, '');
}

function writeRuntimeModule(path, source) {
  writeTextFile(path, runtimeJavaScript(source));
}

assert.match(driver, /side: this\.side, mediaRole: this\.mediaRole/);
for (const required of [
  'CoreSessionEffectKind.CreateAuthProof', 'CoreSessionEffectKind.VerifyMutualProof',
  'CoreSessionEffectKind.OpenEnrollment', 'CoreSessionEffectKind.SendAuth',
  'host.localPeerId', 'host.peerId', 'host.isActive',
]) assert.match(effects + sourceEffects, new RegExp(required.replace(/[.*+?^${}()|[\\]\\]/g, '\\$&')),
  `missing canonical source session effect: ${required}`);
assert.match(capability, /receive\(_raw: Uint8Array\): void/);
assert.match(capability, /sendCompleted/);
assert.match(capability, /finishAfterWrites/);
assert.match(capability, /Promise\.all\(pending\)/);
assert.match(driver, /new SourceCapabilityDriver\([\s\S]*callbacks\.sendControlBytesCompleted/);
assert.match(wire, /encodeSessionHello/);
assert.match(wire, /encodeVideoConfig/);
assert.match(wire, /frameMetaVersion: 2/);
assert.match(wire, /desiredRole: 'host'/);
assert.match(wire, /seal: \(fields: Uint32Array, payload: Uint8Array\) => Promise<Uint8Array>/);
assert.match(wire, /await seal\(fields, payload\)/);
assert.match(wire, /if \(!canSend\(\)\)/);
assert.match(sessionSource, /sealVideoFrame/);
assert.match(sessionSource, /outbound\.sendSealed/);
assert.match(owner, /await session\.sendVideoAccessUnit/);
assert.match(workQueue, /ready: \(item: SourceVideoWorkItem\) => Promise<void>/);
assert.match(sourceEffects, /sendControlBytesCompleted[\s\S]*await/);
assert.match(effects, /case CoreSessionEffectKind\.SendAuth:[\s\S]*await this\.host\.sourceEffects\.sendAuth/);
assert.match(effects,
  /if \(this\.host\.side === CoreSessionSide\.Responder\) \{[\s\S]{0,120}releaseFinalAckOutbound\(\)/,
  'only the responder may release the final-ack outbound barrier');
assert.match(driver, /peerId: \(\): string => this\.peerId/);
assert.match(driver, /if \(this\.peerId\.length === 0\) \{ throw new Error/);
assert.match(driver, /peerIdentity: this\.peerId/);
assert.doesNotMatch(driver, /legacy-local-|CoreSessionOrigin\.TrustedLocal/);
assert.match(effects, /sessionIdentityMatches: effect\.identity === this\.host\.peerId\(\)/);
assert.match(display, /canAdvertiseUpdate/);
assert.match(sessionSource,
  /this\.side === CoreSessionSide\.Responder && this\.handshake\.isReady\(\)/,
  'caps_update is responder-only and Ready-gated');
assert.match(mediaSender, /SourceSessionWireEffects\.sendVideo/);
assert.match(sessionSource, /this\.handshake\.sealVideoFrame/);
assert.match(mediaSender, /hooks\.sendMedia\(frame, mediaKeyframe\)/);
assert.match(sessionSource, /this\.outbound\.sendCompletedFrame\(Channel\.CONTROL, 0, payload\)/);
assert.match(owner, /nextSourceFrameID/);
assert.match(owner, /nextAccessUnitSeq/);
assert.match(owner, /event\.ptsUs/);
assert.match(owner, /SourceVideoWorkQueue/);
assert.match(owner, /queue\.enqueue\(/);
assert.match(owner, /processCapture\(item/);
assert.doesNotMatch(owner, /private readonly onCapture[\s\S]{0,1200}sendVideoAccessUnit/);
assert.match(owner, /event\.generation !== this\.streamEpoch/);

const recoveryStart = owner.indexOf('this.connectionRecovery.start');
const ready = owner.indexOf('await this.waitReady()', recoveryStart);
const config = owner.indexOf('reconfigureSession', ready);
const picker = owner.indexOf('sc.startSourceCapture(', config);
assert.ok(recoveryStart >= 0 && ready > recoveryStart && config > ready && picker > config,
  'source ordering must be recovery dial -> Ready -> video_config -> system picker');
assert.match(owner, /socket\.connect\(endpoint\.address, endpoint\.port\)/);
assert.match(owner, /new Session\([\s\S]*CoreSessionSide\.Initiator[\s\S]*CoreSessionMediaRole\.Host/);
assert.match(owner, /SourceConnectionOwner\.allocateGeneration\(\)/);
assert.match(owner, /sendVideoAccessUnit\(item\.bytes, item\.keyframe, item\.ptsUs/);
assert.match(owner, /this\.captureActive = false;[\s\S]*this\.stop\(\)/);
const stop = owner.indexOf('async stop()');
const captureStop = owner.indexOf('sc.stopSourceCapture()', stop);
const sessionDispose = owner.indexOf('session?.dispose()', stop);
const socketClose = owner.indexOf('await socket.close()', stop);
assert.ok(stop >= 0 && captureStop > stop && sessionDispose > captureStop &&
  socketClose > sessionDispose && picker > config,
  'source stop closes capture, session, then TCP');
assert.match(socket, /constructTCPSocketInstance/);
assert.match(socket, /await value\.connect\(/);
assert.match(socket, /OrderedSocketWriter/);
assert.match(socket, /sendCompleted\(bytes: Uint8Array\): Promise<void>/);
assert.match(socket, /return writer\.submit\(bytes\)/);
assert.match(socket, /sendMedia\(bytes: Uint8Array, keyframe: boolean\)/);
assert.match(socket, /writer\.submitMedia\(bytes, keyframe\)/);
assert.doesNotMatch(socket, /bytes\[1\]/,
  'encrypted outer flags must not infer source keyframe truth');
assert.match(writer, /cancelled\.add\(evict\)/);
assert.match(writer, /cancelled\.delete\(operationId\)/);
assert.doesNotMatch(workQueue, /sourceVideoQueueTurn|taskpool\.execute/);
assert.match(workQueue, /MAX_PENDING_VIDEO/);
assert.match(workQueue, /cannot retain keyframe/);
assert.match(workQueue, /Promise\.resolve\(\)\.then/);

assert.match(panel, /本机 → 接收设备/);
assert.match(panel, /if \(!this\.validateEndpoint\(\)\)/);
assert.match(panel, /TextInput\(\{ placeholder: '接收端 IPv4 地址'/);
assert.match(panel, /Copy.connect/);
assert.match(panel, /tcp_connected/);
assert.match(panel, /SourceConnectionOwner/);
const environment = readFileSync(join(ets, 'app', 'AppEnvironment.ets'), 'utf8');
const home = readFileSync(join(ets, 'ui', 'ProductHome.ets'), 'utf8');
assert.match(environment, /new SourceBackgroundTaskOwner/);
assert.match(environment, /new SourceConnectionOwner/);
assert.doesNotMatch(panel, /scAbilityBackground/);
assert.doesNotMatch(ability, /scAbilityBackground/);
assert.match(ability, /audioRecording/);
assert.match(module, /"ohos\.permission\.KEEP_BACKGROUND_RUNNING"/);
assert.match(module, /"backgroundModes"[\s\S]*"audioRecording"/);
assert.match(page, /SourceSharePanel/);
assert.match(home, /this\.environment !== null/);
assert.match(page, /this\.env\.onSourceChanged/);
assert.match(page,
  /@State private sourceStatus: SourceStatusSnapshot = \{ state: 'idle', detail: '' \}/);
assert.match(page, /this\.sourceStatus = \{ state: this\.env\.sourceState, detail: this\.env\.sourceDetail \}/);
assert.match(page,
  /onSourceChanged = \(state: string, detail: string\): void => \{ this\.sourceStatus = \{ state, detail \}; \}/);
assert.match(page, /sourceState: this\.sourceStatus\.state, sourceDetail: this\.sourceStatus\.detail/);
assert.match(home,
  /SourceSharePanel\(\{[\s\S]*sourceState: this\.sourceState,[\s\S]*sourceDetail: this\.sourceDetail/);
assert.match(panel, /@Prop sourceDetail: string = ''/);
assert.match(panel, /if \(this\.sourceDetail !== ''\) \{[\s\S]*Text\(this\.sourceDetail\)/);
assert.doesNotMatch(panel, /@State private detail:/);
assert.match(panel, /!sourceStateIsInactive\(this\.sourceState\)/);
assert.match(panel, /case 'closing': return '正在关闭'/);
for (const terminalState of ['canceled', 'stopped', 'interrupted', 'stopped_by_call',
  'stopped_by_user_switches']) {
  assert.match(panel, new RegExp(`case '${terminalState}':`));
}

// Execute the exact helper extracted from the product panel, including the late native
// stopped callback after the owner already reported idle. Closing remains active for recovery.
const helperMatch = panel.match(/export function sourceStateIsInactive\(state: string\): boolean \{[\s\S]*?\n\}/);
assert.ok(helperMatch, 'source inactive-state helper missing from product panel');
const helperWork = mkdtempSync(join(tmpdir(), 'sc-harmony-source-panel-state-'));
try {
  const helperSource = helperMatch[0]
    .replace('state: string', 'state')
    .replace('): boolean', ')');
  writeRuntimeModule(join(helperWork, 'SourceSharePanelState.mjs'), `${helperSource}\n`);
  const { sourceStateIsInactive } = await import(join(helperWork, 'SourceSharePanelState.mjs'));
  for (const state of ['idle', 'closed', 'error', 'canceled', 'stopped', 'interrupted',
    'stopped_by_call', 'stopped_by_user_switches', 'background']) {
    assert.equal(sourceStateIsInactive(state), true, `terminal state remains active: ${state}`);
  }
  assert.equal(sourceStateIsInactive('closing'), false, 'closing must remain active during recovery');
  assert.equal(sourceStateIsInactive('presenting'), false, 'presenting must remain active');
} finally {
  rmSync(helperWork, { recursive: true, force: true });
}

assert.match(owner, /backgroundTask\.start\(\)/);
assert.match(owner, /await this\.backgroundTask\?\.stop\(\)/);
assert.match(owner, /stopCompletion: Promise<void> \| null/);
assert.match(owner, /if \(pendingStop !== null\) \{ await pendingStop; \}/);
assert.match(owner, /private async completeStop\(\)/);
assert.match(owner, /if \(event\.state === 'started' && this\.backgroundTask !== null\)/);
const ownerStopOrder = owner.indexOf('async stop()');
const captureStopOrder = owner.indexOf('sc.stopSourceCapture()', ownerStopOrder);
const leaseStopOrder = owner.indexOf('await this.backgroundTask?.stop()', ownerStopOrder);
assert.ok(ownerStopOrder >= 0 && captureStopOrder > ownerStopOrder && leaseStopOrder > captureStopOrder,
  'capture must stop before its background lease is released');
assert.match(owner, /const captureEpoch: number = this\.streamEpoch/);
assert.match(owner, /this\.streamEpoch === captureEpoch/);
assert.match(owner, /后台屏幕共享不可用，已停止共享/);
assert.match(backgroundOwner, /ContinuousTaskRequest/);
assert.match(backgroundOwner, /MODE_AUDIO_RECORDING/);
assert.match(backgroundOwner, /continuousTaskId/);
assert.match(backgroundOwner, /stopBackgroundRunning\(this\.context, taskId\)/);
assert.match(backgroundOwner, /continuousTaskCancel/);

// Execute the actual platform lease owner with a fake OS API. This covers the real callback path:
// acquiring a lease does not stop Source, explicit terminal teardown releases its id, and an OS
// cancellation calls the Source cleanup callback. No capability or protocol behavior is mocked.
const backgroundWork = mkdtempSync(join(tmpdir(), 'sc-harmony-source-background-'));
try {
  writeRuntimeModule(join(backgroundWork, 'BackgroundTasksKit.mjs'), `
export const state = { requests: [], stops: [], callback: null, nextId: 41 };
export class ContinuousTaskRequest {
  backgroundTaskModes = []; wantAgent = null; continuousTaskId = -1;
}
export const backgroundTaskManager = {
  ContinuousTaskRequest,
  BackgroundTaskMode: { MODE_AUDIO_RECORDING: 3 },
  on: (_type, callback) => { state.callback = callback; },
  off: (_type, callback) => { if (state.callback === callback) state.callback = null; },
  startBackgroundRunning: async (_context, request) => {
    state.requests.push(request); return { notificationId: 1, continuousTaskId: state.nextId++ };
  },
  stopBackgroundRunning: async (_context, id) => { state.stops.push(id ?? null); },
};
`);
  writeRuntimeModule(join(backgroundWork, 'AbilityKit.mjs'), `
export const common = {};
export type Want = { bundleName: string; abilityName: string; parameters?: Record<string, Object> };
export type WantAgent = { info: WantAgentInfo };
export type WantAgentInfo = { wants: Want[]; operationType: number; requestCode: number; wantAgentFlags: number[] };
export const wantAgent = {
  OperationType: { START_ABILITY: 1 }, WantAgentFlags: { UPDATE_PRESENT_FLAG: 1 },
  getWantAgent: async (info) => ({ info }),
};
`);
  const ownerSource = backgroundOwner
    .replaceAll("'@kit.BackgroundTasksKit'", "'./BackgroundTasksKit.mjs'")
    .replaceAll("'@kit.AbilityKit'", "'./AbilityKit.mjs'");
  writeRuntimeModule(join(backgroundWork, 'SourceBackgroundTaskOwner.mjs'), ownerSource);
  const fake = await import(join(backgroundWork, 'BackgroundTasksKit.mjs'));
  const { SourceBackgroundTaskOwner } = await import(join(backgroundWork, 'SourceBackgroundTaskOwner.mjs'));
  let cleanupCalls = 0;
  const lease = new SourceBackgroundTaskOwner(
    { abilityInfo: { bundleName: 'com.superconnect.pad' } },
    () => { cleanupCalls += 1; },
  );
  assert.equal(await lease.start(), true);
  assert.equal(fake.state.stops.length, 0, 'lease acquisition must not stop active Source');
  const firstTaskId = 41;
  await lease.stop();
  assert.deepEqual(fake.state.stops, [firstTaskId], 'terminal Source stop must release exact lease id');
  assert.equal(cleanupCalls, 0);
  assert.equal(await lease.start(), true);
  const secondTaskId = 42;
  fake.state.callback({ id: secondTaskId, reason: 2 });
  assert.equal(cleanupCalls, 1, 'OS lease cancellation must trigger Source cleanup');
} finally {
  rmSync(backgroundWork, { recursive: true, force: true });
}

// Exercise the real SourceConnectionOwner stop/start serialization with a delayed OS lease stop.
// The second dial/session cannot begin until the first capture, lease, socket and Ready waiter
// are fully closed; a subsequent OS cancellation still reaches the new owner.
const sourceOwnerWork = mkdtempSync(join(tmpdir(), 'sc-harmony-source-owner-stop-race-'));
try {
  writeRuntimeModule(join(sourceOwnerWork, 'Superconnect.mjs'), `
export const state = { capture: null, registered: null, starts: 0, stops: 0, throwOnStart: false };
const sc = {
  startSourceCapture: (_width, _height, generation, callback) => {
    // Mirror ensureThreadsafeCallback in SourceCaptureNapi.cpp. Registration is
    // process-wide, while the workspace disposes and replaces AppEnvironment.
    if (state.registered && state.registered !== callback) return -1002;
    state.registered = callback;
    state.starts += 1; state.capture = { generation, callback };
    if (state.throwOnStart) throw new Error('binding failed after allocating the picker');
    return 0;
  },
  stopSourceCapture: () => { state.stops += 1; state.capture = null; },
  requestSourceKeyframe: () => true,
};
export default sc;
`);
  writeRuntimeModule(join(sourceOwnerWork, 'CoreCapabilityContract.mjs'), `
export const CAPABILITY_MEDIA_HOST = 1; export const CAPABILITY_PROJECTION_MIRROR = 2;
export const CAPABILITY_TRANSPORT_TCP = 4;
`);
  writeRuntimeModule(join(sourceOwnerWork, 'CoreCapabilityIntentV2Contract.mjs'), `
export const INTENT_INPUT_VIEW_ONLY_BIT = 1; export const INTENT_ROLE_SOURCE_BIT = 2;
export const INTENT_SINK_WINDOWED_BIT = 4; export const INTENT_SOURCE_MIRROR_BIT = 8;
export const INTENT_TOPOLOGY_DIRECT_BIT = 16; export const INTENT_TRANSPORT_RELIABLE_BIT = 32;
`);
  writeRuntimeModule(join(sourceOwnerWork, 'CapabilityIntentProfileV2WireCodec.mjs'), `
export class ProductCapabilityProfileV2 { static create(value) { return value; } }
`);
  writeRuntimeModule(join(sourceOwnerWork, 'CoreSessionContract.mjs'), `
export const CoreSessionSide = { Initiator: 1, Responder: 2 };
export const CoreSessionMediaRole = { Host: 1, Receiver: 2 };
`);
  writeRuntimeModule(join(sourceOwnerWork, 'SourceVideoWorkQueue.mjs'), workQueue);
  const { SourceVideoWorkQueue } = await import(join(sourceOwnerWork, 'SourceVideoWorkQueue.mjs'));
  let staleInvocations = 0;
  const retiredBytes = new Uint8Array([1, 2, 3]);
  const retiredQueue = new SourceVideoWorkQueue(
    async () => { staleInvocations++; }, () => { staleInvocations++; });
  retiredQueue.enqueue({ bytes: retiredBytes, generation: 1, ptsUs: 1, keyframe: true });
  retiredQueue.close();
  await new Promise(resolve => setImmediate(resolve));
  assert.equal(staleInvocations, 0, 'queue dispatched after retirement');
  assert.deepEqual(retiredBytes, new Uint8Array(3));
  let finishFailure = null;
  const pendingBytes = new Uint8Array([4, 5, 6]);
  const pendingQueue = new SourceVideoWorkQueue(
    () => new Promise((_, reject) => { finishFailure = reject; }), () => { staleInvocations++; });
  pendingQueue.enqueue({ bytes: pendingBytes, generation: 1, ptsUs: 1, keyframe: true });
  await Promise.resolve();
  pendingQueue.close();
  finishFailure(new Error('retired source send completed late'));
  await new Promise(resolve => setImmediate(resolve));
  assert.equal(staleInvocations, 0, 'retired writer failure reached the new session');
  assert.deepEqual(pendingBytes, new Uint8Array(3));
  writeRuntimeModule(join(sourceOwnerWork, 'SourceNetworkPathOwner.mjs'), `
export class SourceNetworkPathOwner { constructor(_hooks) {} start() { return true; } stop() {} }
`);
  writeRuntimeModule(join(sourceOwnerWork, 'SourceRecoveryRuntime.mjs'), `
export const SourceConnectionFailure = { NetworkDown: 1, NetworkUnreachable: 2 };
`);
  writeRuntimeModule(join(sourceOwnerWork, 'RecoveryAnchorTransaction.mjs'), `
export const KeyframeRequestReason = { ReceiverRequest: 1 };
`);
  writeRuntimeModule(join(sourceOwnerWork, 'SourceRecoveryDriver.mjs'), `
export const SourceConnectionFailure = { NetworkDown: 1, NetworkUnreachable: 2 };
export class SourceConnectionRecoveryDriver {
  constructor(hooks) { this.hooks = hooks; }
  start(endpoint) { this.hooks.dial(1, endpoint); }
  dialSucceeded(attempt) { this.hooks.connected(attempt); }
  stop() {}
  connectionLost() {}
}
export class SourceMediaRecoveryDriver {
  constructor() {}
  setPeerSupportsRecovery() {}
  close() {}
  requested() {}
  needsAnchor() { return false; }
  prepare() { return null; }
  localSubmitted() {}
  receiverAccepted() {}
  receiverOutput() {}
}
`);
  writeRuntimeModule(join(sourceOwnerWork, 'SourceTcpSocketOwner.mjs'), `
export const state = { dials: 0, closes: 0, delayClose: false, closeResolvers: [] };
export class SourceTcpSocketOwner {
  constructor(hooks) { this.hooks = hooks; }
  async connect() { state.dials += 1; await Promise.resolve(); this.hooks.connected(); }
  send() {}
  sendCompleted() { return Promise.resolve(); }
  sendMedia() { return Promise.resolve(); }
  close() {
    state.closes += 1;
    return state.delayClose
      ? new Promise((resolve) => state.closeResolvers.push(resolve))
      : Promise.resolve();
  }
}
`);
  writeRuntimeModule(join(sourceOwnerWork, 'Session.mjs'), `
export const state = { sessions: 0, disposed: 0, configResolvers: [], delayConfig: false, received: 0 };
export class Session {
  constructor(_send, _sendCompleted, _log, _side, _role, _sendMedia) {
    state.sessions += 1; this.ready = false; this.disposed = false;
    queueMicrotask(() => { this.ready = true; this.onSessionReady?.(); });
  }
  setAuthGate() {} setCapabilityAuthorization() {} setCapabilityIntentProductProfile() {}
  setOwnerId() {} setClientLocalhost() {}
  isSourceReady() { return this.ready && !this.disposed; }
  peerMediaRecoveryVersion() { return 0; }
  sendSourceVideoConfig() {
    return state.delayConfig ? new Promise(resolve => state.configResolvers.push(resolve)) : Promise.resolve(true);
  }
  onBytes() { state.received += 1; }
  sendVideoAccessUnit() { return Promise.resolve(true); }
  sendSourceRecoveryAnchorAndVideo() { return Promise.resolve(true); }
  dispose() { this.disposed = true; state.disposed += 1; }
}
`);
  writeRuntimeModule(join(sourceOwnerWork, 'BackgroundTasksKit.mjs'), `
export const state = { requests: [], stops: [], callback: null, nextId: 41,
  stopResolvers: [] };
export class ContinuousTaskRequest {
  backgroundTaskModes = []; wantAgent = null; continuousTaskId = -1;
}
export const backgroundTaskManager = {
  ContinuousTaskRequest,
  BackgroundTaskMode: { MODE_AUDIO_RECORDING: 3 },
  on: (_type, callback) => { state.callback = callback; },
  off: (_type, callback) => { if (state.callback === callback) state.callback = null; },
  startBackgroundRunning: async (_context, request) => {
    state.requests.push(request); return { notificationId: 1, continuousTaskId: state.nextId++ };
  },
  stopBackgroundRunning: async (_context, id) => {
    state.stops.push(id ?? null);
    await new Promise((resolve) => state.stopResolvers.push(resolve));
  },
};
`);
  writeRuntimeModule(join(sourceOwnerWork, 'AbilityKit.mjs'), `
export const common = {};
export type Want = { bundleName: string; abilityName: string; parameters?: Record<string, Object> };
export type WantAgent = { info: WantAgentInfo };
export type WantAgentInfo = { wants: Want[]; operationType: number; requestCode: number; wantAgentFlags: number[] };
export const wantAgent = {
  OperationType: { START_ABILITY: 1 }, WantAgentFlags: { UPDATE_PRESENT_FLAG: 1 },
  getWantAgent: async (info) => ({ info }),
};
`);
  const replacement = (source) => source
    .replaceAll("'libsuperconnect.so'", "'./Superconnect.mjs'")
    .replaceAll("'../../../session/CoreCapabilityContract'", "'./CoreCapabilityContract.mjs'")
    .replaceAll("'../../../session/CoreCapabilityIntentV2Contract'", "'./CoreCapabilityIntentV2Contract.mjs'")
    .replaceAll("'../../../session/CapabilityIntentProfileV2WireCodec'", "'./CapabilityIntentProfileV2WireCodec.mjs'")
    .replaceAll("'../../../session/Session'", "'./Session.mjs'")
    .replaceAll("'../../../session/CoreSessionContract'", "'./CoreSessionContract.mjs'")
    .replaceAll("'../../../transport/SourceTcpSocketOwner'", "'./SourceTcpSocketOwner.mjs'")
    .replaceAll("'../SourceVideoWorkQueue'", "'./SourceVideoWorkQueue.mjs'")
    .replaceAll("'./SourceRecoveryDriver'", "'./SourceRecoveryDriver.mjs'")
    .replaceAll("'./SourceNetworkPathOwner'", "'./SourceNetworkPathOwner.mjs'")
    .replaceAll("'../../SourceBackgroundTaskOwner'", "'./SourceBackgroundTaskOwner.mjs'")
    .replaceAll("'../../../session/SourceRecoveryRuntime'", "'./SourceRecoveryRuntime.mjs'")
    .replaceAll("'../RecoveryAnchorTransaction'", "'./RecoveryAnchorTransaction.mjs'");
  writeRuntimeModule(join(sourceOwnerWork, 'SourceBackgroundTaskOwner.mjs'),
    backgroundOwner.replaceAll("'@kit.BackgroundTasksKit'", "'./BackgroundTasksKit.mjs'")
      .replaceAll("'@kit.AbilityKit'", "'./AbilityKit.mjs'"));
  writeRuntimeModule(join(sourceOwnerWork, 'SourceConnectionOwner.mjs'), replacement(owner));
  const fakeSc = await import(join(sourceOwnerWork, 'Superconnect.mjs'));
  const fakeSocket = await import(join(sourceOwnerWork, 'SourceTcpSocketOwner.mjs'));
  const fakeSession = await import(join(sourceOwnerWork, 'Session.mjs'));
  const fakeBackground = await import(join(sourceOwnerWork, 'BackgroundTasksKit.mjs'));
  const { SourceBackgroundTaskOwner } = await import(join(sourceOwnerWork, 'SourceBackgroundTaskOwner.mjs'));
  const { SourceConnectionOwner } = await import(join(sourceOwnerWork, 'SourceConnectionOwner.mjs'));
  const statuses = [];
  let ownerInstance = null;
  let osCancelCleanup = null;
  const background = new SourceBackgroundTaskOwner(
    { abilityInfo: { bundleName: 'com.superconnect.pad' } },
    () => { osCancelCleanup = ownerInstance?.stop() ?? Promise.resolve(); },
  );
  ownerInstance = new SourceConnectionOwner(
    {}, { status: (state) => statuses.push(state), log: () => {} }, background);
  assert.equal(await ownerInstance.start('192.0.2.10', 8888, 1920, 1080), true);
  const firstCapture = fakeSc.state.capture;
  firstCapture.callback({ type: 'state', generation: firstCapture.generation, state: 'started', code: 0 });
  await Promise.resolve(); await Promise.resolve();
  assert.equal(fakeBackground.state.requests.length, 1);
  const oldStop = ownerInstance.stop();
  await Promise.resolve();
  assert.equal(fakeSc.state.stops, 1, 'capture must stop while lease release is pending');
  const newStart = ownerInstance.start('192.0.2.11', 8888, 1920, 1080);
  await Promise.resolve();
  assert.equal(fakeSocket.state.dials, 1, 'new start must await old stop completion');
  assert.equal(fakeBackground.state.requests.length, 1, 'new lease must await old stop completion');
  fakeBackground.state.stopResolvers.shift()();
  await oldStop;
  assert.equal(await newStart, true);
  assert.equal(fakeSocket.state.dials, 2, 'new session must dial after old cleanup');
  assert.equal(fakeSession.state.disposed, 1, 'old session disposed before replacement');
  const secondCapture = fakeSc.state.capture;
  secondCapture.callback({ type: 'state', generation: secondCapture.generation, state: 'started', code: 0 });
  await Promise.resolve(); await Promise.resolve();
  fakeBackground.state.callback({ id: 42, reason: 2 });
  await osCancelCleanup;
  assert.equal(fakeSc.state.stops, 2, 'OS cancellation must clean the replacement capture');
  assert.equal(fakeSession.state.disposed, 2, 'OS cancellation must clean the replacement session');

  // A retry can install its next socket before the previous native close Promise settles. Every
  // close call must detach the socket it observed immediately and enqueue that exact resource;
  // merely awaiting the first Promise would leave the retry socket alive after Stop.
  const raceOwner = new SourceConnectionOwner(
    {}, { status: () => {}, log: () => {} }, null);
  assert.equal(await raceOwner.start('192.0.2.20', 8888, 1920, 1080), true,
    'new AppEnvironment must retain the native callback object across roles');
  fakeSocket.state.delayClose = true;
  const closesBeforeRace = fakeSocket.state.closes;
  const firstTransportClose = raceOwner.closeTransport();
  await Promise.resolve();
  raceOwner.openAttempt(77, { address: '192.0.2.21', port: 8888 });
  await Promise.resolve();
  const secondTransportClose = raceOwner.closeTransport();
  assert.equal(fakeSocket.state.closes, closesBeforeRace + 1,
    'retry close must wait behind the old native socket close');
  fakeSocket.state.closeResolvers.shift()();
  await Promise.resolve(); await Promise.resolve();
  assert.equal(fakeSocket.state.closes, closesBeforeRace + 2,
    'queued retry socket must close after the old native close settles');
  fakeSocket.state.closeResolvers.shift()();
  await Promise.all([firstTransportClose, secondTransportClose]);
  fakeSocket.state.delayClose = false;
  await raceOwner.stop();

  // Native video_config completion can arrive well after Stop and a fresh authenticated dial.
  // The old completion must never reopen the picker or close the replacement.
  const events = [];
  const lifecycle = new SourceConnectionOwner(
    {}, { status: (state, detail) => events.push({ state, detail }), log: () => {} }, null);
  fakeSession.state.delayConfig = true;
  const delayed = lifecycle.start('192.0.2.30', 8888, 1080, 1920);
  await new Promise(resolve => setImmediate(resolve));
  assert.equal(fakeSession.state.configResolvers.length, 1);
  const retiredSocket = lifecycle.socket;
  const retiredSession = lifecycle.session;
  const beforeStop = fakeSc.state.starts;
  await lifecycle.stop();
  fakeSession.state.configResolvers.shift()(true);
  assert.equal(await delayed, false, 'a late video_config completion cannot authorize capture');
  assert.equal(fakeSc.state.starts, beforeStop, 'the picker was reopened after Stop');

  fakeSession.state.delayConfig = false;
  assert.equal(await lifecycle.start('192.0.2.31', 8888, 1920, 1080), true);
  const activeCapture = fakeSc.state.capture;
  const currentSession = lifecycle.session;
  const receivedBefore = fakeSession.state.received;
  const beforeLateCallbacks = events.length;
  retiredSocket.hooks.bytes(new Uint8Array([1, 2, 3]));
  retiredSocket.hooks.connected();
  retiredSession.onSessionReady();
  retiredSession.onCloseRequested();
  assert.equal(lifecycle.session, currentSession);
  assert.equal(fakeSession.state.received, receivedBefore, 'retired bytes reached the new session');
  assert.equal(events.length, beforeLateCallbacks, 'retired session changed the new screen');
  const staleFrame = new Uint8Array([7, 8, 9]);
  activeCapture.callback({ generation: activeCapture.generation - 1, type: 'video',
    data: staleFrame.buffer, keyframe: false, ptsUs: 1 });
  assert.deepEqual(staleFrame, new Uint8Array(3), 'late video remained in the NAPI buffer');
  const stopsBeforeExpiry = fakeSc.state.stops;
  lifecycle.connectionRecovery.hooks.terminal(1);
  await new Promise(resolve => setImmediate(resolve));
  assert.equal(fakeSc.state.stops, stopsBeforeExpiry + 1, 'recovery expiry left sharing active');
  assert.equal(lifecycle.active, false);
  assert.equal(lifecycle.session, null);
  assert.equal(events.at(-1).state, 'error', 'cleanup overwrote the actionable terminal state');
  const eventCount = events.length;
  activeCapture.callback({ generation: activeCapture.generation, type: 'state', state: 'started', code: 0 });
  assert.equal(events.length, eventCount, 'late capture status changed a stopped session');
  fakeSc.state.throwOnStart = true;
  assert.equal(await lifecycle.start('192.0.2.32', 8888, 1080, 1920), false);
  assert.equal(fakeSc.state.capture, null, 'throwing binding leaked an allocated picker');
  assert.equal(lifecycle.active, false);
  fakeSc.state.throwOnStart = false;
  const next = new SourceConnectionOwner(
    {}, { status: (state, detail) => events.push({ state, detail }), log: () => {} }, null);
  assert.equal(await next.start('192.0.2.33', 8888, 1080, 1920), true);
  const nextCapture = fakeSc.state.capture;
  const currentEvents = events.length;
  assert.equal(nextCapture.callback, activeCapture.callback, 'process callback changed after role switch');
  assert.ok(nextCapture.generation > activeCapture.generation);
  activeCapture.callback({ type: 'state', generation: activeCapture.generation, state: 'error', code: 2 });
  const oldBuffer = new Uint8Array([1, 2, 3]);
  activeCapture.callback({ type: 'video', generation: activeCapture.generation, data: oldBuffer.buffer });
  assert.deepEqual(oldBuffer, new Uint8Array(3));
  assert.equal(events.length, currentEvents);
  assert.equal(next.active, true, 'stale TSFN event stopped the replacement owner');
  await next.stop();
} finally {
  rmSync(sourceOwnerWork, { recursive: true, force: true });
}

// Recovery RED/GREEN contract: a source TCP interruption and a receiver keyframe request both
// enter the canonical Rust reducers; no retry or media-anchor decision is owned by ad-hoc timers.
assert.match(owner, /SourceConnectionRecoveryDriver/);
assert.match(owner, /SourceNetworkPathOwner/);
assert.match(owner, /SourceMediaRecoveryDriver/);
assert.match(owner, /setPeerSupportsRecovery\(/);
assert.match(owner, /session\.peerMediaRecoveryVersion\(\) === 1/);
assert.match(owner, /connectionRecovery\?\.connectionLost/);
assert.match(owner, /mediaRecovery\.requested\(\)/);
assert.match(owner, /mediaRecovery\?\.prepare\(sourceFrameID\)/);
assert.match(sessionSource, /onKeyframeRequested/);
assert.match(sessionSource, /onRecoveryAnchorAccepted/);
assert.match(sessionSource, /onRecoveryAnchorOutput/);
assert.match(sessionSource, /sendSourceRecoveryAnchorAndVideo/);
assert.match(sessionSource, /peerMediaRecoveryVersion/);
assert.match(mediaSender, /sendSourceRecoveryAnchorAndVideo/);
assert.match(mediaSender, /Promise\.all\(\[controlCompletion, mediaCompletion\]\)/);
assert.match(mediaSender, /return Promise\.all\(\[controlCompletion, mediaCompletion\]\)/);
assert.match(controlRouter, /decodeKeyframeRequest/);
assert.match(controlRouter, /decodeRecoveryControl/);
assert.match(recoveryDriver, /runtime\.endpointObserved/);
assert.match(recoveryDriver, /pathChanged\(generation, available, defaultRouteReady\)/);
assert.match(recoveryDriver, /runtime\.dialFailed/);
assert.match(recoveryDriver, /runtime\.connectionLost/);
assert.match(recoveryDriver, /runtime\.timerFired/);
assert.match(recoveryDriver, /runtime\.anchorPrepared/);
assert.match(recoveryDriver, /runtime\.localSubmitted/);
assert.match(recoveryDriver, /runtime\.receiverOutput/);
assert.match(recoveryDriver, /peerSupportsRecovery/);
assert.match(recoveryDriver, /hooks\.requestKeyframe\(0\)/);
assert.match(recoveryDriver, /if \(!this\.peerSupportsRecovery\)/);
assert.match(recoveryDriver, /return state === 2;/);
assert.doesNotMatch(recoveryDriver, /pathChanged\(1, true, true\)/);
assert.match(recoveryDriver, /receiverAccepted\([\s\S]*identity\.generationHi/);
assert.match(recoveryDriver, /receiverOutput\([\s\S]*identity\.generationHi/);
assert.match(recoveryDriver, /runtime\.receiverAccepted\(generation, recoveryId, identity\.sourceFrameId\)/);
assert.match(recoveryDriver, /runtime\.receiverOutput\(generation, recoveryId, identity\.sourceFrameId\)/);
assert.doesNotMatch(recoveryDriver, /runtime\.receiverAccepted\(\s*this\.generation/);
assert.doesNotMatch(recoveryDriver, /runtime\.receiverOutput\(\s*this\.generation/);
assert.match(recoveryRuntime, /return this\.apply\(3, 0, generation, endpoint\)/);
assert.doesNotMatch(recoveryRuntime, /return this\.apply\(3, 0, 0, endpoint, generation\)/);
assert.match(recoveryRuntime, /coreConnectionRecoveryNew/);
assert.match(networkPath, /connection\.createNetConnection/);
assert.match(networkPath, /connection\.getDefaultNetSync/);
assert.match(networkPath, /netAvailable/);
assert.match(networkPath, /netLost/);
assert.match(networkPath, /netUnavailable/);
assert.match(recoveryRuntime, /coreMediaRecoveryNew/);
assert.match(recoveryNative, /sc_connection_recovery_apply_v1/);
assert.match(mediaNative, /sc_media_recovery_apply_v1/);
assert.match(recoveryNapi, /coreConnectionRecoveryApply/);
assert.match(mediaNapi, /coreMediaRecoveryApply/);
assert.match(nativeInit, /RegisterCoreConnectionRecoveryNapi\(env, exports\)/);
assert.match(nativeCmake, /CoreConnectionRecoveryActiveBridge\.cpp/);
assert.match(nativeCmake, /--undefined=sc_harmony_connection_recovery_active_marker_v1/);
assert.match(connectionFixture, /ConnectionOwner/);
assert.match(mediaFixture, /MediaOwner/);

for (const forbidden of ['source=true', 'capabilityMatrix', 'CoreRecordRuntime', 'JSON\.parse']) {
  assert.doesNotMatch(owner + sessionSource + effects, new RegExp(forbidden, 'i'),
    `source composition contains forbidden authority: ${forbidden}`);
}

process.stdout.write('PASS: Harmony canonical source session composition and ordered loopback contract\n');
