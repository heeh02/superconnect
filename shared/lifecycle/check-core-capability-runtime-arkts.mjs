#!/usr/bin/env node
import assert from 'node:assert/strict';
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';

const root = new URL('../..', import.meta.url).pathname;
const sourceDir = join(root, 'harmony', 'entry', 'src', 'main', 'ets', 'session');
const temp = mkdtempSync(join(tmpdir(), 'sc-core-capability-arkts-'));

try {
  for (const name of ['CoreCapabilityContract']) {
    writeFileSync(join(temp, `${name}.ts`), readFileSync(join(sourceDir, `${name}.ets`), 'utf8')
      .replaceAll("from './CoreCapabilityContract'", "from './CoreCapabilityContract.ts'"));
  }
  writeFileSync(join(temp, 'FakeCapabilityNapi.ts'), `
export interface CoreCapabilityHandle { readonly marker: never; }
export let observedConfig = new Uint8Array();
export let observedEvent = new Uint8Array();
export let freed = 0;
const record = (kind, fields = {}) => {
  const raw = new Uint8Array(64); const view = new DataView(raw.buffer);
  view.setUint32(0, 64, true); view.setUint32(4, 1, true); view.setUint32(8, 42, true);
  view.setUint8(46, kind); view.setUint8(47, fields.reason ?? 0);
  view.setUint8(49, fields.offerer ?? 0); view.setUint8(50, fields.selector ?? 0);
  view.setUint8(51, fields.local ?? 0); view.setUint8(52, fields.peer ?? 0);
  view.setUint8(55, fields.projection ?? 0); view.setUint8(58, fields.transport ?? 0);
  view.setUint8(59, fields.negotiated ?? 0); view.setUint16(40, fields.version ?? 0, true);
  return raw;
};
export default {
  coreCapabilityAbiVersion: () => 1,
  coreCapabilityNew: (config) => { observedConfig = config.slice(); return {}; },
  coreCapabilityApply: (_handle, event) => {
    observedEvent = event.slice(); const kind = event[26];
    if (kind === 2) return record(2, { offerer: 1, selector: 2, projection: 2, transport: 1, version: 1 });
    if (kind === 4) {
      const a = record(4, { local: 2, peer: 1, projection: 2, transport: 1, negotiated: 1 });
      const b = record(5, { local: 2, peer: 1, projection: 2, transport: 1, negotiated: 1 });
      const out = new Uint8Array(128); out.set(a); out.set(b, 64); return out;
    }
    return new Uint8Array();
  },
  coreCapabilitySnapshot: () => new Uint8Array(48),
  coreCapabilityFree: () => { freed += 1; },
  coreCapabilityWireEncode: event => event.length === 40 ? event.slice() : null,
  coreCapabilityWireDecode: wire => wire.length === 40 ? wire.slice() : null,
};
`);
  writeFileSync(join(temp, 'MissingCapabilityNapi.ts'), `
export interface CoreCapabilityHandle { readonly marker: never; }
export default {};
`);
  writeFileSync(join(temp, 'SessionWireContract.ts'), 'export interface ControlMsg {}\n');
  const runtimeSource = readFileSync(join(sourceDir, 'CoreCapabilityRuntime.ets'), 'utf8')
    .replaceAll("from 'libsuperconnect.so'", "from './FakeCapabilityNapi.ts'")
    .replaceAll("from './CoreCapabilityContract'", "from './CoreCapabilityContract.ts'");
  writeFileSync(join(temp, 'CoreCapabilityRuntime.ts'), runtimeSource);
  writeFileSync(join(temp, 'MissingCoreCapabilityRuntime.ts'), runtimeSource
    .replaceAll("from './FakeCapabilityNapi.ts'", "from './MissingCapabilityNapi.ts'"));

  const wireSource = readFileSync(join(sourceDir, 'CapabilityWireRuntime.ets'), 'utf8')
    .replaceAll("from 'libsuperconnect.so'", "from './FakeCapabilityNapi.ts'")
    .replaceAll("from './CoreCapabilityContract'", "from './CoreCapabilityContract.ts'");
  writeFileSync(join(temp, 'CapabilityWireRuntime.ts'), wireSource);
  const contract = await import(join(temp, 'CoreCapabilityContract.ts'));
  const wireCodec = await import(join(temp, 'CapabilityWireRuntime.ts'));
  const runtimeModule = await import(join(temp, 'CoreCapabilityRuntime.ts'));
  const fake = await import(join(temp, 'FakeCapabilityNapi.ts'));

  const bits = contract.CAPABILITY_MEDIA_RECEIVER | contract.CAPABILITY_PROJECTION_EXTEND |
    contract.CAPABILITY_PROJECTION_MIRROR | contract.CAPABILITY_TRANSPORT_TCP;
  const runtime = new runtimeModule.CoreCapabilityRuntime({
    generation: 42, authorizedCapabilities: bits, side: contract.CoreCapabilitySide.Selector,
    localRole: contract.CoreCapabilityRole.Receiver,
    desiredPeerRole: contract.CoreCapabilityRole.Host,
    projection: contract.CoreCapabilityProjection.Mirror,
    transport: contract.CoreCapabilityTransport.Tcp,
  });
  assert.equal(runtime.isAvailable(), true);
  const config = new DataView(fake.observedConfig.buffer);
  assert.equal(fake.observedConfig.length, 40);
  assert.equal(config.getUint32(0, true), 40);
  assert.equal(config.getUint32(8, true), 42);
  assert.equal(config.getUint32(16, true), bits);
  assert.equal(config.getUint8(24), contract.CoreCapabilitySide.Selector);
  assert.equal(config.getUint8(25), contract.CoreCapabilityRole.Receiver);
  assert.equal(config.getUint8(26), contract.CoreCapabilityRole.Host);
  assert.equal(config.getUint8(27), contract.CoreCapabilityProjection.Mirror);

  const offer = {
    kind: contract.CoreCapabilityMessageKind.Offer, generation: 42, version: 1,
    capabilities: contract.CAPABILITY_MEDIA_HOST | contract.CAPABILITY_PROJECTION_MIRROR |
      contract.CAPABILITY_TRANSPORT_TCP,
    offererRole: contract.CoreCapabilityRole.Host,
    selectorRole: contract.CoreCapabilityRole.Receiver,
    projection: contract.CoreCapabilityProjection.Mirror,
    transport: contract.CoreCapabilityTransport.Tcp,
  };
  const effects = runtime.apply({ kind: contract.CoreCapabilityEventKind.Offer, message: offer });
  const event = new DataView(fake.observedEvent.buffer);
  assert.equal(fake.observedEvent.length, 40);
  assert.equal(event.getUint32(8, true), 42);
  assert.equal(event.getUint8(26), contract.CoreCapabilityEventKind.Offer);
  assert.equal(event.getUint8(27), 1);
  assert.equal(event.getUint8(28), contract.CoreCapabilityRole.Host);
  assert.equal(event.getUint8(29), contract.CoreCapabilityRole.Receiver);
  assert.equal(effects.length, 1);
  assert.equal(effects[0].kind, contract.CoreCapabilityEffectKind.SendSelection);

  const wire = wireCodec.encodeCapabilityWire(effects[0].message);
  assert.equal(wire.length, 40);
  assert.deepEqual(wireCodec.decodeCapabilityWire(wire), effects[0].message);
  assert.equal(wireCodec.decodeCapabilityWire(new Uint8Array(39)), null);

  runtime.dispose(); runtime.dispose();
  assert.equal(fake.freed, 1);
  const missingModule = await import(join(temp, 'MissingCoreCapabilityRuntime.ts'));
  const missing = new missingModule.CoreCapabilityRuntime({
    generation: 43, authorizedCapabilities: bits, side: 2, localRole: 2,
    desiredPeerRole: 1, projection: 1, transport: 1,
  });
  assert.equal(missing.isAvailable(), false);
  assert.throws(() => missing.apply({ kind: 1 }));

  writeFileSync(join(temp, 'FakeDriverRuntime.ts'), `
import { CoreCapabilityEffectKind, CoreCapabilityEventKind, CoreCapabilityMessageKind,
  CoreCapabilityProjection, CoreCapabilityRole, CoreCapabilityTransport } from './CoreCapabilityContract.ts';
export const configs = [];
export class CoreCapabilityRuntime {
  constructor(config) { this.config = config; configs.push(config); }
  isAvailable() { return true; }
  dispose() {}
  apply(event) {
    if (event.kind === CoreCapabilityEventKind.PeerHello) {
      if (event.peerVersion === undefined) return [
        { kind: CoreCapabilityEffectKind.Committed, reason: 0,
          binding: { localRole: 2, peerRole: 1, projection: 1, transport: 1, negotiated: false } },
        { kind: CoreCapabilityEffectKind.Connected, reason: 0,
          binding: { localRole: 2, peerRole: 1, projection: 1, transport: 1, negotiated: false } },
      ];
      return event.peerVersion === 1 ? [] : [{ kind: CoreCapabilityEffectKind.Fatal, reason: 3 }];
    }
    if (event.kind === CoreCapabilityEventKind.Offer) return [{
      kind: CoreCapabilityEffectKind.SendSelection, reason: 0,
      message: { ...event.message, kind: CoreCapabilityMessageKind.Selection, capabilities: 0 },
    }];
    if (event.kind === CoreCapabilityEventKind.Commit) return [{
      kind: CoreCapabilityEffectKind.Connected, reason: 0,
      binding: { localRole: CoreCapabilityRole.Receiver, peerRole: CoreCapabilityRole.Host,
        projection: this.config.projection, transport: CoreCapabilityTransport.Tcp, negotiated: true },
    }];
    return [];
  }
}
`);
  writeFileSync(join(temp, 'FakeIntentV2Driver.ts'), `
export class SessionCapabilityIntentV2Driver {
  begin() {} receiveProfile() {} receiveTransaction() {} rejectLegacyMix() {} dispose() {}
}
`);
  const driverSource = readFileSync(join(sourceDir, 'SessionCapabilityDriver.ets'), 'utf8')
    .replaceAll("from './CoreCapabilityContract'", "from './CoreCapabilityContract.ts'")
    .replaceAll("from './CoreCapabilityRuntime'", "from './FakeDriverRuntime.ts'")
    .replaceAll("from './SessionCapabilityIntentV2Driver'", "from './FakeIntentV2Driver.ts'")
    .replaceAll("from './CapabilityWireRuntime'", "from './CapabilityWireRuntime.ts'")
    .replaceAll("from './SessionWireContract'", "from './SessionWireContract.ts'");
  writeFileSync(join(temp, 'SessionCapabilityDriver.ts'), driverSource);
  const driverModule = await import(join(temp, 'SessionCapabilityDriver.ts'));
  const driverFake = await import(join(temp, 'FakeDriverRuntime.ts'));
  const completions = []; const controls = [];
  const driver = new driverModule.SessionCapabilityDriver(
    (operation, success) => completions.push([operation, success]),
    () => {}, () => {}, value => controls.push(value));
  driver.begin({ operation: 9, generation: 100, authorizedCapabilities: bits,
    peerVersion: 1, projectionMode: 'mirror', sessionLocalRole: 2, sessionIdentityMatches: true });
  assert.equal(driverFake.configs.length, 0, 'selector must wait for the offer generation');
  const offer777 = { ...offer, generation: 777 };
  driver.receive(wireCodec.encodeCapabilityWire(offer777));
  assert.equal(driverFake.configs[0].generation, 777, 'selector adopts offerer session generation');
  assert.equal(wireCodec.decodeCapabilityWire(controls[0]).kind,
    contract.CoreCapabilityMessageKind.Selection);
  assert.equal(wireCodec.decodeCapabilityWire(controls[0]).generation, 777);
  driver.receive(wireCodec.encodeCapabilityWire({ ...offer777,
    kind: contract.CoreCapabilityMessageKind.Commit, capabilities: 0 }));
  assert.deepEqual(completions, [[9, true]]);
  assert.equal(controls.length, 1, 'legacy v1 sends only its negotiated selection');

  const legacyResults = [];
  new driverModule.SessionCapabilityDriver(
    (operation, success) => legacyResults.push([operation, success]), () => {}, () => {}).begin({
      operation: 10, generation: 101, authorizedCapabilities: bits,
      projectionMode: 'mirror', sessionLocalRole: 2, sessionIdentityMatches: true,
    });
  assert.deepEqual(legacyResults, [[10, false]], 'legacy mirror must not become extend success');
  const freeResults = [];
  new driverModule.SessionCapabilityDriver(
    (operation, success) => freeResults.push([operation, success]), () => {}, () => {}).begin({
      operation: 11, generation: 102,
      authorizedCapabilities: contract.CAPABILITY_MEDIA_RECEIVER |
        contract.CAPABILITY_PROJECTION_EXTEND | contract.CAPABILITY_TRANSPORT_TCP,
      peerVersion: 1, projectionMode: 'mirror', sessionLocalRole: 2, sessionIdentityMatches: true,
    });
  assert.deepEqual(freeResults, [[11, false]], 'unauthorized mirror must fail closed');
  const legacyExtend = [];
  new driverModule.SessionCapabilityDriver(
    (operation, success) => legacyExtend.push([operation, success]), () => {}, () => {}).begin({
      operation: 12, generation: 103,
      authorizedCapabilities: contract.CAPABILITY_MEDIA_RECEIVER |
        contract.CAPABILITY_PROJECTION_EXTEND | contract.CAPABILITY_TRANSPORT_TCP,
      projectionMode: 'extend', sessionLocalRole: 2, sessionIdentityMatches: true,
    });
  assert.deepEqual(legacyExtend, [[12, true]], 'legacy extend remains compatible');

  const earlyControls = []; const earlyResults = [];
  const early = new driverModule.SessionCapabilityDriver(
    (operation, success) => earlyResults.push([operation, success]),
    () => {}, () => {}, value => earlyControls.push(value));
  const earlyOffer = { ...offer, generation: 888, projection: contract.CoreCapabilityProjection.Extend,
    capabilities: contract.CAPABILITY_MEDIA_HOST | contract.CAPABILITY_PROJECTION_EXTEND |
      contract.CAPABILITY_TRANSPORT_TCP };
  const earlyWire = wireCodec.encodeCapabilityWire(earlyOffer);
  early.receive(earlyWire); early.receive(earlyWire);
  early.begin({ operation: 13, generation: 104,
    authorizedCapabilities: contract.CAPABILITY_MEDIA_RECEIVER |
      contract.CAPABILITY_PROJECTION_EXTEND | contract.CAPABILITY_TRANSPORT_TCP,
    peerVersion: 1, projectionMode: 'extend', sessionLocalRole: 2, sessionIdentityMatches: true });
  assert.equal(driverFake.configs.at(-1).generation, 888);
  assert.equal(earlyControls.length, 1, 'duplicate early offer is idempotent');
  assert.deepEqual(earlyResults, []);
  console.log('Harmony active capability runtime: ABI, exact envelope and fail-closed passed');
} finally {
  rmSync(temp, { recursive: true, force: true });
}
