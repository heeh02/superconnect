export enum EnrollmentCommitPhase {
  Prompt = 1,
  Persisting = 2,
  RollingBack = 3,
  CleanupBlocked = 4,
}

export interface EnrollmentPromptTicket {
  generation: number;
  promptId: number;
  approve: Promise<boolean>;
}

export interface EnrollmentCommitToken {
  generation: number;
  ownerId: number;
  peerId: string;
  deviceName: string;
}

interface ActiveEnrollment {
  generation: number;
  promptId: number;
  ownerId: number;
  peerId: string;
  deviceName: string;
  phase: EnrollmentCommitPhase;
  cancelled: boolean;
  settled: boolean;
  resolve: (allow: boolean) => void;
}

/** Single owner for one prompt plus its asynchronous credential commit/rollback. */
export class PairingEnrollmentCommitOwner {
  private active: ActiveEnrollment | null = null;
  private nextGeneration: number = 0;
  private nextPromptId: number = 0;

  isBusy(): boolean { return this.active !== null; }
  revision(): number { return this.nextGeneration; }

  isCleanupBlocked(): boolean {
    return this.active?.phase === EnrollmentCommitPhase.CleanupBlocked;
  }

  beginPrompt(ownerId: number, peerId: string, deviceName: string): EnrollmentPromptTicket | null {
    if (this.active !== null || ownerId <= 0 || peerId.length === 0) { return null; }
    if (this.nextGeneration >= Number.MAX_SAFE_INTEGER || this.nextPromptId >= Number.MAX_SAFE_INTEGER) {
      throw new Error('pairing enrollment identity exhausted');
    }
    this.nextGeneration += 1;
    this.nextPromptId += 1;
    let resolver: ((allow: boolean) => void) | null = null;
    const approve: Promise<boolean> = new Promise<boolean>((resolve: (allow: boolean) => void): void => {
      resolver = resolve;
    });
    if (resolver === null) throw new Error('pairing enrollment resolver unavailable');
    this.active = {
      generation: this.nextGeneration,
      promptId: this.nextPromptId,
      ownerId: ownerId,
      peerId: peerId,
      deviceName: deviceName,
      phase: EnrollmentCommitPhase.Prompt,
      cancelled: false,
      settled: false,
      resolve: resolver,
    };
    return { generation: this.nextGeneration, promptId: this.nextPromptId, approve: approve };
  }

  allow(promptId: number): EnrollmentCommitToken | null {
    const active: ActiveEnrollment | null = this.active;
    if (active === null || active.phase !== EnrollmentCommitPhase.Prompt ||
        active.promptId !== promptId) { return null; }
    active.phase = EnrollmentCommitPhase.Persisting;
    return this.token(active);
  }

  deny(promptId: number): string | null {
    const active: ActiveEnrollment | null = this.active;
    if (active === null || active.phase !== EnrollmentCommitPhase.Prompt ||
        active.promptId !== promptId) { return null; }
    const peerId: string = active.peerId;
    this.settle(active, false);
    this.active = null;
    return peerId;
  }

  cancelPrompt(generation: number): boolean {
    const active: ActiveEnrollment | null = this.active;
    if (active === null || active.phase !== EnrollmentCommitPhase.Prompt ||
        active.generation !== generation) { return false; }
    this.settle(active, false);
    this.active = null;
    return true;
  }

  /** Returns true only when a visible prompt was dismissed. A commit stays busy until cleanup. */
  cancelOwner(ownerId: number): boolean {
    const active: ActiveEnrollment | null = this.active;
    if (active === null || active.ownerId !== ownerId) { return false; }
    return this.cancelActive(active);
  }

  cancelPeer(peerId: string): boolean {
    const active: ActiveEnrollment | null = this.active;
    if (active === null || active.peerId !== peerId) { return false; }
    return this.cancelActive(active);
  }

  private cancelActive(active: ActiveEnrollment): boolean {
    if (active.phase === EnrollmentCommitPhase.Prompt) {
      this.settle(active, false);
      this.active = null;
      return true;
    }
    active.cancelled = true;
    this.settle(active, false);
    return false;
  }

  cancelAll(): boolean {
    const active: ActiveEnrollment | null = this.active;
    if (active === null) { return false; }
    if (active.phase === EnrollmentCommitPhase.Prompt) {
      this.settle(active, false);
      this.active = null;
      return true;
    }
    active.cancelled = true;
    this.settle(active, false);
    return false;
  }

  cancelCommit(token: EnrollmentCommitToken): boolean {
    const active: ActiveEnrollment | null = this.active;
    if (active === null || !this.matches(active, token) ||
        active.phase !== EnrollmentCommitPhase.Persisting) { return false; }
    active.cancelled = true;
    this.settle(active, false);
    return true;
  }

  shouldAcceptPersisted(token: EnrollmentCommitToken): boolean {
    const active: ActiveEnrollment | null = this.active;
    return active !== null && this.matches(active, token) &&
      active.phase === EnrollmentCommitPhase.Persisting && !active.cancelled;
  }

  shouldRollbackPersisted(token: EnrollmentCommitToken): boolean {
    const active: ActiveEnrollment | null = this.active;
    return active !== null && this.matches(active, token) &&
      active.phase === EnrollmentCommitPhase.Persisting && active.cancelled;
  }

  beginRollback(token: EnrollmentCommitToken): boolean {
    const active: ActiveEnrollment | null = this.active;
    if (active === null || !this.matches(active, token) ||
        active.phase !== EnrollmentCommitPhase.Persisting || !active.cancelled) { return false; }
    active.phase = EnrollmentCommitPhase.RollingBack;
    return true;
  }

  acceptPersisted(token: EnrollmentCommitToken): boolean {
    const active: ActiveEnrollment | null = this.active;
    if (active === null || !this.matches(active, token) ||
        active.phase !== EnrollmentCommitPhase.Persisting ||
        active.cancelled) { return false; }
    this.settle(active, true);
    this.active = null;
    return true;
  }

  persistFailed(token: EnrollmentCommitToken): boolean {
    const active: ActiveEnrollment | null = this.active;
    if (active === null || !this.matches(active, token) ||
        active.phase !== EnrollmentCommitPhase.Persisting) {
      return false;
    }
    this.settle(active, false);
    this.active = null;
    return true;
  }

  rollbackSucceeded(token: EnrollmentCommitToken): boolean {
    const active: ActiveEnrollment | null = this.active;
    if (active === null || !this.matches(active, token) ||
        active.phase !== EnrollmentCommitPhase.RollingBack) {
      return false;
    }
    this.settle(active, false);
    this.active = null;
    return true;
  }

  rollbackFailed(token: EnrollmentCommitToken): boolean {
    const active: ActiveEnrollment | null = this.active;
    if (active === null || !this.matches(active, token) ||
        active.phase !== EnrollmentCommitPhase.RollingBack || !active.cancelled) {
      return false;
    }
    active.cancelled = true;
    active.phase = EnrollmentCommitPhase.CleanupBlocked;
    this.settle(active, false);
    return true;
  }

  cleanupResolved(peerId: string): boolean {
    const active: ActiveEnrollment | null = this.active;
    if (active === null || active.phase !== EnrollmentCommitPhase.CleanupBlocked ||
        active.peerId !== peerId) { return false; }
    this.active = null;
    return true;
  }

  private settle(active: ActiveEnrollment, allow: boolean): void {
    if (active.settled) { return; }
    active.settled = true;
    active.resolve(allow);
  }

  private token(active: ActiveEnrollment): EnrollmentCommitToken {
    return {
      generation: active.generation,
      ownerId: active.ownerId,
      peerId: active.peerId,
      deviceName: active.deviceName,
    };
  }

  private matches(active: ActiveEnrollment | null, token: EnrollmentCommitToken): boolean {
    return active !== null && active.generation === token.generation &&
      active.ownerId === token.ownerId && active.peerId === token.peerId;
  }
}
