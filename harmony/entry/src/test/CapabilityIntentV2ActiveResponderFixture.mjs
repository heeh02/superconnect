#!/usr/bin/env node
import assert from 'node:assert/strict';
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));
const source = join(here, '..', 'main', 'ets', 'session');
const work = mkdtempSync(join(tmpdir(), 'sc-harmony-intent-v2-active-'));

const rewrite = (name, replacements) => {
  let text = readFileSync(join(source, `${name}.ets`), 'utf8');
  for (const [from, to] of replacements) text = text.replaceAll(from, to);
  writeFileSync(join(work, `${name}.ts`), text);
};

try {
  for (const name of ['CoreCapabilityContract', 'CoreCapabilityIntentV2Contract'])
    writeFileSync(join(work, `${name}.ts`), readFileSync(join(source, `${name}.ets`), 'utf8'));
  writeFileSync(join(work, 'SessionWireContract.ts'),
    'export interface ControlMsg { type: string; [key: string]: unknown; }\n' +
    'export type LogFn = (value: string) => void;\n');
  writeFileSync(join(work, 'FakeIntentV2Napi.ts'), `
export interface CoreCapabilityIntentV2Handle { readonly marker: never; }
export const configs = []; export const events = []; export let freed = 0;
const readU64 = (view, offset) => view.getUint32(offset, true) +
  view.getUint32(offset + 4, true) * 4294967296;
const writeU64 = (view, offset, value) => { const high = Math.floor(value / 4294967296);
  view.setUint32(offset, value - high * 4294967296, true); view.setUint32(offset + 4, high, true); };
const effect = (handle, kind) => { const raw = new Uint8Array(72);
  const view = new DataView(raw.buffer); const config = new DataView(handle.config.buffer);
  view.setUint32(0, 72, true); view.setUint32(4, 2, true);
  writeU64(view, 8, readU64(config, 8)); view.setUint8(38, kind);
  const role = config.getUint8(34), source = config.getUint8(35), sink = config.getUint8(36);
  const input = config.getUint8(37), transport = config.getUint8(38), topology = config.getUint8(39);
  if (kind <= 3) { view.setUint16(32, 2, true); view.setUint8(40, 1); view.setUint8(41, 2); }
  if (kind === 4 || kind === 5) { view.setUint8(42, role); view.setUint8(43, 1);
    view.setUint8(46, 1); }
  if (kind <= 5) { view.setUint8(44, source); view.setUint8(45, transport);
    view.setUint8(48, role); view.setUint8(49, source); view.setUint8(50, sink);
    view.setUint8(51, input); view.setUint8(52, transport); view.setUint8(53, topology); }
  return raw; };
const batch = (...records) => { const raw = new Uint8Array(records.length * 72);
  records.forEach((record, index) => raw.set(record, index * 72)); return raw; };
export default {
  coreCapabilityIntentV2AbiVersion: () => 2,
  coreCapabilityIntentV2New: (config) => { const handle = { config: config.slice() };
    configs.push(handle.config); return handle; },
  coreCapabilityIntentV2Apply: (handle, event) => { events.push(event.slice());
    const kind = event[18]; if (kind === 2) return batch(effect(handle, 2));
    if (kind === 4) return batch(effect(handle, 4), effect(handle, 5));
    return new Uint8Array(); },
  coreCapabilityIntentV2Snapshot: () => new Uint8Array(64),
  coreCapabilityIntentV2Free: () => { freed += 1; },
  coreCapabilityIntentV2WireEncode: raw => raw.length === 40 ? raw.slice() : null,
  coreCapabilityIntentV2WireDecode: raw => raw.length === 40 ? raw.slice() : null,
  coreCapabilityIntentV2ProfileWireEncode: raw => raw.length === 32 ? raw.slice() : null,
  coreCapabilityIntentV2ProfileWireDecode: raw => raw.length === 32 ? raw.slice() : null,
};
`);
  rewrite('CoreCapabilityIntentV2Runtime', [
    ["from 'libsuperconnect.so'", "from './FakeIntentV2Napi.ts'"],
    ["from './CoreCapabilityIntentV2Contract'", "from './CoreCapabilityIntentV2Contract.ts'"],
  ]);
  rewrite('CapabilityIntentProfileV2WireCodec', [
    ["from 'libsuperconnect.so'", "from './FakeIntentV2Napi.ts'"],
    ["from './CoreCapabilityIntentV2Contract'", "from './CoreCapabilityIntentV2Contract.ts'"],
  ]);
  rewrite('CapabilityIntentV2WireCodec', [
    ["from 'libsuperconnect.so'", "from './FakeIntentV2Napi.ts'"],
    ["from './CoreCapabilityIntentV2Contract'", "from './CoreCapabilityIntentV2Contract.ts'"],
  ]);
  rewrite('SessionCapabilityIntentV2Driver', [
    ["from './CoreCapabilityIntentV2Contract'", "from './CoreCapabilityIntentV2Contract.ts'"],
    ["from './CoreCapabilityIntentV2Runtime'", "from './CoreCapabilityIntentV2Runtime.ts'"],
    ["from './CapabilityIntentProfileV2WireCodec'", "from './CapabilityIntentProfileV2WireCodec.ts'"],
    ["from './CapabilityIntentV2WireCodec'", "from './CapabilityIntentV2WireCodec.ts'"],
    ["from './SessionWireContract'", "from './SessionWireContract.ts'"],
  ]);
  writeFileSync(join(work, 'FakeCapabilityRuntime.ts'), `
export const opened = []; export const applied = [];
export class CoreCapabilityRuntime { constructor(config) { opened.push(config); }
  isAvailable() { return true; } apply(event) { applied.push(event); return []; } dispose() {} }
`);
  writeFileSync(join(work, 'FakeCapabilityWireRuntime.ts'), `
export const decodeCapabilityWire = () => null;
export const encodeCapabilityWire = () => null;
`);
  writeFileSync(join(work, 'FakeIntentDriver.ts'), `
export const begins = []; export const profiles = []; export const transactions = [];
export class SessionCapabilityIntentV2Driver { constructor() {}
  begin(value) { begins.push(value); } receiveProfile(value) { profiles.push(value); }
  receiveTransaction(value) { transactions.push(value); } rejectLegacyMix() {}
  dispose() {} }
`);
  rewrite('SessionCapabilityDriver', [
    ["from './CoreCapabilityContract'", "from './CoreCapabilityContract.ts'"],
    ["from './CoreCapabilityRuntime'", "from './FakeCapabilityRuntime.ts'"],
    ["from './CapabilityWireRuntime'", "from './FakeCapabilityWireRuntime.ts'"],
    ["from './CapabilityIntentProfileV2WireCodec'", "from './CapabilityIntentProfileV2WireCodec.ts'"],
    ["from './SessionCapabilityIntentV2Driver'", "from './FakeIntentDriver.ts'"],
    ["from './SessionWireContract'", "from './SessionWireContract.ts'"],
  ]);

  const v2 = await import(join(work, 'CoreCapabilityIntentV2Contract.ts'));
  const profiles = await import(join(work, 'CapabilityIntentProfileV2WireCodec.ts'));
  const transactions = await import(join(work, 'CapabilityIntentV2WireCodec.ts'));
  const drivers = await import(join(work, 'SessionCapabilityIntentV2Driver.ts'));
  const fake = await import(join(work, 'FakeIntentV2Napi.ts'));
  const capability = await import(join(work, 'CoreCapabilityContract.ts'));
  const pathDrivers = await import(join(work, 'SessionCapabilityDriver.ts'));
  const fakeLegacy = await import(join(work, 'FakeCapabilityRuntime.ts'));
  const fakeIntent = await import(join(work, 'FakeIntentDriver.ts'));

  const product = (roleBits, sourceBits, transportBits) => {
    const value = profiles.ProductCapabilityProfileV2.create({ localRoleBits: roleBits,
      sourceTopologyBits: sourceBits, sinkPresentationBits: v2.INTENT_SINK_WINDOWED_BIT,
      inputPolicyBits: v2.INTENT_INPUT_VIEW_ONLY_BIT + v2.INTENT_INPUT_REMOTE_CONTROL_BIT,
      transportPreferenceBits: transportBits, topologyBits: v2.INTENT_TOPOLOGY_DIRECT_BIT });
    assert.notEqual(value, null); return value;
  };
  const sourceProduct = product(v2.INTENT_ROLE_SOURCE_BIT,
    v2.INTENT_SOURCE_EXTEND_BIT + v2.INTENT_SOURCE_MIRROR_BIT,
    v2.INTENT_TRANSPORT_RELIABLE_BIT + v2.INTENT_TRANSPORT_LOWEST_LATENCY_BIT);
  const extendProduct = product(v2.INTENT_ROLE_SINK_BIT, v2.INTENT_SOURCE_EXTEND_BIT,
    v2.INTENT_TRANSPORT_RELIABLE_BIT);
  const multiModeProduct = product(v2.INTENT_ROLE_SINK_BIT,
    v2.INTENT_SOURCE_EXTEND_BIT + v2.INTENT_SOURCE_MIRROR_BIT + v2.INTENT_SOURCE_PRIMARY_BIT,
    v2.INTENT_TRANSPORT_RELIABLE_BIT + v2.INTENT_TRANSPORT_LOWEST_LATENCY_BIT);
  const profileWire = (generation, role, profile) =>
    profiles.encodeCapabilityIntentProfileV2({ generation: BigInt(generation), schemaVersion: 2,
      senderRole: role, productProfile: profile });
  const transactionWire = (kind, generation, policy = v2.CoreIntentV2Input.RemoteControl) =>
    transactions.encodeCapabilityIntentV2({ kind,
    generation: BigInt(generation), negotiationVersion: 2,
    offererRole: v2.CoreIntentV2Role.Source, selectorRole: v2.CoreIntentV2Role.Sink,
    projection: v2.CoreIntentV2Source.Extend, transport: v2.CoreIntentV2Transport.Reliable,
    localRole: kind === v2.CoreIntentV2MessageKind.Offer ?
      v2.CoreIntentV2Role.Source : v2.CoreIntentV2Role.Sink,
    sourceTopology: v2.CoreIntentV2Source.Extend,
    sinkPresentation: v2.CoreIntentV2Sink.Windowed,
    inputPolicy: policy,
    transportPreference: v2.CoreIntentV2Transport.Reliable,
    topology: v2.CoreIntentV2Topology.Direct });

  for (const kind of [v2.CoreIntentV2MessageKind.Offer,
    v2.CoreIntentV2MessageKind.Selection, v2.CoreIntentV2MessageKind.Commit]) {
    const maximum = transactions.decodeCapabilityIntentV2(
      transactionWire(kind, 0xffffffffffffffffn));
    assert.equal(maximum.kind, kind); assert.equal(maximum.generation, 0xffffffffffffffffn);
  }
  assert.equal(transactionWire(v2.CoreIntentV2MessageKind.Offer, 0n), null);
  assert.equal(transactions.decodeCapabilityIntentV2(new Uint8Array(39)), null);
  assert.equal(transactions.decodeCapabilityIntentV2(new Uint8Array(1025)), null);
  assert.equal(profileWire(0n, v2.CoreIntentV2Role.Source, sourceProduct), null);
  const maximumProfile = profiles.decodeCapabilityIntentProfileV2(
    profileWire(0xffffffffffffffffn, v2.CoreIntentV2Role.Source, sourceProduct));
  assert.equal(maximumProfile.generation, 0xffffffffffffffffn);
  const mutateProfile = (mask, role = v2.CoreIntentV2Role.Source) => {
    const raw = profileWire(91, v2.CoreIntentV2Role.Source, sourceProduct).slice();
    const view = new DataView(raw.buffer); const bits = BigInt(view.getUint32(16, true)) |
      (BigInt(view.getUint32(20, true)) << 32n); const next = bits & ~BigInt(mask);
    view.setUint32(16, Number(next & 0xffffffffn), true);
    view.setUint32(20, Number(next >> 32n), true); view.setUint8(24, role); return raw; };
  for (const mask of [v2.INTENT_ROLE_MASK, v2.INTENT_SOURCE_MASK, v2.INTENT_SINK_MASK,
    v2.INTENT_INPUT_MASK, v2.INTENT_TRANSPORT_MASK, v2.INTENT_TOPOLOGY_MASK])
    assert.equal(profiles.decodeCapabilityIntentProfileV2(mutateProfile(mask)), null);
  const unknown = mutateProfile(0); new DataView(unknown.buffer).setUint32(20, 0x80000000, true);
  assert.equal(profiles.decodeCapabilityIntentProfileV2(unknown), null);
  assert.equal(profiles.decodeCapabilityIntentProfileV2(
    mutateProfile(0, v2.CoreIntentV2Role.Sink)), null);
  assert.equal(profiles.decodeCapabilityIntentProfileV2(new Uint8Array(769)), null);

  const sent = [], completed = [], logs = [];
  const driver = new drivers.SessionCapabilityIntentV2Driver(
    value => sent.push(value), (operation, success) => completed.push([operation, success]),
    () => { throw new Error('unexpected post-ready fatal'); }, value => logs.push(value));
  driver.begin({ operation: 7, productProfile: extendProduct,
    sessionLocalRole: v2.CoreIntentV2Role.Sink, sessionIdentityMatches: true });
  driver.receiveProfile(profileWire(91, v2.CoreIntentV2Role.Source, sourceProduct));
  assert.equal(sent.length, 1);
  const sentProfile = profiles.decodeCapabilityIntentProfileV2(sent[0]);
  assert.equal(sentProfile.generation, 91n);
  assert.equal(sentProfile.peerProfile.axes.sourceTopologyBits, v2.INTENT_SOURCE_EXTEND_BIT);
  assert.deepEqual(completed, []);
  driver.receiveTransaction(transactionWire(v2.CoreIntentV2MessageKind.Offer, 91));
  assert.equal(driver.canReturnInput(), false, 'an offer never enables control');
  assert.equal(sent.length, 2);
  assert.equal(transactions.decodeCapabilityIntentV2(sent[1]).kind,
    v2.CoreIntentV2MessageKind.Selection); assert.deepEqual(completed, []);
  driver.receiveTransaction(transactionWire(v2.CoreIntentV2MessageKind.Commit, 91));
  assert.deepEqual(completed, [[7, true]]);
  assert.equal(driver.canReturnInput(), true, 'a matched and committed remote binding permits control');
  driver.dispose();
  assert.equal(driver.canReturnInput(), false, 'disposed session loses control');
  assert.deepEqual(logs, ['Rust capability intent v2 binding committed']);
  const config = new DataView(fake.configs.at(-1).buffer);
  const readU64 = (view, offset) => view.getUint32(offset, true) +
    view.getUint32(offset + 4, true) * 4294967296;
  assert.equal(readU64(config, 8), 91, 'selector adopts offerer generation');
  assert.equal(readU64(config, 16), extendProduct.capabilityBits());
  assert.equal(readU64(config, 24), sourceProduct.capabilityBits());

  const multiMode = profiles.decodeCapabilityIntentProfileV2(
    profileWire(91, v2.CoreIntentV2Role.Sink, multiModeProduct));
  assert.notEqual(multiMode.peerProfile.axes.sourceTopologyBits,
    sentProfile.peerProfile.axes.sourceTopologyBits,
    'different product profiles retain distinct upper bounds');

  const failCase = (profile, first, second = null) => {
    const results = []; const value = new drivers.SessionCapabilityIntentV2Driver(
      () => {}, (operation, success) => results.push([operation, success]), () => {}, () => {});
    value.begin({ operation: 9, productProfile: extendProduct,
      sessionLocalRole: v2.CoreIntentV2Role.Sink, sessionIdentityMatches: true });
    value.receiveProfile(profile); if (first !== null) value.receiveTransaction(first);
    if (second !== null) value.receiveTransaction(second); return results;
  };
  const canonicalProfile = profileWire(91, v2.CoreIntentV2Role.Source, sourceProduct);
  assert.deepEqual(failCase(canonicalProfile,
    transactionWire(v2.CoreIntentV2MessageKind.Offer, 92)), [[9, false]], 'stale generation');
  for (const policy of [v2.CoreIntentV2Input.ViewOnly, v2.CoreIntentV2Input.RequestControl]) {
    const results = [];
    const restricted = new drivers.SessionCapabilityIntentV2Driver(
      () => {}, (op, ok) => results.push([op, ok]), () => {}, () => {});
    restricted.begin({ operation: 8, productProfile: extendProduct,
      sessionLocalRole: v2.CoreIntentV2Role.Sink, sessionIdentityMatches: true });
    restricted.receiveProfile(canonicalProfile);
    restricted.receiveTransaction(transactionWire(v2.CoreIntentV2MessageKind.Offer, 91, policy));
    restricted.receiveTransaction(transactionWire(v2.CoreIntentV2MessageKind.Commit, 91, policy));
    assert.equal(restricted.canReturnInput(), false, 'view-only and pending control cannot send input');
    if (policy === v2.CoreIntentV2Input.ViewOnly) {
      assert.deepEqual(results, [[8, true]], 'view-only media remains available');
    }
    restricted.dispose();
  }
  const fatal = [];
  const retired = new drivers.SessionCapabilityIntentV2Driver(
    () => {}, () => {}, () => fatal.push('retired'), () => {});
  retired.begin({ operation: 12, productProfile: extendProduct,
    sessionLocalRole: v2.CoreIntentV2Role.Sink, sessionIdentityMatches: true });
  retired.receiveProfile(canonicalProfile);
  retired.receiveTransaction(transactionWire(v2.CoreIntentV2MessageKind.Offer, 91));
  retired.receiveTransaction(transactionWire(v2.CoreIntentV2MessageKind.Commit, 91));
  assert.equal(retired.canReturnInput(), true);
  retired.rejectLegacyMix();
  assert.equal(retired.canReturnInput(), false);
  assert.deepEqual(fatal, ['retired']);
  const duplicate = []; const duplicateDriver = new drivers.SessionCapabilityIntentV2Driver(
    () => {}, (operation, success) => duplicate.push([operation, success]), () => {}, () => {});
  duplicateDriver.begin({ operation: 10, productProfile: extendProduct,
    sessionLocalRole: v2.CoreIntentV2Role.Sink, sessionIdentityMatches: true });
  duplicateDriver.receiveProfile(canonicalProfile); duplicateDriver.receiveProfile(canonicalProfile);
  assert.deepEqual(duplicate, [[10, false]], 'duplicate profile');
  assert.deepEqual(failCase(new Uint8Array(31), null), [[9, false]], 'malformed wire');
  assert.deepEqual(failCase(
    profileWire(9007199254740992n, v2.CoreIntentV2Role.Source, sourceProduct), null),
    [[9, false]], 'driver rejects generation above safe reducer range');

  const legacyRequest = (operation, intentVersion) => ({ operation, generation: 44,
    authorizedCapabilities: capability.CAPABILITY_MEDIA_RECEIVER |
      capability.CAPABILITY_PROJECTION_EXTEND | capability.CAPABILITY_TRANSPORT_TCP,
    intentProductProfile: extendProduct, peerVersion: undefined, peerIntentVersion: intentVersion,
    projectionMode: 'extend', sessionLocalRole: capability.CoreCapabilityRole.Receiver,
    sessionIdentityMatches: true });
  const legacy = new pathDrivers.SessionCapabilityDriver(() => {}, () => {}, () => {}, () => {});
  legacy.begin(legacyRequest(20, undefined));
  assert.equal(legacy.canReturnInput(), false, 'legacy capabilities carry no explicit control policy');
  new pathDrivers.SessionCapabilityDriver(() => {}, () => {}, () => {}, () => {})
    .begin(legacyRequest(21, 1));
  assert.equal(fakeLegacy.opened.length, 2, 'missing/non2 intent advertisement remains v1');
  const activePath = new pathDrivers.SessionCapabilityDriver(
    () => {}, () => {}, () => {}, () => {});
  activePath.begin(legacyRequest(22, 2));
  assert.equal(fakeIntent.begins.length, 1, 'both-v2 advertisement selects active v2');
  const mixedResults = [];
  const mixed = new pathDrivers.SessionCapabilityDriver(
    (operation, success) => mixedResults.push([operation, success]), () => {}, () => {},
    () => {});
  mixed.receiveIntentProfile(canonicalProfile); mixed.begin(legacyRequest(23, 1));
  assert.deepEqual(mixedResults, [[23, false]], 'mixed v1/v2 fails closed');
  console.log('PASS: Harmony active v2 responder trace gen=91, stale/duplicate and explicit input policy');
} finally {
  rmSync(work, { recursive: true, force: true });
}
