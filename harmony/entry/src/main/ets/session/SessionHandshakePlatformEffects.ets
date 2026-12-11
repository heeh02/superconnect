import { AuthVerdict } from './SessionWireContract';
import type { AuthDecision, AuthGate, ControlMsg } from './SessionWireContract';
import { AuthCrypto } from '../services/wireless/AuthCrypto';
import type { EphemeralKeyPair } from '../services/wireless/AuthCrypto';
import {
  CoreSessionCredentialState, CoreSessionEffectKind, CoreSessionEventKind,
  CoreSessionFatalReason, CoreSessionOrigin, CoreSessionSide,
} from './CoreSessionContract';
import type { CoreSessionEffect, CoreSessionEvent } from './CoreSessionContract';
import { finalAckSubmittedEvent } from './FinalAckWriteCompletion';
import { CoreSecureConnectionRuntime } from './CoreSecureConnectionRuntime';
import type { ProductCapabilityProfileV2 } from './CapabilityIntentProfileV2WireCodec';
import type { ArtifactRecord, DriverCallbacks, EffectExecution } from './SessionHandshakeTypes';
import { SessionArtifactOwner } from './SessionArtifactOwner';
import { SessionAuthenticationEffects } from './SessionAuthenticationEffects';
import { SecureRecordMaterialOwner } from './SecureRecordMaterialOwner';
import { SessionTerminalTransport } from './SessionTerminalTransport';
import type { SessionCapabilityOwner } from './SessionCapabilityDriver';
import { SourceSessionHandshakeEffects } from './SourceSessionHandshakeEffects';

export interface SessionHandshakeEffectHost {
  side: CoreSessionSide;
  origin: () => CoreSessionOrigin;
  ownerId: () => number;
  peerId: () => string;
  /** Rust's identity fact, including the legacy trusted-local fallback. */
  corePeerId: () => string;
  deviceName: () => string;
  clientLocalhost: () => boolean;
  isActive: () => boolean;
  hello: () => ControlMsg | null;
  authorizedCapabilities: () => number;
  capabilityProfile: () => ProductCapabilityProfileV2 | null;
  runtime: () => CoreSecureConnectionRuntime;
  apply: (event: CoreSessionEvent) => Promise<void>;
  armTimer: (token: number, timeoutMs: number) => void;
  cancelTimer: (token: number) => void;
  timerToken: () => number;
  ensureActive: () => void;
  callbacks: DriverCallbacks;
  artifacts: SessionArtifactOwner;
  authentication: SessionAuthenticationEffects;
  recordMaterial: SecureRecordMaterialOwner;
  capability: SessionCapabilityOwner;
  sourceEffects: SourceSessionHandshakeEffects | null;
  terminal: SessionTerminalTransport;
  authGate: () => AuthGate | null;
  ready: () => void;
}

/** Executes Rust session effects; all state transitions remain in Core. */
export class SessionHandshakePlatformEffects {
  private readonly host: SessionHandshakeEffectHost;
  private pendingDecision: AuthDecision | null = null;

  constructor(host: SessionHandshakeEffectHost) { this.host = host; }

  async execute(effect: CoreSessionEffect): Promise<EffectExecution> {
    switch (effect.kind) {
      case CoreSessionEffectKind.OpenTransport:
        return { follow: { kind: CoreSessionEventKind.TransportOpened, operation: effect.operation } };
      case CoreSessionEffectKind.SendHello:
        if (this.host.side !== CoreSessionSide.Initiator || this.host.sourceEffects === null) {
          throw new Error('unexpected responder hello effect');
        }
        await this.host.sourceEffects.sendHello(effect); return {};
      case CoreSessionEffectKind.ArmHandshakeTimer:
        this.host.armTimer(effect.timerToken, 10000); return {};
      case CoreSessionEffectKind.CancelHandshakeTimer:
        this.host.cancelTimer(effect.timerToken); return {};
      case CoreSessionEffectKind.LoadCredential:
        if (this.host.side === CoreSessionSide.Initiator) {
          return { follow: await this.loadSourceCredential(effect) };
        }
        return { follow: await this.loadCredential(effect) };
      case CoreSessionEffectKind.RequestEnrollmentApproval:
        return { follow: await this.requestEnrollmentApproval(effect) };
      case CoreSessionEffectKind.PrepareEnrollment:
        return { follow: await this.host.authentication.prepareEnrollment(
          effect, this.host.authGate(), this.host.peerId(), this.host.isActive) };
      case CoreSessionEffectKind.GenerateChallenge:
        return { follow: { kind: CoreSessionEventKind.ChallengeGenerated, operation: effect.operation,
          challenge: this.host.artifacts.allocate({ bytes: AuthCrypto.randomBytes(32) }) } };
      case CoreSessionEffectKind.SendHelloAck: {
        try {
          const challenge: Uint8Array | null = this.optionalBytes(effect.challenge);
          this.host.recordMaterial.captureResponder(challenge);
          this.host.callbacks.sendHelloAck(challenge, effect.enrollment,
            this.optionalKeyPair(effect.localEnrollmentKey)?.pubX963_65 ?? null);
          return {};
        } finally { this.host.artifacts.remove(effect.localEnrollmentKey); }
      }
      case CoreSessionEffectKind.SendEnrollment:
        this.host.authentication.sendEnrollment(effect.envelope,
          (payload: Uint8Array): void => this.host.callbacks.sendControlBytes(payload)); return {};
      case CoreSessionEffectKind.OpenEnrollment:
        if (this.host.side !== CoreSessionSide.Initiator || this.host.sourceEffects === null) {
          throw new Error('unexpected responder enrollment effect');
        }
        this.host.sourceEffects.rememberEnrollment(effect); return {};
      case CoreSessionEffectKind.SendAuth:
        if (this.host.side !== CoreSessionSide.Initiator || this.host.sourceEffects === null) {
          throw new Error('unexpected responder auth effect');
        }
        await this.host.sourceEffects.sendAuth(effect); return {};
      case CoreSessionEffectKind.VerifyPeerProof:
        if (this.host.side !== CoreSessionSide.Responder) throw new Error('unexpected initiator peer proof effect');
        return { follow: this.host.authentication.verifyPeerProof(effect, this.host.peerId()) };
      case CoreSessionEffectKind.ClaimAdmission:
        return { follow: this.claimAdmission(effect) };
      case CoreSessionEffectKind.WriteCredential:
        if (this.host.side === CoreSessionSide.Initiator) {
          return { follow: await this.storeSourceCredential(effect) };
        }
        return { follow: await this.host.authentication.confirmCredentialWrite(
          effect, this.host.authGate(), this.host.peerId(), this.host.isActive) };
      case CoreSessionEffectKind.VerifyMutualProof:
        if (this.host.side !== CoreSessionSide.Initiator || this.host.sourceEffects === null) {
          throw new Error('unexpected responder proof verify effect');
        }
        return { follow: this.host.sourceEffects.verifyMutualProof(effect) };
      case CoreSessionEffectKind.CreateAuthProof:
        if (this.host.side !== CoreSessionSide.Initiator || this.host.sourceEffects === null) {
          throw new Error('unexpected responder auth proof effect');
        }
        return { follow: this.host.sourceEffects.createAuthProof(effect) };
      case CoreSessionEffectKind.CreateMutualProof:
        if (this.host.side !== CoreSessionSide.Responder) throw new Error('unexpected initiator mutual proof effect');
        return { follow: this.host.authentication.createMutualProof(effect, this.host.peerId(),
          (secret: Uint8Array, challenge: Uint8Array): void =>
            this.host.recordMaterial.captureMutual(secret, challenge)) };
      case CoreSessionEffectKind.SubmitFinalAuthAck:
        if (this.host.side !== CoreSessionSide.Responder) throw new Error('unexpected initiator auth ack effect');
        return { follow: await finalAckSubmittedEvent(effect.generation, effect.operation,
          this.host.callbacks.submitFinalControlBytes(
            this.host.authentication.finalAuthAckPayload(effect.proof), effect.generation, effect.operation),
          this.host.isActive) };
      case CoreSessionEffectKind.SubmitFinalHelloAck:
        if (this.host.side !== CoreSessionSide.Responder) throw new Error('unexpected initiator hello ack effect');
        return { follow: await finalAckSubmittedEvent(effect.generation, effect.operation,
          this.host.callbacks.submitFinalHelloAck(effect.generation, effect.operation),
          this.host.isActive) };
      case CoreSessionEffectKind.CommitCapabilities:
        if (this.host.origin() === CoreSessionOrigin.MutualAuthenticationRequired &&
            !this.host.runtime().snapshot().recordsActive) {
          throw new Error('Rust released capabilities without active authenticated records');
        }
        if (this.host.side === CoreSessionSide.Responder) {
          this.host.callbacks.releaseFinalAckOutbound();
        }
        this.host.artifacts.close();
        this.host.capability.begin({ operation: effect.operation, generation: this.host.ownerId(),
          authorizedCapabilities: this.host.authorizedCapabilities(),
          intentProductProfile: this.host.capabilityProfile(),
          peerVersion: this.host.hello()?.capabilityNegotiationVersion,
          peerIntentVersion: this.host.hello()?.capabilityIntentNegotiationVersion,
          projectionMode: this.host.hello()?.projectionMode, sessionLocalRole: effect.mediaRole,
          sessionIdentityMatches: effect.identity === this.host.corePeerId() }); return {};
      case CoreSessionEffectKind.NotifyReady:
        this.host.artifacts.close();
        this.host.ready();
        return { follow: { kind: CoreSessionEventKind.StreamingStarted } };
      case CoreSessionEffectKind.NotifyStreaming:
      case CoreSessionEffectKind.ReleaseAdmission:
      case CoreSessionEffectKind.CancelCredentialWrite:
        return {};
      case CoreSessionEffectKind.NotifyClosed:
        this.host.artifacts.close(); this.host.recordMaterial.close(); return {};
      case CoreSessionEffectKind.CloseTransport:
        return { close: true };
      case CoreSessionEffectKind.NotifyFatal:
        return this.notifyFatal(effect.fatalReason);
      default:
        throw new Error('unexpected session effect ' + effect.kind);
    }
  }

  private async loadCredential(effect: CoreSessionEffect): Promise<CoreSessionEvent> {
    const gate: AuthGate | null = this.host.authGate();
    if (gate === null) return { kind: CoreSessionEventKind.CredentialLoaded,
      operation: effect.operation, credentialState: CoreSessionCredentialState.Unavailable };
    const decision: AuthDecision = await gate.decide(this.host.peerId(), this.host.deviceName(),
      this.host.clientLocalhost(), this.host.ownerId(), this.host.hello()?.pairingToken ?? '');
    this.host.ensureActive(); this.pendingDecision = decision;
    if (decision.verdict === AuthVerdict.Steady) {
      const secret: Uint8Array | null = await gate.secretFor(this.host.peerId());
      try { this.host.ensureActive(); } catch (error) {
        secret?.fill(0);
        throw error instanceof Error ? error : new Error('session owner terminal');
      }
      if (secret !== null && secret.length === 32) return { kind: CoreSessionEventKind.CredentialLoaded,
        operation: effect.operation, credentialState: CoreSessionCredentialState.Present,
        credential: this.host.artifacts.allocate({ bytes: secret }) };
      secret?.fill(0);
    } else if (decision.verdict === AuthVerdict.Enroll) {
      return { kind: CoreSessionEventKind.CredentialLoaded, operation: effect.operation,
        credentialState: CoreSessionCredentialState.Missing };
    }
    return { kind: CoreSessionEventKind.CredentialLoaded, operation: effect.operation,
      credentialState: CoreSessionCredentialState.Unavailable };
  }

  private async loadSourceCredential(effect: CoreSessionEffect): Promise<CoreSessionEvent> {
    const gate: AuthGate | null = this.host.authGate();
    const load: ((peerId: string) => Promise<Uint8Array | null>) | undefined =
      gate?.sourceCredentialFor;
    if (load === undefined) {
      return { kind: CoreSessionEventKind.CredentialLoaded, operation: effect.operation,
        credentialState: CoreSessionCredentialState.Unavailable };
    }
    const secret: Uint8Array | null = await load(this.host.peerId());
    try {
      this.host.ensureActive();
      if (secret === null) {
        return { kind: CoreSessionEventKind.CredentialLoaded, operation: effect.operation,
          credentialState: CoreSessionCredentialState.Missing };
      }
      if (secret.length !== 32) {
        return { kind: CoreSessionEventKind.CredentialLoaded, operation: effect.operation,
          credentialState: CoreSessionCredentialState.Unavailable };
      }
      const credential: number = this.host.artifacts.allocate({ bytes: secret });
      return { kind: CoreSessionEventKind.CredentialLoaded, operation: effect.operation,
        credentialState: CoreSessionCredentialState.Present, credential: credential };
    } catch (error) {
      secret?.fill(0);
      throw error instanceof Error ? error : new Error('source credential load failed');
    } finally {
      if (secret !== null && secret.length !== 32) secret.fill(0);
    }
  }

  private async storeSourceCredential(effect: CoreSessionEffect): Promise<CoreSessionEvent> {
    const gate: AuthGate | null = this.host.authGate();
    const store: ((peerId: string, deviceName: string, candidate: Uint8Array) =>
      Promise<boolean>) | undefined = gate?.storeSourceCredential;
    let success: boolean = false;
    try {
      const candidate: Uint8Array = this.host.artifacts.get(effect.credential).bytes ?? new Uint8Array();
      if (store !== undefined && candidate.length === 32) {
        success = await store(this.host.peerId(), this.host.deviceName(), candidate);
        if (!this.host.isActive()) success = false;
      }
    } catch (error) { success = false; }
    finally { this.host.artifacts.remove(effect.credential); }
    return { kind: CoreSessionEventKind.CredentialWriteCompleted,
      operation: effect.operation, success: success };
  }

  private async requestEnrollmentApproval(effect: CoreSessionEffect): Promise<CoreSessionEvent> {
    this.host.callbacks.pairingPromptStarted();
    const token: number = this.host.timerToken();
    if (token !== 0) this.host.armTimer(token, 75000);
    let approved: boolean = false;
    try { approved = await (this.pendingDecision?.approve ?? Promise.resolve(false)); } catch (e) {}
    this.host.ensureActive();
    return { kind: CoreSessionEventKind.EnrollmentApproved, operation: effect.operation, approved: approved };
  }

  private claimAdmission(effect: CoreSessionEffect): CoreSessionEvent {
    if (!this.host.callbacks.claimAdmission()) return { kind: CoreSessionEventKind.AdmissionClaimFailed,
      operation: effect.operation };
    return { kind: CoreSessionEventKind.AdmissionClaimSucceeded, operation: effect.operation,
      admissionClaim: this.host.ownerId() };
  }

  private notifyFatal(reason: CoreSessionFatalReason): EffectExecution {
    this.host.artifacts.close(); this.host.recordMaterial.close();
    if (reason === CoreSessionFatalReason.AdmissionRejected) {
      this.host.callbacks.admissionRejected(); return { closeHandled: true };
    }
    if (reason === CoreSessionFatalReason.TransportFailed) return {};
    this.host.terminal.bestEffort((): void => this.host.callbacks.sendSessionFatalError(reason),
      'failed to send terminal CONTROL error'); return {};
  }

  private optionalBytes(id: number): Uint8Array | null {
    if (id === 0) return null;
    const value: Uint8Array | undefined = this.host.artifacts.get(id).bytes;
    if (value === undefined) throw new Error('session artifact is not bytes');
    return value;
  }

  private optionalKeyPair(id: number): EphemeralKeyPair | null {
    if (id === 0) return null;
    return this.host.artifacts.get(id).keyPair ?? null;
  }
}
