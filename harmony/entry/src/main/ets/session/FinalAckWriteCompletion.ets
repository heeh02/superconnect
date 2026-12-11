import { CoreSessionEventKind } from './CoreSessionContract';
import type { CoreSessionEvent } from './CoreSessionContract';

export class FinalAckWriteLease {
  private identity: string | null = null;

  submit(generation: number, operation: number, write: () => Promise<void>): Promise<void> {
    if (!Number.isSafeInteger(generation) || !Number.isSafeInteger(operation) ||
        generation <= 0 || operation <= 0 || this.identity !== null) {
      return Promise.reject(new Error('invalid or duplicate final ACK write identity'));
    }
    const identity: string = generation + ':' + operation;
    this.identity = identity;
    let pending: Promise<void>;
    try { pending = write(); }
    catch (error) {
      this.identity = identity + ':failed';
      return Promise.reject(error as Error);
    }
    return pending.then((): void => {
      if (this.identity !== identity) throw new Error('stale final ACK completion');
      this.identity = identity + ':completed';
    }).catch((error: Error): never => {
      if (this.identity === identity) this.identity = identity + ':failed';
      throw error;
    });
  }

  cancel(): void {
    this.identity = (this.identity ?? 'unclaimed') + ':cancelled';
  }
}

/** Frame exactly once, erase the raw final payload, then transfer frame ownership to the writer. */
export function submitFinalAckPayload(
  lease: FinalAckWriteLease,
  generation: number,
  operation: number,
  payload: Uint8Array,
  frame: (payload: Uint8Array) => Uint8Array,
  submitFrame: (bytes: Uint8Array) => Promise<void>,
): Promise<void> {
  try {
    return lease.submit(generation, operation, (): Promise<void> => {
      let framed: Uint8Array;
      try { framed = frame(payload); }
      finally { payload.fill(0); }
      try { return submitFrame(framed); }
      catch (error) {
        framed.fill(0);
        throw error instanceof Error ? error : new Error('final ACK frame submission failed');
      }
    });
  } finally {
    // Invalid/duplicate leases do not invoke the callback; the caller still relinquishes payload.
    payload.fill(0);
  }
}

export async function finalAckSubmittedEvent(
  generation: number,
  operation: number,
  pending: Promise<void>,
  isActive: () => boolean,
): Promise<CoreSessionEvent> {
  let success: boolean = false;
  try {
    await pending;
    if (!isActive()) throw new Error('final ACK owner disposed');
    success = true;
  } catch (error) {}
  return { kind: CoreSessionEventKind.FinalAckSubmitted,
    generation: generation, operation: operation, success: success };
}
