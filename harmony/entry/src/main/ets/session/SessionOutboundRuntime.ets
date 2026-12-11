import { FinalAckOutboundBarrier } from './FinalAckOutboundBarrier';
import { FinalAckWriteLease, submitFinalAckPayload } from './FinalAckWriteCompletion';
import type { SendCompletionFn, SendFn, SendMediaFn } from './SessionWireContract';

export type OutboundFrame = (channel: number, flags: number, payload: Uint8Array) => Uint8Array;

/** Owns final-write identity plus the pre-frame barrier for every ordinary outbound payload. */
export class SessionOutboundRuntime {
  private send: SendFn;
  private sendMedia: SendMediaFn;
  private sendCompleted: SendCompletionFn;
  private frame: OutboundFrame;
  private finalWrite: FinalAckWriteLease = new FinalAckWriteLease();
  private barrier: FinalAckOutboundBarrier = new FinalAckOutboundBarrier();

  constructor(send: SendFn, sendCompleted: SendCompletionFn, frame: OutboundFrame,
              sendMedia?: SendMediaFn) {
    this.send = send;
    this.sendMedia = sendMedia ?? ((bytes: Uint8Array, _keyframe: boolean): Promise<void> => {
      send(bytes); return Promise.resolve();
    });
    this.sendCompleted = sendCompleted;
    this.frame = frame;
  }

  sendOrdinary(channel: number, flags: number, payload: Uint8Array): boolean {
    return this.barrier.submitOrdinary(
      channel, flags, payload,
      (ownedChannel: number, ownedFlags: number, owned: Uint8Array): void =>
        this.send(this.frame(ownedChannel, ownedFlags, owned)),
    );
  }

  /** Returns undefined for malformed input, otherwise the ordinary writer admission result. */
  sendPrepared(bytes: Uint8Array): boolean | undefined {
    if (bytes.length < 6) { return undefined; }
    const view: DataView = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
    const length: number = view.getUint32(2, true);
    if (length !== bytes.length - 6) { return undefined; }
    return this.sendOrdinary(view.getUint8(0), view.getUint8(1), bytes.slice(6));
  }

  /** Source worker returns an already framed/sealed record; transfer its typed keyframe fact. */
  sendSealed(frame: Uint8Array, keyframe: boolean): Promise<void> {
    return this.sendMedia(frame, keyframe);
  }

  sendCompletedFrame(channel: number, flags: number, payload: Uint8Array): Promise<void> {
    let framed: Uint8Array;
    try { framed = this.frame(channel, flags, payload); }
    finally { payload.fill(0); }
    try {
      return this.sendCompleted(framed).finally((): void => { framed.fill(0); });
    } catch (error) {
      framed.fill(0);
      return Promise.reject(error instanceof Error ? error : new Error('critical source write failed'));
    }
  }

  submitFinal(
    channel: number,
    flags: number,
    payload: Uint8Array,
    generation: number,
    operation: number,
  ): Promise<void> {
    let submitted: boolean = false;
    try {
      return this.barrier.beginFinal(generation, operation, (): Promise<void> => {
        submitted = true;
        return submitFinalAckPayload(
          this.finalWrite, generation, operation, payload,
          (owned: Uint8Array): Uint8Array => this.frame(channel, flags, owned),
          (framed: Uint8Array): Promise<void> => this.sendCompleted(framed),
        );
      });
    } finally {
      if (!submitted) payload.fill(0);
    }
  }

  releaseAfterCommitCapabilities(): void {
    this.barrier.releaseAfterCommitCapabilities(
      (channel: number, flags: number, payload: Uint8Array): void =>
        this.send(this.frame(channel, flags, payload)),
    );
  }

  dispose(): void {
    this.barrier.cancel();
    this.finalWrite.cancel();
  }
}
