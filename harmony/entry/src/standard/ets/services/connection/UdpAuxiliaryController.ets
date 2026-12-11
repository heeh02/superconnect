import type {
  AuxiliaryAction,
  AuxiliaryEvent,
} from './AuxiliaryChannelLifecycle';
import {
  AuxiliaryActionKind,
  AuxiliaryChannelLifecycle,
  AuxiliaryEventKind,
  AuxiliaryStateKind,
} from './AuxiliaryChannelLifecycle';

export interface UdpAuxiliaryAdapter {
  readonly adapterId: number;
  onFrame: ((frame: Uint8Array, isKeyframe: boolean) => void) | null;
  onNeedKeyframe: (() => void) | null;
  onRuntimeFailure: (() => void) | null;
  // UDP viability probe from the Mac (FrameIdentityV1): echo the token over reliable TCP.
  onProbe: ((token: number) => void) | null;
  start(bindAddress: string, preferredPort: number): Promise<number>;
  setExpectedSource(addr: string): void;
  prepareEpoch(epoch: number, firstFrameSeq: number): void;
  notifyKeyframeReceived(): void;
  stop(): void;
}

export interface UdpAuxiliaryHost {
  createWorker(): UdpAuxiliaryAdapter;
  createFallback(): UdpAuxiliaryAdapter;
  onFrame(frame: Uint8Array, isKeyframe: boolean): void;
  onNeedKeyframe(): void;
  onProbe(token: number): void;
  publishPort(port: number): void;
  renegotiateTcp(): void;
  log(message: string): void;
  setTimer(callback: () => void, delayMs: number): number;
  clearTimer(timerId: number): void;
}

const WORKER_START_TIMEOUT_MS: number = 2000;

/// Executes the pure UDP lifecycle against platform adapters without letting Promise callbacks own state.
export class UdpAuxiliaryController {
  private host: UdpAuxiliaryHost;
  private life: AuxiliaryChannelLifecycle = new AuxiliaryChannelLifecycle();
  private generation: number = 0;
  private bindAddress: string = '';
  private expectedSource: string = '';
  private adapters: Map<number, UdpAuxiliaryAdapter> = new Map<number, UdpAuxiliaryAdapter>();
  private activeAdapterId: number = 0;
  private startTimerId: number = -1;
  private startTimerAdapterId: number = 0;

  constructor(host: UdpAuxiliaryHost) {
    this.host = host;
  }

  start(bindAddress: string): void {
    this.generation += 1;
    this.bindAddress = bindAddress;
    this.dispatch({
      kind: AuxiliaryEventKind.Start,
      generation: this.generation,
      adapterId: 0,
      port: 0,
    });
  }

  stop(): void {
    this.generation += 1;
    this.dispatch({
      kind: AuxiliaryEventKind.Stop,
      generation: this.generation,
      adapterId: 0,
      port: 0,
    });
    this.bindAddress = '';
  }

  setExpectedSource(addr: string): void {
    this.expectedSource = addr;
    this.adapters.forEach((adapter: UdpAuxiliaryAdapter): void => {
      adapter.setExpectedSource(addr);
    });
  }

  prepareEpoch(epoch: number, firstFrameSeq: number): void {
    const adapter: UdpAuxiliaryAdapter | undefined = this.adapters.get(this.activeAdapterId);
    adapter?.prepareEpoch(epoch, firstFrameSeq);
  }

  notifyKeyframeReceived(): void {
    const adapter: UdpAuxiliaryAdapter | undefined = this.adapters.get(this.activeAdapterId);
    adapter?.notifyKeyframeReceived();
  }

  currentAdapterId(): number {
    return this.activeAdapterId;
  }

  currentAdvertisedPort(): number {
    return this.life.currentAdvertisedPort();
  }

  private dispatch(event: AuxiliaryEvent): void {
    const actions: AuxiliaryAction[] = this.life.apply(event);
    if (event.kind === AuxiliaryEventKind.Start || event.kind === AuxiliaryEventKind.Stop) {
      this.clearStartTimer();
      this.stopAllAdapters();
    }
    for (const action of actions) {
      this.execute(action);
    }
    if (event.generation !== this.generation || !this.adapters.has(event.adapterId)) {
      return;
    }
    if (event.kind === AuxiliaryEventKind.WorkerReady &&
        this.life.stateKind() === AuxiliaryStateKind.WorkerReady) {
      this.activeAdapterId = event.adapterId;
    } else if (event.kind === AuxiliaryEventKind.FallbackReady &&
               this.life.stateKind() === AuxiliaryStateKind.FallbackReady) {
      this.activeAdapterId = event.adapterId;
    }
  }

  private execute(action: AuxiliaryAction): void {
    switch (action.kind) {
      case AuxiliaryActionKind.StartWorker:
        this.startAdapter(this.host.createWorker(), true, action.generation, 0);
        break;
      case AuxiliaryActionKind.StartFallback:
        this.startAdapter(this.host.createFallback(), false, action.generation, action.port);
        break;
      case AuxiliaryActionKind.StopAdapter:
        this.stopAdapter(action.adapterId);
        break;
      case AuxiliaryActionKind.PublishPort:
        this.host.publishPort(action.port);
        break;
      case AuxiliaryActionKind.RenegotiateTcp:
        this.host.renegotiateTcp();
        break;
    }
  }

  private startAdapter(adapter: UdpAuxiliaryAdapter, isWorker: boolean, generation: number,
                       preferredPort: number): void {
    const adapterId: number = adapter.adapterId;
    this.adapters.set(adapterId, adapter);
    adapter.onFrame = (frame: Uint8Array, isKeyframe: boolean): void => {
      if (this.adapters.has(adapterId)) {
        this.host.onFrame(frame, isKeyframe);
      }
    };
    adapter.onNeedKeyframe = (): void => {
      if (this.adapters.has(adapterId)) {
        this.host.onNeedKeyframe();
      }
    };
    adapter.onProbe = (token: number): void => {
      if (this.adapters.has(adapterId)) {
        this.host.onProbe(token);
      }
    };
    adapter.onRuntimeFailure = (): void => {
      this.stopAdapter(adapterId);
      this.dispatch({
        kind: AuxiliaryEventKind.RuntimeFailed,
        generation: generation,
        adapterId: adapterId,
        port: 0,
      });
    };
    adapter.setExpectedSource(this.expectedSource);

    let started: Promise<number>;
    try {
      started = adapter.start(this.bindAddress, preferredPort);
    } catch (e) {
      this.adapterStartFailed(isWorker, generation, adapterId, e as Object);
      return;
    }
    if (isWorker) {
      this.armStartTimer(generation, adapterId);
    }
    started.then((port: number): void => {
      this.clearStartTimer(adapterId);
      this.dispatch({
        kind: port > 0
          ? (isWorker ? AuxiliaryEventKind.WorkerReady : AuxiliaryEventKind.FallbackReady)
          : (isWorker ? AuxiliaryEventKind.WorkerFailed : AuxiliaryEventKind.FallbackFailed),
        generation: generation,
        adapterId: adapterId,
        port: port,
      });
    }).catch((e: Object): void => {
      this.clearStartTimer(adapterId);
      this.adapterStartFailed(isWorker, generation, adapterId, e);
    });
  }

  private adapterStartFailed(isWorker: boolean, generation: number, adapterId: number, error: Object): void {
    this.host.log((isWorker ? 'worker' : 'fallback') + ' UDP start failed ' + JSON.stringify(error));
    this.dispatch({
      kind: isWorker ? AuxiliaryEventKind.WorkerFailed : AuxiliaryEventKind.FallbackFailed,
      generation: generation,
      adapterId: adapterId,
      port: 0,
    });
  }

  private armStartTimer(generation: number, adapterId: number): void {
    this.clearStartTimer();
    this.startTimerAdapterId = adapterId;
    this.startTimerId = this.host.setTimer((): void => {
      this.startTimerId = -1;
      this.startTimerAdapterId = 0;
      this.dispatch({
        kind: AuxiliaryEventKind.WorkerTimedOut,
        generation: generation,
        adapterId: adapterId,
        port: 0,
      });
    }, WORKER_START_TIMEOUT_MS);
  }

  private clearStartTimer(adapterId: number = 0): void {
    if (this.startTimerId < 0 || (adapterId > 0 && adapterId !== this.startTimerAdapterId)) {
      return;
    }
    this.host.clearTimer(this.startTimerId);
    this.startTimerId = -1;
    this.startTimerAdapterId = 0;
  }

  private stopAdapter(adapterId: number): void {
    const adapter: UdpAuxiliaryAdapter | undefined = this.adapters.get(adapterId);
    if (adapter === undefined) { return; }
    this.clearStartTimer(adapterId);
    this.adapters.delete(adapterId);
    if (this.activeAdapterId === adapterId) {
      this.activeAdapterId = 0;
    }
    adapter.stop();
  }

  private stopAllAdapters(): void {
    const ids: number[] = [];
    this.adapters.forEach((_adapter: UdpAuxiliaryAdapter, adapterId: number): void => {
      ids.push(adapterId);
    });
    for (const adapterId of ids) {
      this.stopAdapter(adapterId);
    }
    this.activeAdapterId = 0;
  }
}
