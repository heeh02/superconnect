import type { InputEvent } from '../protocol/InputCodec';
import { InputType } from '../protocol/InputCodec';
import { FrameInputSender } from './FrameInputSender';
import type { InputSender } from './Sender';
import {
  CoreInputKind,
  CoreInputOwnershipEffectKind,
  CoreInputOwnershipEventKind,
  CoreInputOwnershipState,
  CoreInputResetOutcome,
} from './CoreInputOwnershipContract';
import type {
  CoreInputOwnershipEffect,
  CoreInputOwnershipEvent,
} from './CoreInputOwnershipContract';
import { CoreInputOwnershipRuntime } from './CoreInputOwnershipRuntime';

const MAX_EXACT_INTEGER: number = 9007199254740991;

interface OwnershipWork {
  event: CoreInputOwnershipEvent;
  input: InputEvent | null;
  text: string;
}

export interface ReceiverInputOwnershipHooks {
  sendReset: (reason: string) => boolean;
  ownershipChanged: (state: CoreInputOwnershipState) => void;
  fatal: (reason: number) => void;
  log: (message: string) => void;
}

/**
 * Harmony platform driver for ScInputOwnership. It only captures payloads and executes Rust
 * effects. Arming/remote/releasing, generations, sequence admission and reset obligations are
 * never inferred from UI visibility or socket strings.
 */
export class ReceiverInputOwnershipDriver implements InputSender {
  private readonly core: CoreInputOwnershipRuntime = new CoreInputOwnershipRuntime();
  private readonly wire: FrameInputSender;
  private readonly hooks: ReceiverInputOwnershipHooks;
  private pending: OwnershipWork[] = [];
  private dispatching: boolean = false;
  private transportActive: boolean = false;
  private captureRequested: boolean = false;
  private failedClosed: boolean = false;
  private state: CoreInputOwnershipState = CoreInputOwnershipState.Local;
  private generation: number = 0;
  private nextGeneration: number = 1;
  private nextInputSequence: number = 1;
  private releaseReason: string = 'release';

  constructor(sendFrame: (bytes: Uint8Array) => void, hooks: ReceiverInputOwnershipHooks) {
    this.wire = new FrameInputSender(sendFrame);
    this.hooks = hooks;
  }

  isAvailable(): boolean { return this.core.isAvailable() && !this.failedClosed; }

  transportConnected(): void {
    this.transportActive = true;
    if (this.captureRequested && this.state === CoreInputOwnershipState.Local) {
      this.begin();
    }
  }

  connectionLost(): void {
    this.captureRequested = false;
    this.transportActive = false;
    this.wire.dropAndReset();
    if (this.generation > 0) {
      this.releaseReason = 'disconnect';
      this.submit({
        kind: CoreInputOwnershipEventKind.ConnectionLost,
        generation: this.generation,
      });
    }
  }

  setCaptureEnabled(enabled: boolean, reason: string): void {
    if (this.failedClosed) { return; }
    this.captureRequested = enabled;
    if (enabled) {
      if (this.transportActive && this.state === CoreInputOwnershipState.Local) { this.begin(); }
      return;
    }
    if (this.generation === 0 || this.state === CoreInputOwnershipState.Local ||
        this.state === CoreInputOwnershipState.Releasing) {
      this.wire.dropAndReset();
      return;
    }
    // Drain an already-admitted motion tail before Rust orders input_reset. Nothing can be emitted
    // after the release event because captureRequested is already false.
    if (this.transportActive) { this.wire.flushAndReset(); }
    else { this.wire.dropAndReset(); }
    this.releaseReason = reason;
    this.submit({
      kind: reason === 'fullscreen_exit' && this.state === CoreInputOwnershipState.Remote
        ? CoreInputOwnershipEventKind.EscapeGesture
        : CoreInputOwnershipEventKind.ReleaseRequested,
      generation: this.generation,
    });
  }

  sendInput(event: InputEvent): void {
    const kind: CoreInputKind = event.type === InputType.KeyDown || event.type === InputType.KeyUp
      ? CoreInputKind.Key : CoreInputKind.Pointer;
    this.route(kind, event, '');
  }

  sendText(text: string): void {
    if (text.length === 0) { return; }
    this.route(CoreInputKind.Key, null, text);
  }

  flushAndReset(): void {
    if (this.transportActive && this.state === CoreInputOwnershipState.Remote) {
      this.wire.flushAndReset();
    } else {
      this.wire.dropAndReset();
    }
  }

  private begin(): void {
    if (!this.isAvailable() || this.nextGeneration > MAX_EXACT_INTEGER) {
      this.failClosed(0, 'input ownership generation exhausted');
      return;
    }
    const value: number = this.nextGeneration;
    this.nextGeneration += 1;
    this.submit({ kind: CoreInputOwnershipEventKind.Begin, generation: value });
  }

  private route(kind: CoreInputKind, input: InputEvent | null, text: string): void {
    if (!this.captureRequested || !this.transportActive ||
        this.state !== CoreInputOwnershipState.Remote || this.generation === 0 ||
        this.nextInputSequence > MAX_EXACT_INTEGER) {
      return;
    }
    const sequence: number = this.nextInputSequence;
    this.nextInputSequence += 1;
    this.submit({
      kind: CoreInputOwnershipEventKind.Input,
      generation: this.generation,
      sequence: sequence,
      inputKind: kind,
    }, input, text);
  }

  private submit(event: CoreInputOwnershipEvent,
                 input: InputEvent | null = null,
                 text: string = ''): void {
    if (!this.isAvailable() || event.generation <= 0) { return; }
    this.pending.push({ event: event, input: input, text: text });
    if (this.dispatching) { return; }
    this.dispatching = true;
    while (this.pending.length > 0 && !this.failedClosed) {
      const work: OwnershipWork = this.pending.shift() as OwnershipWork;
      try {
        this.execute(this.core.apply(work.event), work);
      } catch (e) {
        this.failClosed(work.event.generation, 'Rust input ownership apply failed');
      }
    }
    this.dispatching = false;
  }

  private execute(effects: CoreInputOwnershipEffect[], work: OwnershipWork): void {
    for (const effect of effects) {
      if (effect.kind === CoreInputOwnershipEffectKind.InstallDriver) {
        this.submit({
          kind: this.captureRequested && this.transportActive
            ? CoreInputOwnershipEventKind.DriverReady
            : CoreInputOwnershipEventKind.DriverFailed,
          generation: effect.generation,
          driverOperationId: effect.driverOperationId,
        });
      } else if (effect.kind === CoreInputOwnershipEffectKind.ForwardInput) {
        if (effect.generation !== work.event.generation ||
            effect.sequence !== work.event.sequence) { continue; }
        if (work.input !== null) { this.wire.sendInput(work.input); }
        else if (work.text.length > 0) { this.wire.sendText(work.text); }
      } else if (effect.kind === CoreInputOwnershipEffectKind.SendRemoteReset) {
        const sent: boolean = this.transportActive && this.hooks.sendReset(this.releaseReason);
        this.submit({
          kind: CoreInputOwnershipEventKind.ResetSendSettled,
          generation: effect.generation,
          remoteResetId: effect.remoteResetId,
          resetOutcome: sent ? CoreInputResetOutcome.Sent : CoreInputResetOutcome.TransportUnavailable,
        });
      } else if (effect.kind === CoreInputOwnershipEffectKind.ReleaseDriver) {
        this.wire.dropAndReset();
        this.submit({
          kind: CoreInputOwnershipEventKind.DriverReleased,
          generation: effect.generation,
          driverOperationId: effect.driverOperationId,
        });
      } else if (effect.kind === CoreInputOwnershipEffectKind.OwnershipChanged) {
        this.state = effect.value as CoreInputOwnershipState;
        this.generation = this.state === CoreInputOwnershipState.Local ? 0 : effect.generation;
        if (this.state === CoreInputOwnershipState.Arming) { this.nextInputSequence = 1; }
        if (this.state === CoreInputOwnershipState.Local) {
          this.releaseReason = 'release';
        }
        this.hooks.ownershipChanged(this.state);
      } else if (effect.kind === CoreInputOwnershipEffectKind.Fatal) {
        this.hooks.fatal(effect.value);
      } else {
        this.failClosed(effect.generation, 'unknown input ownership effect');
        return;
      }
    }
  }

  private failClosed(generation: number, message: string): void {
    if (this.failedClosed) { return; }
    this.failedClosed = true;
    this.captureRequested = false;
    this.transportActive = false;
    this.pending = [];
    this.wire.dropAndReset();
    this.state = CoreInputOwnershipState.Local;
    this.generation = 0;
    this.core.dispose();
    this.hooks.ownershipChanged(CoreInputOwnershipState.Local);
    this.hooks.log(message + ' generation=' + generation);
    this.hooks.fatal(0);
  }
}
