import type { AdmissionAction } from './AdmissionContract';
import { AdmissionActionKind } from './AdmissionContract';

interface TimerRecord {
  handle: number;
  tokenLow: number;
  tokenHigh: number;
}

/** ArkTS owns platform timers; Rust owns which exact owner/token may time out. */
export class AdmissionTimerDriver {
  private timers: Map<number, TimerRecord> = new Map<number, TimerRecord>();
  private onTimeout: (ownerId: number, tokenLow: number, tokenHigh: number) => void;

  constructor(onTimeout: (ownerId: number, tokenLow: number, tokenHigh: number) => void) {
    this.onTimeout = onTimeout;
  }

  execute(action: AdmissionAction): boolean {
    if (action.kind === AdmissionActionKind.CancelTimer) {
      this.cancel(action);
      return true;
    }
    if (action.kind !== AdmissionActionKind.ArmTimer) { return false; }
    this.clear(action.id);
    const ownerId: number = action.id;
    const tokenLow: number = action.tokenLow;
    const tokenHigh: number = action.tokenHigh;
    const handle: number = setTimeout((): void => {
      const current: TimerRecord | undefined = this.timers.get(ownerId);
      if (current === undefined || current.tokenLow !== tokenLow || current.tokenHigh !== tokenHigh) {
        return;
      }
      this.timers.delete(ownerId);
      this.onTimeout(ownerId, tokenLow, tokenHigh);
    }, action.timeoutMs);
    this.timers.set(ownerId, { handle: handle, tokenLow: tokenLow, tokenHigh: tokenHigh });
    return true;
  }

  clear(ownerId: number): void {
    const timer: TimerRecord | undefined = this.timers.get(ownerId);
    if (timer === undefined) { return; }
    clearTimeout(timer.handle);
    this.timers.delete(ownerId);
  }

  dispose(): void {
    this.timers.forEach((timer: TimerRecord): void => clearTimeout(timer.handle));
    this.timers.clear();
  }

  private cancel(action: AdmissionAction): void {
    const timer: TimerRecord | undefined = this.timers.get(action.id);
    if (timer === undefined || timer.tokenLow !== action.tokenLow || timer.tokenHigh !== action.tokenHigh) {
      return;
    }
    this.clear(action.id);
  }
}
