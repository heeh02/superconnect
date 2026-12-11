import hilog from '@ohos.hilog';
import { stablePeerId } from '../services/DeviceIdentity';
import { AuthCrypto } from '../services/wireless/AuthCrypto';
import { ACTIVE_SESSION_AUTH, SessionAuthCryptography } from '../services/wireless/SessionAuthCryptography';
import {
  CoreSessionEventKind, CoreSessionMediaRole, CoreSessionOrigin,
  CoreSessionPhase, CoreSessionSide,
} from './CoreSessionContract';
import type { CoreSessionEffect, CoreSessionEvent } from './CoreSessionContract';
import { CoreSecureConnectionRuntime } from './CoreSecureConnectionRuntime';
import { CoreSecureConnectionEffectKind } from './CoreSecureConnectionContract';
import type {
  CoreSecureConnectionEffect, CoreSecureInboundFrame,
} from './CoreSecureConnectionContract';
import { SessionCapabilityDriver } from './SessionCapabilityDriver';
import type { SessionCapabilityOwner } from './SessionCapabilityDriver';
import { SourceCapabilityDriver } from './SourceCapabilityDriver';
import type { AuthGate, ControlMsg, LogFn } from './SessionWireContract';
import type { ProductCapabilityProfileV2 } from './CapabilityIntentProfileV2WireCodec';
import { AuthWireKind } from './AuthWireRuntime';
import type { AuthWireMessage } from './AuthWireRuntime';
import { ControlEnvelopeErrorReason } from './ControlEnvelopeKinds.generated';
import type { ArtifactRecord, DriverCallbacks, EffectExecution } from './SessionHandshakeTypes';
import { SessionArtifactOwner } from './SessionArtifactOwner';
import { SessionAuthenticationEffects } from './SessionAuthenticationEffects';
import { SecureRecordMaterialOwner } from './SecureRecordMaterialOwner';
import { SessionTerminalTransport } from './SessionTerminalTransport';
import { SourceSessionHandshakeEffects } from './SourceSessionHandshakeEffects';
import { SessionHandshakePlatformEffects } from './SessionHandshakePlatformEffects';
const MAX_ARTIFACTS: number = 48;
export type { DriverCallbacks } from './SessionHandshakeTypes';
export class SessionHandshakeDriver {
  private readonly side: CoreSessionSide;
  private readonly mediaRole: CoreSessionMediaRole;
  private readonly log: LogFn;
  private readonly callbacks: DriverCallbacks;
  private readonly crypto: SessionAuthCryptography = ACTIVE_SESSION_AUTH;
  private readonly capability: SessionCapabilityOwner;
  private readonly authentication: SessionAuthenticationEffects;
  private readonly terminal: SessionTerminalTransport;
  private runtime: CoreSecureConnectionRuntime | null = null;
  private serial: Promise<void> = Promise.resolve();
  private disposed: boolean = false;
  private failed: boolean = false;
  private readyState: boolean = false;
  private ownerId: number = 0;
  private clientLocalhost: boolean = false;
  private clientInfoResolved: boolean = false;
  private origin: CoreSessionOrigin = CoreSessionOrigin.MutualAuthenticationRequired;
  private authGate: AuthGate | null = null;
  private peerId: string = '';
  private corePeerId: string = '';
  private deviceName: string = 'Mac';
  private hello: ControlMsg | null = null;
  private artifacts: SessionArtifactOwner = new SessionArtifactOwner(MAX_ARTIFACTS);
  private timerHandle: number = -1;
  private timerToken: number = 0;
  private udpVideoVersion: number = 0;
  private udpVideoPort: number = 0;
  private peerUdpVideoVersionValue: number = 0;
  private peerFrameMetaVersionValue: number = 1;
  private authorizedCapabilities: number = 0;
  private capabilityIntentProductProfile: ProductCapabilityProfileV2 | null = null;
  private readonly recordMaterial: SecureRecordMaterialOwner = new SecureRecordMaterialOwner();
  private readonly sourceEffects: SourceSessionHandshakeEffects | null;
  private readonly effectExecutor: SessionHandshakePlatformEffects;
  constructor(log: LogFn, callbacks: DriverCallbacks,
              side: CoreSessionSide = CoreSessionSide.Responder,
              mediaRole: CoreSessionMediaRole = CoreSessionMediaRole.Receiver) {
    this.log = log;
    this.callbacks = callbacks;
    this.side = side;
    this.mediaRole = mediaRole;
    this.terminal = new SessionTerminalTransport(callbacks.closeTransport, log);
    this.authentication = new SessionAuthenticationEffects(this.artifacts, this.crypto);
    this.sourceEffects = this.side === CoreSessionSide.Initiator
      ? new SourceSessionHandshakeEffects(callbacks, this.crypto, this.artifacts,
        this.authentication, this.recordMaterial, {
          runtime: (): CoreSecureConnectionRuntime => this.requireRuntime(),
          apply: (event: CoreSessionEvent): Promise<void> => this.apply(event),
          drain: (effects: CoreSecureConnectionEffect[]): Promise<void> => this.drain(effects),
          allocate: (record: ArtifactRecord): number => this.allocate(record),
          localPeerId: (): string => stablePeerId(),
          peerId: (): string => this.peerId,
          origin: (): CoreSessionOrigin => this.origin,
          setPeer: (peerId: string, deviceName: string, message: ControlMsg): void => {
            this.peerId = peerId; this.corePeerId = peerId; this.deviceName = deviceName;
            this.hello = message;
          },
        }) : null;
    let capability: SessionCapabilityOwner;
    if (this.side === CoreSessionSide.Initiator) {
      capability = new SourceCapabilityDriver(
        (payload: Uint8Array): void => callbacks.sendControlBytes(payload),
        (operation: number, success: boolean): void => {
          this.enqueue(async (): Promise<void> => this.apply({ kind: CoreSessionEventKind.CapabilitiesCommitted,
            operation: operation, success: success }));
        },
        (): void => this.failClosed(), log, callbacks.sendControlBytesCompleted);
    } else {
      capability = new SessionCapabilityDriver(
      (operation: number, success: boolean): void => {
        this.enqueue(async (): Promise<void> => this.apply({ kind: CoreSessionEventKind.CapabilitiesCommitted,
          operation: operation, success: success }));
      },
      (): void => this.failClosed(),
      log,
      callbacks.sendControlBytes,
      );
    }
    this.capability = capability;
    this.effectExecutor = new SessionHandshakePlatformEffects({
      side: this.side,
      origin: (): CoreSessionOrigin => this.origin,
      ownerId: (): number => this.ownerId,
      peerId: (): string => this.peerId,
      corePeerId: (): string => this.corePeerId,
      deviceName: (): string => this.deviceName,
      clientLocalhost: (): boolean => this.clientLocalhost,
      isActive: (): boolean => !this.disposed && !this.failed,
      hello: (): ControlMsg | null => this.hello,
      authorizedCapabilities: (): number => this.authorizedCapabilities,
      capabilityProfile: (): ProductCapabilityProfileV2 | null => this.capabilityIntentProductProfile,
      runtime: (): CoreSecureConnectionRuntime => this.requireRuntime(),
      apply: (event: CoreSessionEvent): Promise<void> => this.apply(event),
      armTimer: (token: number, timeoutMs: number): void => this.armTimer(token, timeoutMs),
      cancelTimer: (token: number): void => this.cancelTimer(token),
      timerToken: (): number => this.timerToken,
      ensureActive: (): void => this.ensureActive(),
      callbacks: this.callbacks,
      artifacts: this.artifacts,
      authentication: this.authentication,
      recordMaterial: this.recordMaterial,
      capability: this.capability,
      sourceEffects: this.sourceEffects,
      terminal: this.terminal,
      authGate: (): AuthGate | null => this.authGate,
      ready: (): void => {
        if (!this.readyState) { this.readyState = true; this.callbacks.ready(); }
      },
    });
  }
  setOwnerId(ownerId: number): void { this.ownerId = ownerId; this.tryInitialize(); }
  setAuthGate(gate: AuthGate): void { this.authGate = gate; }
  setCapabilityAuthorization(bits: number): void { this.authorizedCapabilities = bits; }
  setCapabilityIntentProductProfile(profile: ProductCapabilityProfileV2): void {
    this.capabilityIntentProductProfile = profile; }
  setClientLocalhost(localhost: boolean): void {
    this.clientLocalhost = localhost; this.clientInfoResolved = true; this.tryInitialize();
  }
  setUdpVideoCapability(version: number, port: number): void {
    this.udpVideoVersion = Math.max(0, version); this.udpVideoPort = Math.max(0, port);
  }
  remotePeerId(): string { return this.peerId; }
  ownerGeneration(): number { return this.ownerId; }
  peerUdpVideoVersion(): number { return this.peerUdpVideoVersionValue; }
  peerFrameMetaVersion(): number { return this.peerFrameMetaVersionValue; }
  /** Optional receiver media-recovery capability; absence is the reliable-only contract. */
  peerMediaRecoveryVersion(): number { return this.hello?.mediaRecoveryVersion ?? 0; }
  isReady(): boolean { return this.readyState; }
  hasAuthenticatedRecords(): boolean {
    return this.runtime?.snapshot().recordsActive === true;
  }
  sealFrame(channel: number, flags: number, payload: Uint8Array): Uint8Array {
    const runtime: CoreSecureConnectionRuntime = this.requireRuntime();
    try { return runtime.sealFrame(channel, flags, payload); }
    catch (e) { this.drainDataFailure(runtime); throw new Error('secure frame seal failed'); }
  }
  sealVideoFrame(fields: Uint32Array, payload: Uint8Array): Promise<Uint8Array> {
    return this.requireRuntime().sealVideoFrame(fields, payload);
  }
  pushBytes(data: Uint8Array): CoreSecureInboundFrame[] {
    const runtime: CoreSecureConnectionRuntime = this.requireRuntime();
    try { return runtime.push(data); }
    catch (e) { this.drainDataFailure(runtime); throw new Error('secure frame push failed'); }
  }
  /** Advance one coalesced Core frame after the previous frame's route/effects complete. */
  advanceBuffered(): CoreSecureInboundFrame[] {
    const runtime: CoreSecureConnectionRuntime = this.requireRuntime();
    try { return runtime.advanceBuffered(); }
    catch (e) { this.drainDataFailure(runtime); throw new Error('secure buffered advance failed'); }
  }
  handleHello(message: ControlMsg): Promise<void> {
    return this.enqueue(async (): Promise<void> => this.receiveHello(message)); }
  handleHelloAck(message: ControlMsg): Promise<void> {
    return this.enqueue(async (): Promise<void> => {
      if (this.sourceEffects !== null) await this.sourceEffects.receiveHelloAck(message);
    }); }
  handleAuth(message: AuthWireMessage): Promise<void> {
    return this.enqueue(
      async (): Promise<void> => this.receiveAuth(message),
      (): void => this.wipeAuthMessage(message),
    ); }
  handleAuthAck(message: AuthWireMessage): Promise<void> {
    return this.enqueue(
      async (): Promise<void> => {
        if (this.sourceEffects !== null) await this.sourceEffects.receiveAuthAck(message);
      },
      (): void => this.wipeAuthMessage(message),
    ); }
  handlePairSecret(message: AuthWireMessage): Promise<void> {
    return this.enqueue(
      async (): Promise<void> => {
        if (this.sourceEffects !== null) await this.sourceEffects.receivePairSecret(message);
      },
      (): void => this.wipeAuthMessage(message),
    ); }
  handleCapability(raw: Uint8Array): Promise<void> {
    const owned: Uint8Array = raw.slice();
    return this.enqueue(async (): Promise<void> => this.capability.receive(owned)); }
  handleCapabilityIntentProfile(raw: Uint8Array): Promise<void> {
    const owned: Uint8Array = raw.slice();
    return this.enqueue(async (): Promise<void> => this.capability.receiveIntentProfile(owned)); }
  handleCapabilityIntent(raw: Uint8Array): Promise<void> {
    const owned: Uint8Array = raw.slice();
    return this.enqueue(async (): Promise<void> => this.capability.receiveIntent(owned)); }
  requestClose(): Promise<void> {
    return this.enqueue(async (): Promise<void> => this.apply({ kind: CoreSessionEventKind.CloseRequested })); }
  transportFailed(): Promise<void> {
    return this.enqueue(async (): Promise<void> => this.apply({ kind: CoreSessionEventKind.TransportFailed })); }

  /**
   * Wait until this inbound event and any synchronously chained completion have
   * finished. Session uses this before asking Core to expose a coalesced frame.
   */
  async waitForIdle(): Promise<void> {
    while (true) {
      const pending: Promise<void> = this.serial;
      await pending;
      await Promise.resolve();
      if (pending === this.serial) { return; }
    }
  }
  dispose(): void {
    if (this.disposed) { return; }
    this.disposed = true;
    this.clearTimer();
    const runtime: CoreSecureConnectionRuntime | null = this.runtime;
    this.runtime = null;
    this.sourceEffects?.dispose();
    this.capability.dispose();
    if (runtime !== null && runtime.isAvailable()) {
      try { runtime.apply({ kind: CoreSessionEventKind.TransportClosed }); } catch (e) {}
      runtime.dispose();
    }
    this.artifacts.close();
    this.recordMaterial.close();
  }
  private tryInitialize(): void {
    if (!this.clientInfoResolved || this.ownerId <= 0 || this.runtime !== null || this.disposed) { return; }
    this.enqueue(async (): Promise<void> => this.initialize());
  }
  private async initialize(): Promise<void> {
    if (this.runtime !== null || this.disposed) { return; }
    this.origin = this.clientLocalhost || this.authGate === null
      ? CoreSessionOrigin.TrustedLocal : CoreSessionOrigin.MutualAuthenticationRequired;
    this.runtime = new CoreSecureConnectionRuntime({
      generation: this.ownerId, firstOperationId: 2, localEnrollmentKey: 1,
      side: this.side, mediaRole: this.mediaRole,
      origin: this.origin, localIdentity: stablePeerId(),
    });
    if (!this.runtime.isAvailable()) { throw new Error('Rust secure connection ABI unavailable'); }
    await this.apply({ kind: CoreSessionEventKind.Start });
  }
  private enqueue(task: () => Promise<void>, cancelled?: () => void): Promise<void> {
    const next: Promise<void> = this.serial.then(async (): Promise<void> => {
      if (!this.disposed && !this.failed) { await task(); }
      else { cancelled?.(); }
    }).catch((error: Error): void => {
      hilog.error(0x0, 'SCDIAG', 'session task failed %{public}s', error.message); this.failClosed(); });
    this.serial = next;
    return next;
  }
  private failClosed(): void {
    if (this.failed || this.disposed) { return; }
    this.failed = true;
    this.clearTimer();
    this.artifacts.close();
    this.recordMaterial.close();
    this.log('Rust session driver failed closed');
    this.terminal.effectThenClose(
      (): void => this.callbacks.sendControlError(ControlEnvelopeErrorReason.AuthRequired),
      'failed to send terminal CONTROL error');
  }

  private async receiveHello(message: ControlMsg): Promise<void> {
    const runtime: CoreSecureConnectionRuntime = this.requireRuntime();
    if (runtime.snapshot().sessionPhase !== CoreSessionPhase.Hello) { return; }
    await this.drain(runtime.observeRecordVersion(message.recordVersion));
    this.peerId = message.peerId ?? '';
    this.corePeerId = this.peerId;
    if (this.corePeerId.length === 0 && this.origin === CoreSessionOrigin.TrustedLocal) {
      this.corePeerId = 'legacy-local-' + this.ownerId;
    }
    this.deviceName = message.deviceName ?? 'Mac';
    this.peerUdpVideoVersionValue = message.udpVideoVersion ?? 0;
    this.peerFrameMetaVersionValue = message.frameMetaVersion ?? 1;
    this.hello = message;
    let peerKey: number | undefined = undefined;
    if (message.ephPub !== undefined) {
      const decoded: Uint8Array | null = AuthCrypto.tryFromBase64(message.ephPub);
      if (decoded !== null && decoded.length === 65) { peerKey = this.allocate({ bytes: decoded }); }
    }
    await this.apply({
      kind: CoreSessionEventKind.PeerHello, peerIdentity: this.corePeerId,
      authVersion: message.authVersion, peerEnrollmentKey: peerKey,
    });
  }

  private async receiveAuth(message: AuthWireMessage): Promise<void> {
    const runtime: CoreSecureConnectionRuntime = this.requireRuntime();
    if (runtime.snapshot().sessionPhase !== CoreSessionPhase.MutualAuth) {
      this.wipeAuthMessage(message); return;
    }
    const valid: boolean = message.kind === AuthWireKind.Auth && message.proof.length === 32 &&
      message.challenge.length === 32;
    let transferred: boolean = false;
    let proofId: number = 0;
    let challengeId: number = 0;
    try {
      proofId = this.allocate({ bytes: message.proof, invalid: !valid });
      challengeId = this.allocate({ bytes: message.challenge, invalid: !valid });
      transferred = true;
    } finally {
      message.sealedSecret.fill(0); message.pairingSalt.fill(0); message.aeadNonce.fill(0);
      if (!transferred) { message.proof.fill(0); message.challenge.fill(0); }
    }
    await this.apply({
      kind: CoreSessionEventKind.PeerAuth, proof: proofId, peerChallenge: challengeId,
    });
  }

  private async apply(event: CoreSessionEvent): Promise<void> {
    if (this.disposed) { return; }
    const effects: CoreSecureConnectionEffect[] = this.requireRuntime().apply(event);
    await this.drain(effects);
  }

  private async drain(initial: CoreSecureConnectionEffect[]): Promise<void> {
    const pending: CoreSecureConnectionEffect[] = initial.slice();
    let close: boolean = false;
    let closeHandled: boolean = false;
    while (pending.length > 0 && !this.disposed) {
      const effect: CoreSecureConnectionEffect = pending.shift() as CoreSecureConnectionEffect;
      if (effect.kind === CoreSecureConnectionEffectKind.PrepareRecordContext) {
        pending.push(...this.recordMaterial.prepare(this.requireRuntime(), effect.operation));
        continue;
      }
      if (effect.kind === CoreSecureConnectionEffectKind.ActivateRecords) {
        pending.push(...this.requireRuntime().recordsActivated(effect.operation, true));
        continue;
      }
      if (effect.kind === CoreSecureConnectionEffectKind.DisposeRecords) {
        this.recordMaterial.close();
        continue;
      }
      if (effect.kind !== CoreSecureConnectionEffectKind.Session || effect.session === undefined) {
        throw new Error('invalid secure connection effect');
      }
      const result: EffectExecution = await this.executeSession(effect.session);
      close = close || result.close === true;
      closeHandled = closeHandled || result.closeHandled === true;
      if (result.follow !== undefined && !this.disposed) {
        pending.push(...this.requireRuntime().apply(result.follow));
      }
    }
    if (close && !closeHandled && !this.disposed) this.terminal.closeOnce();
  }
  private async executeSession(effect: CoreSessionEffect): Promise<EffectExecution> {
    return this.effectExecutor.execute(effect);
  }

  private armTimer(token: number, timeoutMs: number): void {
    this.clearTimer();
    this.timerToken = token;
    this.timerHandle = setTimeout((): void => {
      if (this.timerToken !== token || this.disposed) { return; }
      this.timerHandle = -1;
      this.enqueue(async (): Promise<void> => this.apply(
        { kind: CoreSessionEventKind.TimerFired, timerToken: token }));
    }, timeoutMs);
    this.callbacks.handshakeTimerArmed();
  }

  private cancelTimer(token: number): void {
    if (this.timerToken === token) { this.clearTimer(); }
  }

  private clearTimer(): void {
    if (this.timerHandle >= 0) { clearTimeout(this.timerHandle); }
    this.timerHandle = -1;
    this.timerToken = 0;
  }

  private allocate(record: ArtifactRecord): number {
    return this.artifacts.allocate(record);
  }

  private wipeAuthMessage(message: AuthWireMessage): void {
    message.proof.fill(0); message.challenge.fill(0); message.sealedSecret.fill(0);
    message.pairingSalt.fill(0); message.aeadNonce.fill(0);
  }

  private ensureActive(): void {
    if (this.disposed || this.failed) { throw new Error('session owner terminal'); }
  }

  private drainDataFailure(runtime: CoreSecureConnectionRuntime): void {
    let effects: CoreSecureConnectionEffect[] = [];
    try { effects = runtime.takeEffects(); } catch (e) { this.failClosed(); return; }
    if (effects.length === 0) this.transportFailed();
    else this.enqueue(async (): Promise<void> => this.drain(effects));
  }

  private requireRuntime(): CoreSecureConnectionRuntime {
    const runtime: CoreSecureConnectionRuntime | null = this.runtime;
    if (runtime === null || !runtime.isAvailable()) {
      throw new Error('Rust secure connection unavailable');
    }
    return runtime;
  }
}
