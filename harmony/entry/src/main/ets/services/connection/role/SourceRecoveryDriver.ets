import {
  SourceConnectionEffect,
  SourceConnectionEffectKind,
  SourceConnectionFailure,
  SourceConnectionRecoveryRuntime,
  SourceMediaRecoveryEffect,
  SourceMediaRecoveryEffectKind,
  SourceMediaRecoveryRuntime,
  recoveryIdentity,
} from '../../../session/SourceRecoveryRuntime';
import type { RecoveryAnchorIdentity } from '../RecoveryAnchorTransaction';

export interface SourceRecoveryEndpoint {
  address: string;
  port: number;
}

export interface SourceConnectionRecoveryHooks {
  dial: (attempt: number, endpoint: SourceRecoveryEndpoint) => void;
  cancelAttempt: (attempt: number) => void;
  closeSession: (session: number) => void;
  recovering: (reason: number) => void;
  connected: (session: number) => void;
  terminal: (reason: number) => void;
}

/** Drives the canonical Rust connection reducer for one explicitly entered source endpoint. */
export class SourceConnectionRecoveryDriver {
  private readonly runtime: SourceConnectionRecoveryRuntime;
  private readonly hooks: SourceConnectionRecoveryHooks;
  private endpoint: SourceRecoveryEndpoint = { address: '', port: 0 };
  private live: boolean = false;
  private attempt: number = 0;
  private session: number = 0;
  private readonly endpointId: number = 1;
  private readonly timers: Map<number, number> = new Map<number, number>();
  private closed: boolean = false;

  constructor(hooks: SourceConnectionRecoveryHooks) {
    this.runtime = new SourceConnectionRecoveryRuntime();
    this.hooks = hooks;
  }

  start(endpoint: SourceRecoveryEndpoint): void {
    if (this.live || this.closed) { return; }
    this.endpoint = endpoint;
    this.live = true;
    this.execute(this.runtime.start());
  }

  pathChanged(generation: number, available: boolean, defaultRouteReady: boolean): void {
    if (!this.live || this.closed) { return; }
    this.execute(this.runtime.pathChanged(generation, available, defaultRouteReady));
  }

  dialSucceeded(attempt: number): void {
    if (!this.live || this.attempt !== attempt) { return; }
    this.execute(this.runtime.dialSucceeded(attempt));
  }

  dialFailed(attempt: number, failure: SourceConnectionFailure): void {
    if (!this.live || this.attempt !== attempt) { return; }
    this.attempt = 0;
    this.execute(this.runtime.dialFailed(attempt, failure));
  }

  connectionLost(failure: SourceConnectionFailure): void {
    if (!this.live) { return; }
    if (this.session !== 0) {
      const session: number = this.session;
      this.session = 0;
      this.execute(this.runtime.connectionLost(session, failure));
    } else if (this.attempt !== 0) {
      const attempt: number = this.attempt;
      this.attempt = 0;
      this.execute(this.runtime.dialFailed(attempt, failure));
    }
  }

  stop(): void {
    if (this.closed) { return; }
    this.live = false;
    this.clearTimers();
    try { this.execute(this.runtime.userDisconnected()); }
    finally { this.closed = true; this.runtime.close(); }
  }

  private execute(effects: SourceConnectionEffect[]): void {
    for (const effect of effects) {
      switch (effect.kind) {
        case SourceConnectionEffectKind.RefreshDiscovery:
          if (this.live && this.endpoint.address !== '') {
            this.execute(this.runtime.endpointObserved(effect.generation, this.endpointId));
          } else if (this.live) {
            this.execute(this.runtime.discoveryUnavailable(effect.generation));
          }
          break;
        case SourceConnectionEffectKind.WaitForPath:
          this.hooks.recovering(2);
          break;
        case SourceConnectionEffectKind.Dial:
          this.attempt = effect.attempt;
          this.hooks.dial(effect.attempt, this.endpoint);
          break;
        case SourceConnectionEffectKind.CancelAttempt:
          if (this.attempt === effect.attempt) { this.attempt = 0; }
          this.hooks.cancelAttempt(effect.attempt);
          break;
        case SourceConnectionEffectKind.ArmTimer:
          this.armTimer(effect.timer, effect.delayMs);
          break;
        case SourceConnectionEffectKind.CancelTimer:
          this.cancelTimer(effect.timer);
          break;
        case SourceConnectionEffectKind.CloseSession:
          if (this.session === effect.session) { this.session = 0; }
          this.hooks.closeSession(effect.session);
          break;
        case SourceConnectionEffectKind.NotifyRecovering:
          this.hooks.recovering(effect.value);
          break;
        case SourceConnectionEffectKind.NotifyConnected:
          this.attempt = 0; this.session = effect.session;
          this.hooks.connected(effect.session);
          break;
        case SourceConnectionEffectKind.NotifyTerminal:
          this.live = false; this.clearTimers(); this.hooks.terminal(effect.value);
          break;
        default:
          throw new Error('unknown source connection recovery effect');
      }
    }
  }

  private armTimer(token: number, delayMs: number): void {
    this.cancelTimer(token);
    this.timers.set(token, setTimeout((): void => {
      this.timers.delete(token);
      if (this.live && !this.closed) { this.execute(this.runtime.timerFired(token)); }
    }, delayMs));
  }

  private cancelTimer(token: number): void {
    const handle: number | undefined = this.timers.get(token);
    if (handle !== undefined) { clearTimeout(handle); this.timers.delete(token); }
  }

  private clearTimers(): void {
    this.timers.forEach((handle: number): void => { clearTimeout(handle); });
    this.timers.clear();
  }
}

export interface SourceMediaRecoveryHooks {
  requestKeyframe: (attempt: number) => void;
  recovered: (identity: RecoveryAnchorIdentity) => void;
  fallback: (reason: number) => void;
}

/** Uses Rust ScMediaRecovery for receiver-requested reliable-anchor transactions. */
export class SourceMediaRecoveryDriver {
  private readonly runtime: SourceMediaRecoveryRuntime;
  private readonly hooks: SourceMediaRecoveryHooks;
  private readonly generation: number;
  private readonly timers: Map<number, number> = new Map<number, number>();
  private closed: boolean = false;
  private peerSupportsRecovery: boolean = false;

  constructor(generation: number, hooks: SourceMediaRecoveryHooks) {
    this.generation = generation;
    this.hooks = hooks;
    this.runtime = new SourceMediaRecoveryRuntime(generation);
  }

  setPeerSupportsRecovery(supported: boolean): void {
    if (this.closed) { return; }
    this.peerSupportsRecovery = supported;
    if (!supported && this.runtime.snapshot().state !== 1) {
      this.execute(this.runtime.routeUnavailable(this.generation));
    }
  }

  requested(): void {
    if (this.closed) { return; }
    const state: number = this.runtime.snapshot().state;
    if (state === 6) {
      this.hooks.requestKeyframe(0);
      return;
    }
    if (state !== 1) { return; }
    if (!this.peerSupportsRecovery) {
      this.hooks.requestKeyframe(0);
      return;
    }
    this.execute(this.runtime.lossDetected(this.generation));
  }

  needsAnchor(): boolean {
    if (this.closed || !this.peerSupportsRecovery) { return false; }
    const state: number = this.runtime.snapshot().state;
    return state === 2;
  }

  /** Record the keyframe identity in Rust and return it for the paired writer transaction. */
  prepare(sourceFrameId: number): RecoveryAnchorIdentity | null {
    if (!this.needsAnchor()) { return null; }
    const before = this.runtime.snapshot();
    if (before.recoveryId === 0) { return null; }
    const effects: SourceMediaRecoveryEffect[] = this.runtime.anchorPrepared(
      this.generation, before.recoveryId, sourceFrameId);
    let identity: RecoveryAnchorIdentity | null = null;
    for (const effect of effects) {
      if (effect.kind === SourceMediaRecoveryEffectKind.SubmitReliableAnchor) {
        identity = recoveryIdentity(effect.generation, effect.recoveryId, effect.sourceFrameId);
      }
    }
    this.execute(effects);
    return identity;
  }

  /** Advance only after the paired anchor + IDR has completed on the ordered writer. */
  localSubmitted(identity: RecoveryAnchorIdentity): void {
    if (this.closed) { return; }
    const generation: number | null = recoveryValue(
      identity.generationHi, identity.generationLo);
    const recoveryId: number | null = recoveryValue(
      identity.recoveryIdHi, identity.recoveryIdLo);
    if (generation === null || recoveryId === null) { return; }
    this.execute(this.runtime.localSubmitted(generation, recoveryId, identity.sourceFrameId));
  }

  receiverAccepted(identity: RecoveryAnchorIdentity): void {
    if (this.closed) { return; }
    const generation: number | null = recoveryValue(
      identity.generationHi, identity.generationLo);
    const recoveryId: number | null = recoveryValue(
      identity.recoveryIdHi, identity.recoveryIdLo);
    if (generation === null || recoveryId === null) { return; }
    this.execute(this.runtime.receiverAccepted(generation, recoveryId, identity.sourceFrameId));
  }

  receiverOutput(identity: RecoveryAnchorIdentity): void {
    if (this.closed) { return; }
    const generation: number | null = recoveryValue(
      identity.generationHi, identity.generationLo);
    const recoveryId: number | null = recoveryValue(
      identity.recoveryIdHi, identity.recoveryIdLo);
    if (generation === null || recoveryId === null) { return; }
    this.execute(this.runtime.receiverOutput(generation, recoveryId, identity.sourceFrameId));
  }

  close(): void {
    if (this.closed) { return; }
    this.closed = true;
    this.timers.forEach((handle: number): void => { clearTimeout(handle); });
    this.timers.clear();
    this.runtime.close();
  }

  private execute(effects: SourceMediaRecoveryEffect[]): void {
    for (const effect of effects) {
      switch (effect.kind) {
        case SourceMediaRecoveryEffectKind.PauseAuxiliary:
          break;
        case SourceMediaRecoveryEffectKind.RequestReliableAnchor:
          this.hooks.requestKeyframe(effect.value);
          break;
        case SourceMediaRecoveryEffectKind.SubmitReliableAnchor:
          break;
        case SourceMediaRecoveryEffectKind.ArmTimeout:
          this.armTimer(effect.timerId, effect.recoveryId, effect.sourceFrameId, effect.generation);
          break;
        case SourceMediaRecoveryEffectKind.CancelTimeout:
          this.cancelTimer(effect.timerId);
          break;
        case SourceMediaRecoveryEffectKind.ResumeAuxiliary:
        case SourceMediaRecoveryEffectKind.NotifyRecovered:
          this.hooks.recovered(recoveryIdentity(
            effect.generation, effect.recoveryId, effect.sourceFrameId));
          break;
        case SourceMediaRecoveryEffectKind.FallbackReliable:
          this.hooks.fallback(effect.value);
          break;
        default:
          throw new Error('unknown source media recovery effect');
      }
    }
  }

  private armTimer(timerId: number, recoveryId: number, sourceFrameId: number,
                   generation: number): void {
    this.cancelTimer(timerId);
    this.timers.set(timerId, setTimeout((): void => {
      this.timers.delete(timerId);
      if (!this.closed) this.execute(this.runtime.timeout(generation, recoveryId, timerId));
    }, 900));
  }

  private cancelTimer(timerId: number): void {
    const handle: number | undefined = this.timers.get(timerId);
    if (handle !== undefined) { clearTimeout(handle); this.timers.delete(timerId); }
  }
}

function recoveryValue(hi: number, lo: number): number | null {
  if (!Number.isInteger(hi) || !Number.isInteger(lo) || hi < 0 || hi > 0xffffffff ||
      lo < 0 || lo > 0xffffffff) { return null; }
  const value: number = hi * 4294967296 + lo;
  return Number.isSafeInteger(value) && value > 0 ? value : null;
}
