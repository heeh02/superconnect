/** Rust admission ownership plus the authentication and liveness timer effects it emits. */
import type { AdmissionAction } from '../services/connection/AdmissionContract';
import {
  AdmissionActionKind,
  AdmissionEventKind,
  AdmissionTimerKind,
} from '../services/connection/AdmissionContract';
import { AdmissionTimerDriver } from '../services/connection/AdmissionTimerDriver';
import { CoreSessionAdmission } from '../services/connection/CoreSessionAdmission';
import type { ClientReleaseEvent } from '../services/connection/ClientReleaseLifecycle';
import { releaseEventForAdmissionAction } from '../services/connection/ClientReleaseLifecycle';

export interface AdmissionAcceptance {
  pending: boolean;
  rejected: boolean;
}

export class TcpAdmissionAdapter {
  private admission: CoreSessionAdmission = new CoreSessionAdmission(4);
  private authTimers: AdmissionTimerDriver;
  private watchdogTimers: Map<number, number> = new Map<number, number>();
  private readonly WATCHDOG_MS: number = 10000;
  private log: (message: string) => void;
  private onTimedOut: (ownerId: number, shouldClose: boolean, releases: ClientReleaseEvent[]) => void;
  private onWatchdogTimedOut: (ownerId: number) => void;

  constructor(log: (message: string) => void,
              onTimedOut: (ownerId: number, shouldClose: boolean,
                           releases: ClientReleaseEvent[]) => void,
              onWatchdogTimedOut: (ownerId: number) => void) {
    this.log = log;
    this.onTimedOut = onTimedOut;
    this.onWatchdogTimedOut = onWatchdogTimedOut;
    this.authTimers = new AdmissionTimerDriver(
      (ownerId: number, tokenLow: number, tokenHigh: number): void => {
        this.handleAdmissionTimeout(ownerId, tokenLow, tokenHigh);
      },
    );
    if (!this.admission.isAvailable()) {
      this.log('Rust admission unavailable; refusing new clients');
    }
  }

  accept(ownerId: number): AdmissionAcceptance {
    const actions: AdmissionAction[] = this.admission.apply({
      kind: AdmissionEventKind.Accepted,
      id: ownerId,
    });
    let pending: boolean = false;
    let rejected: boolean = false;
    for (const action of actions) {
      if (action.kind === AdmissionActionKind.ArmTimer &&
          action.timerKind === AdmissionTimerKind.Authentication) {
        pending = true;
        this.executeTimerAction(action);
      } else if (action.kind === AdmissionActionKind.RejectBusy ||
                 action.kind === AdmissionActionKind.RejectCapacity) {
        this.log('rejecting client owner=' + ownerId + ' action=' + action.kind);
        rejected = true;
      }
    }
    return { pending: pending, rejected: rejected };
  }

  authenticate(ownerId: number,
               onClaim: () => void,
               onRelease: (event: ClientReleaseEvent) => void): boolean {
    const actions: AdmissionAction[] = this.admission.apply({
      kind: AdmissionEventKind.Authenticated,
      id: ownerId,
    });
    let claimed: boolean = false;
    for (const action of actions) {
      if (this.executeTimerAction(action)) { continue; }
      if (action.kind === AdmissionActionKind.Claim) {
        claimed = true;
        onClaim();
        continue;
      }
      const releaseEvent: ClientReleaseEvent | null = releaseEventForAdmissionAction(action);
      if (releaseEvent !== null) { onRelease(releaseEvent); }
    }
    return claimed;
  }

  pairingPromptStarted(ownerId: number): void {
    const actions: AdmissionAction[] = this.admission.apply({
      kind: AdmissionEventKind.PairingPrompt,
      id: ownerId,
    });
    for (const action of actions) { this.executeTimerAction(action); }
  }

  handshakeTimerArmed(ownerId: number): void {
    this.authTimers.clear(ownerId);
  }

  activeId(): number {
    return this.admission.activeId();
  }

  touch(ownerId: number): void {
    this.armWatchdog(ownerId, this.WATCHDOG_MS);
  }

  release(ownerId: number): ClientReleaseEvent | null {
    const actions: AdmissionAction[] = this.admission.apply({
      kind: AdmissionEventKind.Closed,
      id: ownerId,
    });
    for (const action of actions) {
      this.executeTimerAction(action);
      const releaseEvent: ClientReleaseEvent | null = releaseEventForAdmissionAction(action);
      if (releaseEvent !== null) { return releaseEvent; }
    }
    return null;
  }

  cleanupOwner(ownerId: number): void {
    this.authTimers.clear(ownerId);
    this.clearWatchdog(ownerId);
  }

  dispose(): void {
    this.authTimers.dispose();
    this.admission.dispose();
    const ownerIds: number[] = [];
    this.watchdogTimers.forEach((timer: number, ownerId: number): void => {
      ownerIds.push(ownerId);
    });
    for (const ownerId of ownerIds) { this.clearWatchdog(ownerId); }
  }

  private executeTimerAction(action: AdmissionAction): boolean {
    const handled: boolean = this.authTimers.execute(action);
    if (handled && action.kind === AdmissionActionKind.ArmTimer &&
        action.timerKind === AdmissionTimerKind.Pairing) {
      // The peer is silent while the user reads the pairing prompt, so align its watchdog.
      this.armWatchdog(action.id, action.timeoutMs);
    }
    return handled;
  }

  private handleAdmissionTimeout(ownerId: number, tokenLow: number, tokenHigh: number): void {
    const actions: AdmissionAction[] = this.admission.apply({
      kind: AdmissionEventKind.TimedOut,
      id: ownerId,
      tokenLow: tokenLow,
      tokenHigh: tokenHigh,
    });
    let shouldClose: boolean = false;
    const releases: ClientReleaseEvent[] = [];
    for (const action of actions) {
      if (action.kind === AdmissionActionKind.Close) { shouldClose = true; }
      const releaseEvent: ClientReleaseEvent | null = releaseEventForAdmissionAction(action);
      if (releaseEvent !== null) { releases.push(releaseEvent); }
    }
    this.onTimedOut(ownerId, shouldClose, releases);
  }

  private armWatchdog(ownerId: number, timeoutMs: number): void {
    this.clearWatchdog(ownerId);
    const timer: number = setTimeout((): void => {
      this.watchdogTimers.delete(ownerId);
      this.log('inbound watchdog timeout owner=' + ownerId + ' — closing half-open client');
      this.onWatchdogTimedOut(ownerId);
    }, timeoutMs);
    this.watchdogTimers.set(ownerId, timer);
  }

  private clearWatchdog(ownerId: number): void {
    const timer: number | undefined = this.watchdogTimers.get(ownerId);
    if (timer !== undefined) {
      clearTimeout(timer);
      this.watchdogTimers.delete(ownerId);
    }
  }
}
