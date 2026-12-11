export type SocketWrite = (bytes: Uint8Array) => Promise<void>;

/** One per connection: preserves write order, latches the first failure, and consumes every frame. */
export class OrderedSocketWriter {
  private static readonly MAX_PENDING_MEDIA: number = 4;
  private tail: Promise<void> = Promise.resolve();
  private terminal: boolean = false;
  private terminalError: Error = new Error('socket writer is terminal');
  private outstanding: Map<number, Uint8Array> = new Map<number, Uint8Array>();
  private mediaKind: Map<number, boolean> = new Map<number, boolean>();
  private cancelled: Set<number> = new Set<number>();
  private activeOperation: number = 0;
  private nextOperation: number = 1;
  private write: SocketWrite;

  constructor(write: SocketWrite) { this.write = write; }

  submit(bytes: Uint8Array): Promise<void> {
    return this.enqueue(bytes, null);
  }

  /** Bounded media path: drop queued P-frames, or terminate if an IDR cannot be admitted. */
  submitMedia(bytes: Uint8Array, keyframe: boolean): Promise<void> | null {
    if (this.terminal) { bytes.fill(0); return null; }
    if (this.outstanding.size >= OrderedSocketWriter.MAX_PENDING_MEDIA) {
      let evict: number = 0;
      this.outstanding.forEach((_value: Uint8Array, operationId: number): void => {
        if (evict === 0 && operationId !== this.activeOperation &&
            this.mediaKind.get(operationId) === false) { evict = operationId; }
      });
      if (evict === 0) {
        if (!keyframe) { bytes.fill(0); return null; }
        this.fail(new Error('media send backlog')); bytes.fill(0); return null;
      }
      this.outstanding.get(evict)?.fill(0);
      this.cancelled.add(evict);
      this.outstanding.delete(evict); this.mediaKind.delete(evict);
    }
    return this.enqueue(bytes, keyframe);
  }

  private enqueue(bytes: Uint8Array, keyframe: boolean | null): Promise<void> {
    if (this.terminal) {
      bytes.fill(0);
      return Promise.reject(this.terminalError);
    }
    const operationId: number = this.nextOperation++;
    this.outstanding.set(operationId, bytes);
    if (keyframe !== null) this.mediaKind.set(operationId, keyframe);
    const operation: Promise<void> = this.tail.then(async (): Promise<void> => {
      try {
        if (this.cancelled.delete(operationId)) return;
        if (this.terminal) throw this.terminalError;
        this.activeOperation = operationId;
        await this.write(bytes);
        if (this.terminal) throw this.terminalError;
      } catch (error) {
        this.fail(error);
        throw this.terminalError;
      } finally {
        if (this.activeOperation === operationId) this.activeOperation = 0;
        this.consume(operationId, bytes);
      }
    });
    this.tail = operation.then((): void => {}, (): void => {});
    return operation;
  }

  close(): void {
    if (this.terminal) { return; }
    this.terminal = true;
    this.terminalError = new Error('socket writer closed');
    this.wipeQueued();
  }

  private fail(error: Object): void {
    if (this.terminal) { return; }
    this.terminal = true;
    this.terminalError = error instanceof Error ? error : new Error('socket write failed');
    this.wipeQueued();
  }

  private consume(operationId: number, bytes: Uint8Array): void {
    bytes.fill(0);
    this.outstanding.delete(operationId);
    this.mediaKind.delete(operationId);
  }

  private wipeQueued(): void {
    this.outstanding.forEach((bytes: Uint8Array, operationId: number): void => {
      if (operationId !== this.activeOperation) bytes.fill(0);
    });
    this.mediaKind.clear();
  }
}
