import {
  CAPABILITY_INTENT_V2_VERSION, CoreIntentV2EffectKind, CoreIntentV2EventKind,
  CoreIntentV2Input, CoreIntentV2MessageKind, CoreIntentV2Role, CoreIntentV2Side,
  CoreIntentV2Sink, CoreIntentV2Source, CoreIntentV2Topology, CoreIntentV2Transport,
} from './CoreCapabilityIntentV2Contract';
import type {
  CoreIntentV2Binding, CoreIntentV2Effect, CoreIntentV2Message,
} from './CoreCapabilityIntentV2Contract';
import { CoreCapabilityIntentV2Runtime } from './CoreCapabilityIntentV2Runtime';
import {
  decodeCapabilityIntentProfileV2, encodeCapabilityIntentProfileV2,
} from './CapabilityIntentProfileV2WireCodec';
import type {
  CapabilityIntentProfileV2PeerAdvertisement, ProductCapabilityProfileV2,
} from './CapabilityIntentProfileV2WireCodec';
import { decodeCapabilityIntentV2, encodeCapabilityIntentV2 } from './CapabilityIntentV2WireCodec';
import type { CapabilityIntentV2Message } from './CapabilityIntentV2WireCodec';
import type { CapabilityCommitRequest, SessionCapabilityOwner } from './SessionCapabilityDriver';
import type { LogFn } from './SessionWireContract';

enum SourceCapabilityPhase { Idle, AwaitingProfile, AwaitingSelection, Finished }

/** Initiator/Host capability owner. Rust resolves the six-axis intent; this class only moves bytes. */
export class SourceCapabilityDriver implements SessionCapabilityOwner {
  private readonly sendRaw: (payload: Uint8Array) => void;
  private readonly sendCompleted: ((payload: Uint8Array) => Promise<void>) | undefined;
  private readonly complete: (operation: number, success: boolean) => void;
  private readonly fatal: () => void;
  private readonly log: LogFn;
  private phase: SourceCapabilityPhase = SourceCapabilityPhase.Idle;
  private operation: number = 0;
  private generation: number = 0;
  private localProfile: ProductCapabilityProfileV2 | null = null;
  private peerProfile: CapabilityIntentProfileV2PeerAdvertisement | null = null;
  private runtime: CoreCapabilityIntentV2Runtime | null = null;
  private expectedBinding: CoreIntentV2Binding | null = null;
  private pendingWrites: Promise<void>[] = [];

  constructor(sendRaw: (payload: Uint8Array) => void,
              complete: (operation: number, success: boolean) => void,
              fatal: () => void, log: LogFn,
              sendCompleted?: (payload: Uint8Array) => Promise<void>) {
    this.sendRaw = sendRaw; this.complete = complete; this.fatal = fatal; this.log = log;
    this.sendCompleted = sendCompleted;
  }

  // The source shares pixels. Only a receiver may send return input.
  canReturnInput(): boolean { return false; }

  begin(request: CapabilityCommitRequest): void {
    if (this.phase !== SourceCapabilityPhase.Idle || request.operation <= 0 ||
        request.generation <= 0 || request.peerIntentVersion !== CAPABILITY_INTENT_V2_VERSION ||
        request.sessionLocalRole !== CoreIntentV2Role.Source ||
        !request.sessionIdentityMatches || request.intentProductProfile === null) {
      this.fail(request.operation); return;
    }
    this.operation = request.operation;
    this.generation = request.generation;
    const profile: ProductCapabilityProfileV2 = request.intentProductProfile as ProductCapabilityProfileV2;
    this.localProfile = profile;
    this.phase = SourceCapabilityPhase.AwaitingProfile;
    const encoded: Uint8Array | null = encodeCapabilityIntentProfileV2({
      generation: BigInt(this.generation), schemaVersion: CAPABILITY_INTENT_V2_VERSION,
      senderRole: CoreIntentV2Role.Source, productProfile: profile,
    });
    if (encoded === null) { this.fail(this.operation); return; }
    try { this.send(encoded); } catch (e) { this.fail(this.operation); }
  }

  receiveProfile(raw: Uint8Array): void {
    if (this.phase !== SourceCapabilityPhase.AwaitingProfile || this.peerProfile !== null) {
      this.fail(this.operation); return;
    }
    const peer: CapabilityIntentProfileV2PeerAdvertisement | null =
      decodeCapabilityIntentProfileV2(raw);
    if (peer === null || peer.generation !== BigInt(this.generation) ||
        peer.senderRole !== CoreIntentV2Role.Sink || this.localProfile === null) {
      this.fail(this.operation); return;
    }
    this.peerProfile = peer;
    try {
      this.runtime = new CoreCapabilityIntentV2Runtime({
        generation: this.generation,
        productCapabilities: this.localProfile.capabilityBits(),
        peerCapabilities: peer.peerProfile.capabilityBits(),
        side: CoreIntentV2Side.Offerer, desiredPeerRole: CoreIntentV2Role.Sink,
        localRole: CoreIntentV2Role.Source, sourceTopology: CoreIntentV2Source.Mirror,
        sinkPresentation: CoreIntentV2Sink.Windowed, inputPolicy: CoreIntentV2Input.ViewOnly,
        transportPreference: CoreIntentV2Transport.Reliable, topology: CoreIntentV2Topology.Direct,
      });
      if (!this.runtime.isAvailable()) { this.fail(this.operation); return; }
      this.phase = SourceCapabilityPhase.AwaitingSelection;
      this.execute(this.runtime.apply({ kind: CoreIntentV2EventKind.PeerHello,
        peerVersion: CAPABILITY_INTENT_V2_VERSION }));
    } catch (e) { this.fail(this.operation); }
  }

  receiveIntentProfile(raw: Uint8Array): void { this.receiveProfile(raw); }

  /** Source currently accepts only the advertised v2 intent path; legacy capability is rejected. */
  receive(_raw: Uint8Array): void { this.fail(this.operation); }

  receiveTransaction(raw: Uint8Array): void {
    if (this.phase !== SourceCapabilityPhase.AwaitingSelection || this.runtime === null) {
      this.fail(this.operation); return;
    }
    const message: CapabilityIntentV2Message | null = decodeCapabilityIntentV2(raw);
    if (message === null || message.generation !== BigInt(this.generation) ||
        message.kind !== CoreIntentV2MessageKind.Selection) {
      this.fail(this.operation); return;
    }
    const coreMessage: CoreIntentV2Message = {
      kind: message.kind, generation: this.generation, version: message.negotiationVersion,
      offererRole: message.offererRole, selectorRole: message.selectorRole,
      projection: message.projection, transport: message.transport, localRole: message.localRole,
      sourceTopology: message.sourceTopology, sinkPresentation: message.sinkPresentation,
      inputPolicy: message.inputPolicy, transportPreference: message.transportPreference,
      topology: message.topology,
    };
    try { this.execute(this.runtime.apply({ kind: CoreIntentV2EventKind.Selection,
      message: coreMessage })); } catch (e) { this.fail(this.operation); }
  }

  receiveIntent(raw: Uint8Array): void { this.receiveTransaction(raw); }

  dispose(): void {
    this.runtime?.dispose(); this.runtime = null; this.peerProfile = null;
    this.localProfile = null; this.pendingWrites = []; this.operation = 0;
    this.phase = SourceCapabilityPhase.Finished;
  }

  private execute(effects: CoreIntentV2Effect[]): void {
    for (const effect of effects) {
      if (this.phase === SourceCapabilityPhase.Finished) { return; }
      if (effect.kind === CoreIntentV2EffectKind.SendOffer ||
          effect.kind === CoreIntentV2EffectKind.SendCommit) {
        if (effect.message === undefined) { this.fail(this.operation); return; }
        const encoded: Uint8Array | null = encodeCapabilityIntentV2(this.wireMessage(effect.message));
        if (encoded === null) { this.fail(this.operation); return; }
        try { this.send(encoded); } catch (e) { this.fail(this.operation); return; }
      } else if (effect.kind === CoreIntentV2EffectKind.Committed) {
        if (!this.bindingMatches(effect.binding)) { this.fail(this.operation); return; }
        this.expectedBinding = effect.binding ?? null;
        this.log('Rust source capability intent committed');
      } else if (effect.kind === CoreIntentV2EffectKind.Connected) {
        if (!this.bindingMatches(effect.binding) || this.expectedBinding === null) {
          this.fail(this.operation); return;
        }
        this.finishAfterWrites();
      } else {
        this.fail(this.operation); return;
      }
    }
  }

  private bindingMatches(binding: CoreIntentV2Binding | undefined): boolean {
    return binding !== undefined && binding.localRole === CoreIntentV2Role.Source &&
      binding.peerRole === CoreIntentV2Role.Sink && binding.negotiated &&
      binding.sourceTopology === CoreIntentV2Source.Mirror &&
      binding.sinkPresentation === CoreIntentV2Sink.Windowed &&
      binding.inputPolicy === CoreIntentV2Input.ViewOnly &&
      binding.transportPreference === CoreIntentV2Transport.Reliable &&
      binding.topology === CoreIntentV2Topology.Direct;
  }

  private wireMessage(value: CoreIntentV2Message): CapabilityIntentV2Message {
    return { kind: value.kind, generation: BigInt(value.generation),
      negotiationVersion: value.version, offererRole: value.offererRole,
      selectorRole: value.selectorRole, projection: value.projection,
      transport: value.transport, localRole: value.localRole,
      sourceTopology: value.sourceTopology, sinkPresentation: value.sinkPresentation,
      inputPolicy: value.inputPolicy, transportPreference: value.transportPreference,
      topology: value.topology };
  }

  private fail(operation: number): void {
    if (this.phase === SourceCapabilityPhase.Finished) { return; }
    this.phase = SourceCapabilityPhase.Finished;
    this.pendingWrites = [];
    this.runtime?.dispose(); this.runtime = null;
    this.operation = 0;
    if (operation > 0) { this.complete(operation, false); } else { this.fatal(); }
  }

  private send(payload: Uint8Array): void {
    if (this.sendCompleted === undefined) {
      this.sendRaw(payload); return;
    }
    const operation: number = this.operation;
    const pending: Promise<void> = this.sendCompleted(payload);
    this.pendingWrites.push(pending);
    pending.catch((_error: Object): void => { this.fail(operation); });
  }

  private finishAfterWrites(): void {
    const operation: number = this.operation;
    const pending: Promise<void>[] = this.pendingWrites.splice(0);
    const finish: () => void = (): void => {
      if (this.phase !== SourceCapabilityPhase.AwaitingSelection) { return; }
      this.phase = SourceCapabilityPhase.Finished; this.operation = 0;
      this.complete(operation, true);
    };
    if (pending.length === 0) { finish(); return; }
    Promise.all(pending).then(finish).catch((_error: Object): void => this.fail(operation));
  }
}
