/*
 * WorkerUdpVideoReceiver — host-side proxy for the Standard worker-thread UDP video receiver.
 * ⚠️ OPEN-CORE: PRIVATE branch ONLY — never merge to public dev/main.
 *
 * Implements the SAME surface as UdpVideoReceiver (IUdpVideoReceiver) but owns a ThreadWorker that runs
 * the socket + reassembly off the UI thread (see workers/UdpVideoWorker.ets). Whole frames arrive here via
 * postMessage (zero-copy ArrayBuffer transfer) and are handed to the native decoder by the caller's onFrame.
 * SAFE FALLBACK: start() resolves 0 if the worker can't construct or bind — the caller then uses the
 * in-UI-thread UdpVideoReceiver, so this change is never worse than before.
 */
import worker, { MessageEvents, ErrorEvent } from '@ohos.worker';

/** Common surface so ReceiverConnection can hold either the worker-backed or the in-UI receiver. */
export interface IUdpVideoReceiver {
  readonly adapterId: number;
  onFrame: ((frame: Uint8Array, isKeyframe: boolean) => void) | null;
  onNeedKeyframe: (() => void) | null;
  onRuntimeFailure: (() => void) | null;
  onProbe: ((token: number) => void) | null;
  start(bindAddress: string, preferredPort: number): Promise<number>;
  setExpectedSource(addr: string): void;
  prepareEpoch(epoch: number, firstFrameSeq: number): void;
  notifyKeyframeReceived(): void;
  stop(): void;
}

let nextUdpAdapterId: number = 0;
export function allocateUdpAdapterId(): number {
  nextUdpAdapterId += 1;
  return nextUdpAdapterId;
}

/** worker → host message shapes. */
interface OutBase { kind: string; }
interface OutBoundMsg { kind: string; port: number; }
interface OutFrameMsg { kind: string; isKeyframe: boolean; payload: ArrayBuffer; }
interface OutProbeMsg { kind: string; token: number; }
/** host → worker message shapes. */
interface InStartMsg { kind: string; bindAddress: string; preferredPort: number; }
interface InSourceMsg { kind: string; addr: string; }
interface InEpochMsg { kind: string; epoch: number; firstFrameSeq: number; }
interface InSignalMsg { kind: string; }

export class WorkerUdpVideoReceiver implements IUdpVideoReceiver {
  readonly adapterId: number = allocateUdpAdapterId();
  private w: worker.ThreadWorker | null = null;
  private log: (s: string) => void;
  private expectedSource: string = '';
  private startCalled: boolean = false;
  private startupSettled: boolean = false;
  private bound: boolean = false;
  private stopped: boolean = false;
  private runtimeFailureReported: boolean = false;
  onFrame: ((frame: Uint8Array, isKeyframe: boolean) => void) | null = null;
  onNeedKeyframe: (() => void) | null = null;
  onRuntimeFailure: (() => void) | null = null;
  onProbe: ((token: number) => void) | null = null;

  constructor(log: (s: string) => void) { this.log = log; }

  start(bindAddress: string, preferredPort: number): Promise<number> {
    return new Promise<number>((resolve: (port: number) => void): void => {
      if (this.startCalled) {
        resolve(0);
        return;
      }
      this.startCalled = true;
      const done = (port: number): void => {
        if (this.startupSettled) { return; }
        this.startupSettled = true;
        this.bound = port > 0;
        resolve(port);
      };
      const failed = (message: string): void => {
        this.log(message);
        if (this.stopped) { return; }
        if (!this.startupSettled) {
          done(0);
        } else if (this.bound) {
          this.reportRuntimeFailure();
        }
      };
      try {
        // scriptURL: relative path from THIS file to the worker, registered in entry/build-profile.json5
        // (buildOption.sourceOption.workers). The robust form under useNormalizedOHMUrl:true.
        this.w = new worker.ThreadWorker('../workers/UdpVideoWorker.ets');
      } catch (e) {
        this.log('UDP worker ctor failed (fallback to UI-thread receiver) ' + JSON.stringify(e));
        done(0); return;
      }
      const w: worker.ThreadWorker = this.w;
      w.onmessage = (e: MessageEvents): void => {
        if (this.stopped || this.w !== w) { return; }
        const base: OutBase = e.data as OutBase;
        if (base.kind === 'bound') {
          const bm: OutBoundMsg = e.data as OutBoundMsg;
          if (bm.port > 0) { this.log('UDP worker bound :' + bm.port); done(bm.port); }
          else { failed('UDP worker bind failed (fallback)'); }
        } else if (base.kind === 'frame') {
          const fm: OutFrameMsg = e.data as OutFrameMsg;
          this.onFrame?.(new Uint8Array(fm.payload), fm.isKeyframe);
        } else if (base.kind === 'probe') {
          const pm: OutProbeMsg = e.data as OutProbeMsg;
          this.onProbe?.(pm.token);
        } else if (base.kind === 'needKeyframe') {
          this.onNeedKeyframe?.();
        } else if (base.kind === 'runtimeFailure') {
          failed('UDP worker reported runtime socket failure');
        }
      };
      w.onerror = (err: ErrorEvent): void => { failed('UDP worker error ' + err.message); };
      w.onexit = (code: number): void => {
        if (this.w === w) { this.w = null; }
        failed('UDP worker exit ' + code);
      };
      if (this.expectedSource.length > 0) {
        const source: InSourceMsg = { kind: 'expectedSource', addr: this.expectedSource };
        try { w.postMessage(source); } catch (e) {
          failed('UDP worker source setup failed ' + JSON.stringify(e));
          return;
        }
      }
      const msg: InStartMsg = {
        kind: 'start',
        bindAddress: bindAddress,
        preferredPort: preferredPort,
      };
      try { w.postMessage(msg); } catch (e) {
        failed('UDP worker start post failed ' + JSON.stringify(e));
      }
    });
  }

  setExpectedSource(addr: string): void {
    this.expectedSource = addr;
    const msg: InSourceMsg = { kind: 'expectedSource', addr: addr };
    try { this.w?.postMessage(msg); } catch (e) { this.reportRuntimeFailure(); }
  }

  prepareEpoch(epoch: number, firstFrameSeq: number): void {
    const msg: InEpochMsg = {
      kind: 'prepareEpoch',
      epoch: epoch >>> 0,
      firstFrameSeq: firstFrameSeq >>> 0,
    };
    try { this.w?.postMessage(msg); } catch (e) { this.reportRuntimeFailure(); }
  }

  notifyKeyframeReceived(): void {
    const msg: InSignalMsg = { kind: 'keyframeReceived' };
    try { this.w?.postMessage(msg); } catch (e) { this.reportRuntimeFailure(); }
  }

  stop(): void {
    if (this.stopped) { return; }
    this.stopped = true;
    const w: worker.ThreadWorker | null = this.w;
    this.w = null;
    if (w !== null) {
      const msg: InSignalMsg = { kind: 'stop' };
      try { w.postMessage(msg); } catch (e) { /* best-effort */ }
      try { w.terminate(); } catch (e2) { /* best-effort */ }
    }
  }

  private reportRuntimeFailure(): void {
    if (this.stopped || !this.bound || this.runtimeFailureReported) { return; }
    this.runtimeFailureReported = true;
    this.onRuntimeFailure?.();
    const w: worker.ThreadWorker | null = this.w;
    this.w = null;
    if (w !== null) {
      try { w.terminate(); } catch (e) { /* already gone */ }
    }
  }
}
