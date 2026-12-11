import { InputType, InputTool } from '../protocol/InputCodec';
import type { InputEvent } from '../protocol/InputCodec';

export interface MotionScheduler {
  nowMs(): number;
  scheduleOnce(callback: () => void, delayMs: number): number;
  cancel(timerId: number): void;
}

type EmitMotion = (sample: InputEvent) => void;

function copyEvent(event: InputEvent, x: number = event.x, y: number = event.y): InputEvent {
  return {
    type: event.type,
    tool: event.tool,
    buttons: event.buttons,
    flags: event.flags,
    timestampMs: event.timestampMs,
    x: x,
    y: y,
    pressure: event.pressure,
    tiltX: event.tiltX,
    tiltY: event.tiltY,
    scrollX: event.scrollX,
    scrollY: event.scrollY,
    keyCode: event.keyCode,
    pointerId: event.pointerId,
    historical: event.historical === true,
  };
}

// A bounded, pull-free motion gate. It retains at most one latest absolute position and one
// accumulated relative mouse delta. A single one-shot timer flushes the tail even if input stops.
export class MotionCoalescer {
  private readonly scheduler: MotionScheduler;
  private readonly emit: EmitMotion;
  private readonly intervalMs: number;
  private timerId: number = -1;
  private hasSent: boolean = false;
  private lastSentAtMs: number = 0;
  private pendingAbsolute: InputEvent | null = null;
  private pendingRelative: InputEvent | null = null;
  // When both bounded slots are occupied, the most recently updated kind is emitted last.
  private lastPendingKind: number = 0; // 1 = absolute, 2 = relative

  constructor(scheduler: MotionScheduler, emit: EmitMotion, intervalMs: number = 4) {
    this.scheduler = scheduler;
    this.emit = emit;
    this.intervalMs = Math.max(1, intervalMs);
  }

  submit(event: InputEvent): void {
    const isMotion: boolean = event.type === InputType.TouchMove || event.type === InputType.Hover;
    // Historical samples are already ordered snapshots. Send them directly without reading the
    // clock, updating the throttle window, or disturbing the live tail timer.
    if (isMotion && event.historical === true) {
      this.emit(copyEvent(event));
      return;
    }
    if (!isMotion) {
      this.flush();
      this.emit(copyEvent(event));
      return;
    }

    if (event.tool === InputTool.Mouse) {
      const oldX: number = this.pendingRelative?.x ?? 0;
      const oldY: number = this.pendingRelative?.y ?? 0;
      this.pendingRelative = copyEvent(event, oldX + event.x, oldY + event.y);
      this.lastPendingKind = 2;
    } else {
      this.pendingAbsolute = copyEvent(event);
      this.lastPendingKind = 1;
    }

    const now: number = this.scheduler.nowMs();
    if (!this.hasSent || now - this.lastSentAtMs >= this.intervalMs) {
      this.flushAt(now);
      return;
    }
    this.armTimer(this.intervalMs - (now - this.lastSentAtMs));
  }

  // Edge-triggered inputs and text call this before sending their own bytes.
  flush(): void {
    if (!this.hasPending()) {
      this.cancelTimer();
      return;
    }
    this.flushAt(this.scheduler.nowMs());
  }

  // The sender owner calls this before pause/disconnect/reset. Repeated calls are harmless, and the
  // next session's first motion is immediately eligible rather than inheriting an old throttle slot.
  flushAndReset(): void {
    this.flush();
    this.cancelTimer();
    this.hasSent = false;
    this.lastSentAtMs = 0;
  }

  /** Release/fatal boundary: cancel a tail that must never cross an input_reset. */
  discardAndReset(): void {
    this.cancelTimer();
    this.pendingAbsolute = null;
    this.pendingRelative = null;
    this.lastPendingKind = 0;
    this.hasSent = false;
    this.lastSentAtMs = 0;
  }

  private armTimer(delayMs: number): void {
    if (this.timerId >= 0) { return; }
    this.timerId = this.scheduler.scheduleOnce((): void => {
      this.timerId = -1;
      this.onTimer();
    }, Math.max(0, Math.ceil(delayMs)));
  }

  private onTimer(): void {
    if (!this.hasPending()) { return; }
    const now: number = this.scheduler.nowMs();
    const remaining: number = this.intervalMs - (now - this.lastSentAtMs);
    if (this.hasSent && remaining > 0) {
      this.armTimer(remaining);
      return;
    }
    this.flushAt(now);
  }

  private flushAt(now: number): void {
    this.cancelTimer();
    const absolute: InputEvent | null = this.pendingAbsolute;
    const relative: InputEvent | null = this.pendingRelative;
    const lastKind: number = this.lastPendingKind;
    this.pendingAbsolute = null;
    this.pendingRelative = null;
    this.lastPendingKind = 0;

    if (absolute !== null && relative !== null) {
      if (lastKind === 1) {
        this.emit(relative);
        this.emit(absolute);
      } else {
        this.emit(absolute);
        this.emit(relative);
      }
    } else if (absolute !== null) {
      this.emit(absolute);
    } else if (relative !== null) {
      this.emit(relative);
    }
    if (absolute !== null || relative !== null) {
      this.hasSent = true;
      this.lastSentAtMs = now;
    }
  }

  private hasPending(): boolean {
    return this.pendingAbsolute !== null || this.pendingRelative !== null;
  }

  private cancelTimer(): void {
    if (this.timerId < 0) { return; }
    const id: number = this.timerId;
    this.timerId = -1;
    this.scheduler.cancel(id);
  }
}
