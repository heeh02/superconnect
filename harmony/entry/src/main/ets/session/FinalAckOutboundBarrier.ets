export type OutboundRelease = (channel: number, flags: number, payload: Uint8Array) => void;

interface QueuedOutbound {
  channel: number;
  flags: number;
  payload: Uint8Array;
}

enum BarrierState { Open, FinalPending, Released, Terminal }

const MAX_QUEUED_FRAMES: number = 128;
const MAX_QUEUED_BYTES: number = 32 * 1024 * 1024;

/** Prevents any post-final ordinary payload from being framed before Rust accepts final completion. */
export class FinalAckOutboundBarrier {
  private state: BarrierState = BarrierState.Open;
  private finalIdentity: string = '';
  private finalSettled: boolean = false;
  private queued: QueuedOutbound[] = [];
  private queuedBytes: number = 0;

  beginFinal(
    generation: number,
    operation: number,
    submit: () => Promise<void>,
  ): Promise<void> {
    if (this.state !== BarrierState.Open || !Number.isSafeInteger(generation) ||
        !Number.isSafeInteger(operation) || generation <= 0 || operation <= 0) {
      return Promise.reject(new Error('invalid or duplicate final outbound barrier'));
    }
    this.state = BarrierState.FinalPending;
    this.finalIdentity = generation + ':' + operation;
    let pending: Promise<void>;
    try { pending = submit(); }
    catch (error) {
      this.cancel();
      return Promise.reject(error instanceof Error ? error : new Error('final submission failed'));
    }
    return pending.then((): void => {
      if (this.state !== BarrierState.FinalPending) {
        throw new Error('final outbound barrier cancelled');
      }
      this.finalSettled = true;
    }).catch((error: Error): never => {
      this.cancel();
      throw error;
    });
  }

  submitOrdinary(
    channel: number,
    flags: number,
    payload: Uint8Array,
    send: OutboundRelease,
  ): boolean {
    if (this.state === BarrierState.Open || this.state === BarrierState.Released) {
      try { send(channel, flags, payload); return true; }
      catch (error) { return false; }
      finally { payload.fill(0); }
    }
    if (this.state === BarrierState.Terminal) {
      payload.fill(0); return false;
    }
    if (this.queued.length >= MAX_QUEUED_FRAMES ||
        this.queuedBytes + payload.length > MAX_QUEUED_BYTES) {
      payload.fill(0); this.cancel(); return false;
    }
    this.queued.push({ channel: channel, flags: flags, payload: payload });
    this.queuedBytes += payload.length;
    return true;
  }

  releaseAfterCommitCapabilities(send: OutboundRelease): void {
    if (this.state !== BarrierState.FinalPending || !this.finalSettled ||
        this.finalIdentity.length === 0) {
      throw new Error('final outbound barrier released before Rust acceptance');
    }
    this.state = BarrierState.Released;
    const pending: QueuedOutbound[] = this.queued;
    this.queued = [];
    this.queuedBytes = 0;
    for (let index: number = 0; index < pending.length; index++) {
      const item: QueuedOutbound = pending[index];
      try {
        send(item.channel, item.flags, item.payload);
      } catch (error) {
        this.state = BarrierState.Terminal;
        for (let rest: number = index + 1; rest < pending.length; rest++) {
          pending[rest].payload.fill(0);
        }
        throw error instanceof Error ? error : new Error('queued outbound release failed');
      } finally {
        item.payload.fill(0);
      }
    }
  }

  cancel(): void {
    if (this.state === BarrierState.Terminal) { return; }
    this.state = BarrierState.Terminal;
    for (const item of this.queued) item.payload.fill(0);
    this.queued = [];
    this.queuedBytes = 0;
  }
}
