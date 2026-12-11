import sc from 'libsuperconnect.so';
import type { CoreAdmissionHandle } from 'libsuperconnect.so';
import type { AdmissionAction, AdmissionEvent } from './AdmissionContract';
import {
  AdmissionActionKind,
  AdmissionEventKind,
  AdmissionTimerKind,
} from './AdmissionContract';

const WORDS_PER_EFFECT: number = 8;
const MAX_EFFECTS: number = 4;
const U32_BASE: number = 4294967296;
const MAX_SAFE_INTEGER: number = 9007199254740991;

interface U64Parts {
  low: number;
  high: number;
}

/** Active single-owner adapter. It contains no admission policy; every action is copied from Rust. */
export class CoreSessionAdmission {
  private handle: CoreAdmissionHandle | null = null;

  constructor(maxPending: number = 4) {
    try {
      this.handle = sc.coreAdmissionNew(maxPending);
    } catch (e) {
      this.handle = null;
    }
  }

  isAvailable(): boolean {
    return this.handle !== null;
  }

  apply(event: AdmissionEvent): AdmissionAction[] {
    const handle: CoreAdmissionHandle | null = this.handle;
    if (handle === null) { return this.failClosed(event); }
    const owner: U64Parts | null = this.splitSafeId(event.id);
    if (owner === null) { return this.failClosed(event); }
    const tokenLow: number = event.tokenLow ?? 0;
    const tokenHigh: number = event.tokenHigh ?? 0;
    if (!this.isU32(tokenLow) || !this.isU32(tokenHigh)) {
      return this.failClosed(event);
    }
    try {
      const raw: Uint32Array = sc.coreAdmissionApply(
        handle, event.kind, owner.low, owner.high, tokenLow, tokenHigh,
      );
      return this.decodeEffects(raw);
    } catch (e) {
      this.dispose();
      return this.failClosed(event);
    }
  }

  activeId(): number {
    const handle: CoreAdmissionHandle | null = this.handle;
    if (handle === null) { return -1; }
    try {
      const snapshot: Uint32Array = sc.coreAdmissionSnapshot(handle);
      if (snapshot.length !== 4 || !this.isU32(snapshot[0]) || !this.isU32(snapshot[1]) ||
          !this.isU32(snapshot[2]) || !this.isU32(snapshot[3]) || snapshot[3] === 0 ||
          snapshot[2] > snapshot[3]) {
        this.dispose();
        return -1;
      }
      const value: number = this.joinSafeId(snapshot[0], snapshot[1]);
      return value === 0 ? -1 : value;
    } catch (e) {
      this.dispose();
      return -1;
    }
  }

  dispose(): void {
    const handle: CoreAdmissionHandle | null = this.handle;
    this.handle = null;
    if (handle === null) { return; }
    try { sc.coreAdmissionFree(handle); } catch (e) {}
  }

  private decodeEffects(raw: Uint32Array): AdmissionAction[] {
    if (raw.length > MAX_EFFECTS * WORDS_PER_EFFECT || raw.length % WORDS_PER_EFFECT !== 0) {
      throw new Error('invalid Rust admission effect batch');
    }
    const actions: AdmissionAction[] = [];
    for (let offset: number = 0; offset < raw.length; offset += WORDS_PER_EFFECT) {
      const kind: number = raw[offset];
      const timerKind: number = raw[offset + 1];
      const id: number = this.joinSafeId(raw[offset + 2], raw[offset + 3]);
      const tokenLow: number = raw[offset + 4];
      const tokenHigh: number = raw[offset + 5];
      const timeoutMs: number = this.joinSafeId(raw[offset + 6], raw[offset + 7]);
      if (kind < AdmissionActionKind.ArmTimer || kind > AdmissionActionKind.ActiveReleased || id <= 0 ||
          timerKind < AdmissionTimerKind.None || timerKind > AdmissionTimerKind.Pairing) {
        throw new Error('invalid Rust admission effect');
      }
      const hasToken: boolean = tokenLow !== 0 || tokenHigh !== 0;
      if ((kind === AdmissionActionKind.ArmTimer &&
           (timerKind === AdmissionTimerKind.None || !hasToken || timeoutMs <= 0)) ||
          (kind === AdmissionActionKind.CancelTimer &&
           (timerKind !== AdmissionTimerKind.None || !hasToken || timeoutMs !== 0)) ||
          (kind !== AdmissionActionKind.ArmTimer && kind !== AdmissionActionKind.CancelTimer &&
           (timerKind !== AdmissionTimerKind.None || hasToken || timeoutMs !== 0))) {
        throw new Error('invalid Rust admission effect fields');
      }
      actions.push({
        kind: kind as AdmissionActionKind,
        id: id,
        tokenLow: tokenLow,
        tokenHigh: tokenHigh,
        timerKind: timerKind as AdmissionTimerKind,
        timeoutMs: timeoutMs,
      });
    }
    return actions;
  }

  private failClosed(event: AdmissionEvent): AdmissionAction[] {
    if (event.kind !== AdmissionEventKind.Accepted) { return []; }
    return [{
      kind: AdmissionActionKind.RejectCapacity,
      id: event.id,
      tokenLow: 0,
      tokenHigh: 0,
      timerKind: AdmissionTimerKind.None,
      timeoutMs: 0,
    }];
  }

  private splitSafeId(value: number): U64Parts | null {
    if (!Number.isFinite(value) || Math.floor(value) !== value || value <= 0 || value > MAX_SAFE_INTEGER) {
      return null;
    }
    const high: number = Math.floor(value / U32_BASE);
    return { low: value - high * U32_BASE, high: high };
  }

  private joinSafeId(low: number, high: number): number {
    if (!this.isU32(low) || !this.isU32(high)) { throw new Error('invalid u64 parts'); }
    const value: number = high * U32_BASE + low;
    if (value > MAX_SAFE_INTEGER) { throw new Error('u64 exceeds ArkTS exact integer range'); }
    return value;
  }

  private isU32(value: number): boolean {
    return Number.isFinite(value) && Math.floor(value) === value && value >= 0 && value < U32_BASE;
  }
}
