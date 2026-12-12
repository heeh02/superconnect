import {
  CAPABILITY_INTENT_V2_VERSION,
  CoreIntentV2EffectKind, CoreIntentV2EventKind, CoreIntentV2MessageKind,
  CoreIntentV2Input, CoreIntentV2Role, CoreIntentV2Side,
} from './CoreCapabilityIntentV2Contract';
import type {
  CoreIntentV2Binding, CoreIntentV2Effect, CoreIntentV2Message, CoreIntentV2Resolved,
} from './CoreCapabilityIntentV2Contract';
import { CoreCapabilityIntentV2Runtime } from './CoreCapabilityIntentV2Runtime';
import {
  decodeCapabilityIntentProfileV2, encodeCapabilityIntentProfileV2,
} from './CapabilityIntentProfileV2WireCodec';
import type {
  CapabilityIntentProfileV2PeerAdvertisement, ProductCapabilityProfileV2,
} from './CapabilityIntentProfileV2WireCodec';
import {
  decodeCapabilityIntentV2, encodeCapabilityIntentV2,
} from './CapabilityIntentV2WireCodec';
import type { CapabilityIntentV2Message } from './CapabilityIntentV2WireCodec';
import type { LogFn } from './SessionWireContract';

export interface CapabilityIntentV2CommitRequest {
  operation: number;
  productProfile: ProductCapabilityProfileV2 | null;
  sessionLocalRole: number;
  sessionIdentityMatches: boolean;
}

enum IntentResponderPhase { AwaitingBegin, AwaitingProfile, AwaitingOffer, AwaitingCommit, Finished }

/** Projects canonical Rust wire bytes and executes Rust v2 effects without product policy. */
export class SessionCapabilityIntentV2Driver {
  private readonly sendRaw: (payload: Uint8Array) => void;
  private readonly complete: (operation: number, success: boolean) => void;
  private readonly fatal: () => void;
  private readonly log: LogFn;
  private phase: IntentResponderPhase = IntentResponderPhase.AwaitingBegin;
  private operation: number = 0;
  private generation: number = 0;
  private productProfile: ProductCapabilityProfileV2 | null = null;
  private peerAdvertisement: CapabilityIntentProfileV2PeerAdvertisement | null = null;
  private runtime: CoreCapabilityIntentV2Runtime | null = null;
  private expectedIntent: CoreIntentV2Resolved | null = null;
  private pendingProfile: Uint8Array | null = null;
  private poisoned: boolean = false;
  private completedSuccessfully: boolean = false;
  private committedInput: CoreIntentV2Input = CoreIntentV2Input.ViewOnly;

  canReturnInput(): boolean {
    return this.completedSuccessfully && this.committedInput === CoreIntentV2Input.RemoteControl;
  }

  constructor(sendRaw: (payload: Uint8Array) => void,
              complete: (operation: number, success: boolean) => void,
              fatal: () => void, log: LogFn) {
    this.sendRaw = sendRaw; this.complete = complete; this.fatal = fatal; this.log = log;
  }

  begin(request: CapabilityIntentV2CommitRequest): void {
    if (this.phase !== IntentResponderPhase.AwaitingBegin || this.operation !== 0) {
      this.fail(request.operation); return;
    }
    this.operation = request.operation;
    if (this.poisoned || !Number.isSafeInteger(request.operation) || request.operation <= 0 ||
        request.productProfile === null || request.sessionLocalRole !== CoreIntentV2Role.Sink ||
        !request.sessionIdentityMatches) {
      this.fail(request.operation); return;
    }
    this.productProfile = request.productProfile;
    this.phase = IntentResponderPhase.AwaitingProfile;
    const pending: Uint8Array | null = this.pendingProfile;
    this.pendingProfile = null;
    if (pending !== null) { this.receiveProfile(pending); }
  }

  receiveProfile(raw: Uint8Array): void {
    if (this.phase === IntentResponderPhase.Finished) { this.failAfterFinish(); return; }
    if (this.phase === IntentResponderPhase.AwaitingBegin) {
      if (this.pendingProfile === null) { this.pendingProfile = raw.slice(); }
      else { this.poisoned = true; }
      return;
    }
    if (this.phase !== IntentResponderPhase.AwaitingProfile || this.peerAdvertisement !== null) {
      this.fail(this.operation); return;
    }
    const peer: CapabilityIntentProfileV2PeerAdvertisement | null =
      decodeCapabilityIntentProfileV2(raw);
    const product: ProductCapabilityProfileV2 | null = this.productProfile;
    if (peer === null || product === null || peer.senderRole !== CoreIntentV2Role.Source) {
      this.fail(this.operation); return;
    }
    const generation: number | null = this.safeGeneration(peer.generation);
    if (generation === null) {
      this.fail(this.operation); return;
    }
    const encoded: Uint8Array | null = encodeCapabilityIntentProfileV2({
      generation: peer.generation,
      schemaVersion: CAPABILITY_INTENT_V2_VERSION,
      senderRole: CoreIntentV2Role.Sink,
      productProfile: product,
    });
    if (encoded === null) { this.fail(this.operation); return; }
    this.generation = generation;
    this.peerAdvertisement = peer;
    this.phase = IntentResponderPhase.AwaitingOffer;
    this.sendEncoded(encoded);
  }

  receiveTransaction(raw: Uint8Array): void {
    if (this.phase === IntentResponderPhase.Finished) { this.failAfterFinish(); return; }
    if (this.phase === IntentResponderPhase.AwaitingBegin) {
      this.poisoned = true; return;
    }
    const wire: CapabilityIntentV2Message | null = decodeCapabilityIntentV2(raw);
    if (wire === null || wire.generation !== BigInt(this.generation)) {
      this.fail(this.operation); return;
    }
    if (this.phase === IntentResponderPhase.AwaitingOffer &&
        wire.kind === CoreIntentV2MessageKind.Offer) {
      this.openAndReceiveOffer(wire); return;
    }
    if (this.phase === IntentResponderPhase.AwaitingCommit &&
        wire.kind === CoreIntentV2MessageKind.Commit) {
      this.apply(this.coreMessage(wire));
      return;
    }
    this.fail(this.operation);
  }

  rejectLegacyMix(): void {
    if (this.phase === IntentResponderPhase.Finished) { this.failAfterFinish(); }
    else { this.fail(this.operation); }
  }

  dispose(): void {
    this.runtime?.dispose(); this.runtime = null;
    this.phase = IntentResponderPhase.Finished; this.operation = 0;
    this.pendingProfile = null; this.peerAdvertisement = null;
    this.completedSuccessfully = false;
    this.committedInput = CoreIntentV2Input.ViewOnly;
  }

  private openAndReceiveOffer(wire: CapabilityIntentV2Message): void {
    const product: ProductCapabilityProfileV2 | null = this.productProfile;
    const peer: CapabilityIntentProfileV2PeerAdvertisement | null = this.peerAdvertisement;
    if (product === null || peer === null || wire.offererRole !== CoreIntentV2Role.Source ||
        wire.selectorRole !== CoreIntentV2Role.Sink) {
      this.fail(this.operation); return;
    }
    const intent: CoreIntentV2Resolved = {
      localRole: CoreIntentV2Role.Sink,
      sourceTopology: wire.sourceTopology,
      sinkPresentation: wire.sinkPresentation,
      inputPolicy: wire.inputPolicy,
      transportPreference: wire.transportPreference,
      topology: wire.topology,
    };
    const runtime: CoreCapabilityIntentV2Runtime = new CoreCapabilityIntentV2Runtime({
      generation: this.generation,
      productCapabilities: product.capabilityBits(),
      peerCapabilities: peer.peerProfile.capabilityBits(),
      side: CoreIntentV2Side.Selector,
      desiredPeerRole: CoreIntentV2Role.Source,
      localRole: intent.localRole,
      sourceTopology: intent.sourceTopology,
      sinkPresentation: intent.sinkPresentation,
      inputPolicy: intent.inputPolicy,
      transportPreference: intent.transportPreference,
      topology: intent.topology,
    });
    if (!runtime.isAvailable()) { runtime.dispose(); this.fail(this.operation); return; }
    this.runtime = runtime; this.expectedIntent = intent;
    if (!this.execute(runtime.apply({ kind: CoreIntentV2EventKind.PeerHello,
      peerVersion: CAPABILITY_INTENT_V2_VERSION }))) { return; }
    this.apply(this.coreMessage(wire));
  }

  private apply(message: CoreIntentV2Message): void {
    const runtime: CoreCapabilityIntentV2Runtime | null = this.runtime;
    if (runtime === null) { this.fail(this.operation); return; }
    try {
      this.execute(runtime.apply({ kind: (message.kind + 1) as CoreIntentV2EventKind,
        message: message }));
    } catch (e) { this.fail(this.operation); }
  }

  private execute(effects: CoreIntentV2Effect[]): boolean {
    for (const effect of effects) {
      if (effect.kind === CoreIntentV2EffectKind.SendSelection) {
        if (this.phase !== IntentResponderPhase.AwaitingOffer || effect.message === undefined) {
          this.fail(this.operation); return false;
        }
        const encoded: Uint8Array | null = encodeCapabilityIntentV2(this.wireMessage(effect.message));
        if (encoded === null) { this.fail(this.operation); return false; }
        this.phase = IntentResponderPhase.AwaitingCommit;
        this.sendEncoded(encoded);
      } else if (effect.kind === CoreIntentV2EffectKind.Committed) {
        if (effect.binding === undefined || !this.bindingMatches(effect.binding)) {
          this.fail(this.operation); return false;
        }
        this.committedInput = effect.binding.inputPolicy;
        this.log('Rust capability intent v2 binding committed');
      } else if (effect.kind === CoreIntentV2EffectKind.Connected) {
        if (!this.bindingMatches(effect.binding)) { this.fail(this.operation); return false; }
        this.finish(true); return true;
      } else if (effect.kind === CoreIntentV2EffectKind.Rejected ||
                 effect.kind === CoreIntentV2EffectKind.Fatal ||
                 effect.kind === CoreIntentV2EffectKind.SendOffer ||
                 effect.kind === CoreIntentV2EffectKind.SendCommit) {
        this.fail(this.operation); return false;
      }
    }
    return true;
  }

  private bindingMatches(binding: CoreIntentV2Binding | undefined): boolean {
    const expected: CoreIntentV2Resolved | null = this.expectedIntent;
    return binding !== undefined && expected !== null && binding.negotiated &&
      binding.peerRole === CoreIntentV2Role.Source && binding.localRole === expected.localRole &&
      binding.sourceTopology === expected.sourceTopology &&
      binding.sinkPresentation === expected.sinkPresentation &&
      binding.inputPolicy === expected.inputPolicy &&
      binding.transportPreference === expected.transportPreference &&
      binding.topology === expected.topology;
  }

  private coreMessage(value: CapabilityIntentV2Message): CoreIntentV2Message {
    return { kind: value.kind, generation: this.generation, version: value.negotiationVersion,
      offererRole: value.offererRole, selectorRole: value.selectorRole,
      projection: value.projection, transport: value.transport, localRole: value.localRole,
      sourceTopology: value.sourceTopology, sinkPresentation: value.sinkPresentation,
      inputPolicy: value.inputPolicy, transportPreference: value.transportPreference,
      topology: value.topology };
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

  private sendEncoded(encoded: Uint8Array): void {
    try { this.sendRaw(encoded); } catch (e) { this.fail(this.operation); }
  }

  private safeGeneration(value: bigint): number | null {
    if (value <= 0n || value > 9007199254740991n) { return null; }
    const result: number = Number(value);
    return BigInt(result) === value ? result : null;
  }

  private fail(operation: number): void {
    if (this.phase === IntentResponderPhase.Finished) { this.failAfterFinish(); return; }
    if (operation <= 0) { this.poisoned = true; return; }
    this.finish(false);
  }

  private finish(success: boolean): void {
    if (this.phase === IntentResponderPhase.Finished || this.operation <= 0) { return; }
    const operation: number = this.operation;
    this.completedSuccessfully = success;
    this.phase = IntentResponderPhase.Finished; this.operation = 0;
    this.complete(operation, success);
  }

  private failAfterFinish(): void {
    if (this.completedSuccessfully) { this.completedSuccessfully = false; this.fatal(); }
  }
}
