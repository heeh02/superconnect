import { encodeFrame, Channel } from '../protocol/FrameCodec';
import { encodeInput } from '../protocol/InputCodec';
import type { InputEvent } from '../protocol/InputCodec';
import type { InputSender } from './Sender';
import { MotionCoalescer } from './MotionCoalescer';
import type { MotionScheduler } from './MotionCoalescer';
import systemDateTime from '@ohos.systemDateTime';
import { encodeControlText } from '../session/ControlEnvelopeRuntime';

class SystemMotionScheduler implements MotionScheduler {
  nowMs(): number {
    return systemDateTime.getUptime(systemDateTime.TimeType.STARTUP);
  }

  scheduleOnce(callback: () => void, delayMs: number): number {
    return setTimeout(callback, delayMs);
  }

  cancel(timerId: number): void {
    clearTimeout(timerId);
  }
}

// Concrete InputSender: frames a built InputEvent onto the INPUT channel, and committed
// (IME) text onto the CONTROL channel as {"type":"text",...} — byte-identical to the
// original inline sends in Index.ets. Constructed with the transport's frame-send closure
// so input handlers never touch the transport directly.
export class FrameInputSender implements InputSender {
  private send: (bytes: Uint8Array) => void;
  private motion: MotionCoalescer;

  constructor(send: (bytes: Uint8Array) => void, scheduler?: MotionScheduler) {
    this.send = send;
    this.motion = new MotionCoalescer(scheduler ?? new SystemMotionScheduler(),
      (event: InputEvent): void => { this.sendEncodedInput(event); }, 4);
  }

  sendInput(ev: InputEvent): void {
    this.motion.submit(ev);
  }

  sendText(text: string): void {
    this.motion.flush();
    if (text.length === 0) { return; }
    const payload: Uint8Array | null = encodeControlText(text);
    if (payload !== null) this.send(encodeFrame(Channel.CONTROL, 0, payload));
  }

  flushAndReset(): void {
    this.motion.flushAndReset();
  }

  dropAndReset(): void {
    this.motion.discardAndReset();
  }

  private sendEncodedInput(ev: InputEvent): void {
    this.send(encodeFrame(Channel.INPUT, 0, encodeInput(ev)));
  }
}
