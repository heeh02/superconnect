import {
  CAPABILITY_KNOWN_MASK, CoreCapabilityEffectKind, CoreCapabilityEventKind,
  CoreCapabilityMessageKind, CoreCapabilityProjection, CoreCapabilityRole, CoreCapabilitySide,
  CoreCapabilityTransport, projectionCapability,
} from './CoreCapabilityContract';
import type {
  CoreCapabilityBinding, CoreCapabilityEffect, CoreCapabilityEvent, CoreCapabilityMessage,
} from './CoreCapabilityContract';
import { CoreCapabilityRuntime } from './CoreCapabilityRuntime';
import { decodeCapabilityWire, encodeCapabilityWire } from './CapabilityWireRuntime';
import type { ProductCapabilityProfileV2 } from './CapabilityIntentProfileV2WireCodec';
import { SessionCapabilityIntentV2Driver } from './SessionCapabilityIntentV2Driver';
import type { LogFn } from './SessionWireContract';

const MAX_SAFE_INTEGER: number = 9007199254740991;

export interface CapabilityCommitRequest {
  operation: number;
  generation: number;
  authorizedCapabilities: number;
  intentProductProfile: ProductCapabilityProfileV2 | null;
  peerVersion?: number;
  peerIntentVersion?: number;
  projectionMode?: string;
  sessionLocalRole: number;
  sessionIdentityMatches: boolean;
}

export interface SessionCapabilityOwner {
  canReturnInput(): boolean;
  begin(request: CapabilityCommitRequest): void;
  receive(raw: Uint8Array): void;
  receiveIntentProfile(raw: Uint8Array): void;
  receiveIntent(raw: Uint8Array): void;
  dispose(): void;
}

enum CapabilityPath { Undecided, Legacy, IntentV2 }

/** Chooses the advertised protocol path; both reducers remain Rust-owned. */
export class SessionCapabilityDriver implements SessionCapabilityOwner {
  private readonly complete: (operation: number, success: boolean) => void;
  private readonly log: LogFn;
  private readonly intent: SessionCapabilityIntentV2Driver;
  private readonly sendRaw: (payload: Uint8Array) => void;
  private path: CapabilityPath = CapabilityPath.Undecided;
  private runtime: CoreCapabilityRuntime | null = null;
  private operation: number = 0;
  private authorizedCapabilities: number = 0;
  private peerVersion: number | undefined = undefined;
  private expectedProjection: CoreCapabilityProjection = CoreCapabilityProjection.Extend;
  private pendingMessage: CoreCapabilityMessage | null = null;
  private receivedIntentBeforeBegin: boolean = false;
  private finished: boolean = false;
  private poisoned: boolean = false;

  constructor(complete: (operation: number, success: boolean) => void,
              fatal: () => void, log: LogFn,
              sendRaw: (payload: Uint8Array) => void) {
    this.complete = complete; this.log = log; this.sendRaw = sendRaw;
    this.intent = new SessionCapabilityIntentV2Driver(sendRaw, complete, fatal, log);
  }

  // Legacy capabilities contain no explicit control consent.
  canReturnInput(): boolean {
    return this.path === CapabilityPath.IntentV2 && this.intent.canReturnInput();
  }

  begin(request: CapabilityCommitRequest): void {
    if (this.path !== CapabilityPath.Undecided || this.operation !== 0 || this.finished) {
      this.finish(request.operation, false); return;
    }
    if (request.peerIntentVersion === 2) {
      if (this.pendingMessage !== null) { this.finish(request.operation, false); return; }
      this.path = CapabilityPath.IntentV2;
      this.intent.begin({ operation: request.operation,
        productProfile: request.intentProductProfile,
        sessionLocalRole: request.sessionLocalRole,
        sessionIdentityMatches: request.sessionIdentityMatches });
      return;
    }
    if (this.receivedIntentBeforeBegin) { this.finish(request.operation, false); return; }
    this.path = CapabilityPath.Legacy;
    this.beginLegacy(request);
  }

  receive(raw: Uint8Array): void {
    if (this.path === CapabilityPath.IntentV2) { this.intent.rejectLegacyMix(); return; }
    const message: CoreCapabilityMessage | null = decodeCapabilityWire(raw);
    if (message === null) { this.poison(); return; }
    if (this.path === CapabilityPath.Undecided && !this.finished) {
      if (this.pendingMessage === null) { this.pendingMessage = message; }
      else if (!this.sameMessage(this.pendingMessage, message)) { this.poisoned = true; }
      return;
    }
    if (this.path !== CapabilityPath.Legacy) { return; }
    this.receiveLegacy(message);
  }

  receiveIntentProfile(raw: Uint8Array): void {
    if (this.path === CapabilityPath.Legacy) { this.poison(); return; }
    if (this.path === CapabilityPath.Undecided) { this.receivedIntentBeforeBegin = true; }
    this.intent.receiveProfile(raw);
  }

  receiveIntent(raw: Uint8Array): void {
    if (this.path === CapabilityPath.Legacy) { this.poison(); return; }
    if (this.path === CapabilityPath.Undecided) { this.receivedIntentBeforeBegin = true; }
    this.intent.receiveTransaction(raw);
  }

  dispose(): void {
    this.runtime?.dispose(); this.runtime = null; this.operation = 0;
    this.intent.dispose(); this.pendingMessage = null; this.finished = true;
  }

  private beginLegacy(request: CapabilityCommitRequest): void {
    this.operation = request.operation;
    const projection: CoreCapabilityProjection | null = this.projection(request.projectionMode);
    const versionValid: boolean = request.peerVersion === undefined ||
      (typeof request.peerVersion === 'number' && Math.floor(request.peerVersion) === request.peerVersion &&
       request.peerVersion >= 0 && request.peerVersion <= 0xffff);
    const idsValid: boolean = Number.isSafeInteger(request.operation) && request.operation > 0 &&
      Number.isSafeInteger(request.generation) && request.generation > 0 &&
      request.generation <= MAX_SAFE_INTEGER;
    const authorizationValid: boolean = Number.isSafeInteger(request.authorizedCapabilities) &&
      request.authorizedCapabilities >= 0 && request.authorizedCapabilities <= CAPABILITY_KNOWN_MASK &&
      (request.authorizedCapabilities & ~CAPABILITY_KNOWN_MASK) === 0;
    if (this.poisoned || projection === null || !versionValid || !idsValid || !authorizationValid ||
        request.sessionLocalRole !== CoreCapabilityRole.Receiver ||
        !request.sessionIdentityMatches ||
        (request.authorizedCapabilities & projectionCapability(projection)) === 0) {
      this.finish(request.operation, false); return;
    }
    this.expectedProjection = projection;
    this.authorizedCapabilities = request.authorizedCapabilities;
    this.peerVersion = request.peerVersion;
    if (request.peerVersion === 1) {
      const pending: CoreCapabilityMessage | null = this.pendingMessage;
      this.pendingMessage = null;
      if (pending !== null) { this.receiveLegacy(pending); }
      return;
    }
    if (this.pendingMessage !== null || !this.openRuntime(request.generation)) {
      this.finish(request.operation, false); return;
    }
    this.applyLegacy({ kind: CoreCapabilityEventKind.PeerHello, peerVersion: request.peerVersion });
  }

  private openRuntime(generation: number): boolean {
    this.runtime = new CoreCapabilityRuntime({
      generation: generation, authorizedCapabilities: this.authorizedCapabilities,
      side: CoreCapabilitySide.Selector, localRole: CoreCapabilityRole.Receiver,
      desiredPeerRole: CoreCapabilityRole.Host, projection: this.expectedProjection,
      transport: CoreCapabilityTransport.Tcp,
    });
    return this.runtime.isAvailable();
  }

  private receiveLegacy(message: CoreCapabilityMessage): void {
    if (this.runtime === null) {
      if (!this.finished && this.operation !== 0 && this.peerVersion === 1 &&
          message.kind === CoreCapabilityMessageKind.Offer && this.openRuntime(message.generation)) {
        this.applyLegacy({ kind: CoreCapabilityEventKind.PeerHello, peerVersion: 1 });
        if (!this.finished) {
          this.applyLegacy({ kind: CoreCapabilityEventKind.Offer, message: message });
        }
        return;
      }
      this.poison(); return;
    }
    this.applyLegacy({ kind: (message.kind + 1) as CoreCapabilityEventKind, message: message });
  }

  private applyLegacy(event: CoreCapabilityEvent): void {
    const runtime: CoreCapabilityRuntime | null = this.runtime;
    if (runtime === null) { this.finish(this.operation, false); return; }
    let effects: CoreCapabilityEffect[];
    try { effects = runtime.apply(event); } catch (e) {
      this.finish(this.operation, false); return;
    }
    for (const effect of effects) {
      if (effect.kind === CoreCapabilityEffectKind.SendOffer ||
          effect.kind === CoreCapabilityEffectKind.SendSelection ||
          effect.kind === CoreCapabilityEffectKind.SendCommit) {
        if (effect.message === undefined) { this.finish(this.operation, false); return; }
        const wire: Uint8Array | null = encodeCapabilityWire(effect.message);
        if (wire === null) { this.finish(this.operation, false); return; }
        this.sendRaw(wire);
      } else if (effect.kind === CoreCapabilityEffectKind.Committed) {
        this.log('Rust capability binding committed');
      } else if (effect.kind === CoreCapabilityEffectKind.Connected) {
        this.finish(this.operation, this.bindingMatches(effect.binding));
      } else if (effect.kind === CoreCapabilityEffectKind.Rejected) {
        this.log('capability event rejected reason=' + effect.reason);
      } else if (effect.kind === CoreCapabilityEffectKind.Fatal) {
        this.finish(this.operation, false);
      }
    }
  }

  private bindingMatches(binding: CoreCapabilityBinding | undefined): boolean {
    return binding !== undefined && binding.localRole === CoreCapabilityRole.Receiver &&
      binding.peerRole === CoreCapabilityRole.Host && binding.projection === this.expectedProjection &&
      binding.transport === CoreCapabilityTransport.Tcp &&
      binding.negotiated === (this.peerVersion === 1);
  }

  private sameMessage(left: CoreCapabilityMessage, right: CoreCapabilityMessage): boolean {
    return left.kind === right.kind && left.generation === right.generation &&
      left.version === right.version && left.capabilities === right.capabilities &&
      left.offererRole === right.offererRole && left.selectorRole === right.selectorRole &&
      left.projection === right.projection && left.transport === right.transport;
  }

  private projection(value: string | undefined): CoreCapabilityProjection | null {
    if (value === undefined || value === 'extend') { return CoreCapabilityProjection.Extend; }
    if (value === 'mirror') { return CoreCapabilityProjection.Mirror; }
    if (value === 'primary') { return CoreCapabilityProjection.Primary; }
    return null;
  }

  private poison(): void {
    this.poisoned = true;
    if (!this.finished && this.operation !== 0) { this.finish(this.operation, false); }
  }

  private finish(operation: number, success: boolean): void {
    if (this.finished || operation <= 0) { return; }
    this.finished = true; this.operation = 0; this.complete(operation, success);
  }
}
