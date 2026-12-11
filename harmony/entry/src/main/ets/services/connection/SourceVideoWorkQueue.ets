const MAX_PENDING_VIDEO: number = 3;

export interface SourceVideoWorkItem {
  generation: number;
  bytes: Uint8Array;
  keyframe: boolean;
  ptsUs: number;
}

/** One bounded source-media queue. Native Core owns sealing; this queue owns freshness/backpressure. */
export class SourceVideoWorkQueue {
  private readonly ready: (item: SourceVideoWorkItem) => Promise<void>;
  private readonly failed: (reason: string) => void;
  private readonly items: SourceVideoWorkItem[] = [];
  private running: boolean = false;
  private closed: boolean = false;

  constructor(ready: (item: SourceVideoWorkItem) => Promise<void>,
              failed: (reason: string) => void) {
    this.ready = ready; this.failed = failed;
  }

  enqueue(item: SourceVideoWorkItem): void {
    if (this.closed) { item.bytes.fill(0); return; }
    if (this.items.length >= MAX_PENDING_VIDEO) {
      let evict: number = -1;
      for (let i = 0; i < this.items.length; i++) {
        if (!this.items[i].keyframe) { evict = i; break; }
      }
      if (evict < 0) {
        if (!item.keyframe) { item.bytes.fill(0); return; }
        this.closed = true;
        this.clearItems(); item.bytes.fill(0);
        this.failed('source media queue cannot retain keyframe');
        return;
      }
      this.items[evict].bytes.fill(0);
      this.items.splice(evict, 1);
    }
    this.items.push(item);
    this.pump();
  }

  close(): void {
    if (this.closed) { return; }
    this.closed = true; this.clearItems();
  }

  private pump(): void {
    if (this.running || this.closed || this.items.length === 0) { return; }
    const item: SourceVideoWorkItem = this.items.shift() as SourceVideoWorkItem;
    this.running = true;
    Promise.resolve().then((): Promise<void> => this.ready(item)).then((): void => {
      if (this.closed) { item.bytes.fill(0); return; }
    }).catch((error: Object): void => {
      item.bytes.fill(0);
      this.failed('source media task failed ' + JSON.stringify(error));
    }).finally((): void => {
      this.running = false; this.pump();
    });
  }

  private clearItems(): void {
    for (const item of this.items) item.bytes.fill(0);
    this.items.length = 0;
  }
}
