import type {
  OptionalMediaAuxiliary,
  OptionalMediaAuxiliaryFactory,
  OptionalMediaAuxiliaryHooks,
} from 'entry/ets/services/connection/OptionalMediaAuxiliary';
import type { UdpAuxiliaryAdapter, UdpAuxiliaryHost } from 'entry/ets/services/connection/UdpAuxiliaryController';
import { UdpAuxiliaryController } from 'entry/ets/services/connection/UdpAuxiliaryController';
import { UdpVideoReceiver } from 'entry/ets/transport/UdpVideoReceiver';
import { WorkerUdpVideoReceiver } from 'entry/ets/transport/WorkerUdpVideoReceiver';

class ProductUdpHost implements UdpAuxiliaryHost {
  private hooks: OptionalMediaAuxiliaryHooks;

  constructor(hooks: OptionalMediaAuxiliaryHooks) {
    this.hooks = hooks;
  }

  createWorker(): UdpAuxiliaryAdapter {
    return new WorkerUdpVideoReceiver((message: string): void => this.hooks.log(message));
  }

  createFallback(): UdpAuxiliaryAdapter {
    return new UdpVideoReceiver((message: string): void => this.hooks.log(message));
  }

  onFrame(frame: Uint8Array, isKeyframe: boolean): void {
    this.hooks.onFrame(frame, isKeyframe);
  }

  onNeedKeyframe(): void {
    this.hooks.onNeedReliableAnchor();
  }

  onProbe(token: number): void {
    this.hooks.onProbe(token);
  }

  publishPort(port: number): void {
    this.hooks.publishPort(port);
  }

  renegotiateTcp(): void {
    this.hooks.renegotiateReliableSession();
  }

  log(message: string): void {
    this.hooks.log(message);
  }

  setTimer(callback: () => void, delayMs: number): number {
    return setTimeout(callback, delayMs);
  }

  clearTimer(timerId: number): void {
    clearTimeout(timerId);
  }
}

class UdpMediaAuxiliary implements OptionalMediaAuxiliary {
  private controller: UdpAuxiliaryController;

  constructor(hooks: OptionalMediaAuxiliaryHooks) {
    this.controller = new UdpAuxiliaryController(new ProductUdpHost(hooks));
  }

  start(bindAddress: string): void {
    this.controller.start(bindAddress);
  }

  stop(): void {
    this.controller.stop();
  }

  setExpectedSource(address: string): void {
    this.controller.setExpectedSource(address);
  }

  prepareEpoch(epoch: number, firstFrameSeq: number): void {
    this.controller.prepareEpoch(epoch, firstFrameSeq);
  }

  notifyAnchorAccepted(): void {
    this.controller.notifyKeyframeReceived();
  }
}

export class UdpMediaAuxiliaryFactory implements OptionalMediaAuxiliaryFactory {
  create(hooks: OptionalMediaAuxiliaryHooks): OptionalMediaAuxiliary {
    return new UdpMediaAuxiliary(hooks);
  }
}
