import { connection } from '@kit.NetworkKit';

export interface SourceNetworkPathHooks {
  pathChanged: (generation: number, available: boolean, defaultRouteReady: boolean) => void;
  log: (message: string) => void;
}

/** Reports only the OS network facts consumed by ScConnectionRecovery. */
export class SourceNetworkPathOwner {
  private readonly hooks: SourceNetworkPathHooks;
  private monitor: connection.NetConnection | null = null;
  private registered: boolean = false;
  private live: boolean = false;
  private generation: number = 0;
  private available: boolean = false;
  private defaultRouteReady: boolean = false;

  constructor(hooks: SourceNetworkPathHooks) {
    this.hooks = hooks;
  }

  start(): boolean {
    if (this.live) { return true; }
    let monitor: connection.NetConnection;
    try { monitor = connection.createNetConnection(); }
    catch (error) {
      this.hooks.log('source network path monitor unavailable');
      return false;
    }
    this.monitor = monitor;
    this.live = true;
    try {
      monitor.on('netAvailable', this.onNetAvailable);
      monitor.on('netLost', this.onNetLost);
      monitor.on('netUnavailable', this.onNetUnavailable);
      monitor.register(this.registrationCallback);
      this.registered = true;
      this.publishCurrent();
      return true;
    } catch (error) {
      this.hooks.log('source network path monitor registration failed');
      this.stop();
      return false;
    }
  }

  stop(): void {
    if (!this.live && this.monitor === null) { return; }
    this.live = false;
    const monitor: connection.NetConnection | null = this.monitor;
    this.monitor = null;
    if (monitor !== null && this.registered) {
      try { monitor.unregister(this.registrationCallback); } catch (error) {
        this.hooks.log('source network path monitor unregister failed');
      }
    }
    this.registered = false;
  }

  private readonly onNetAvailable = (_net: connection.NetHandle): void => {
    if (this.live) { this.publishCurrent(); }
  };

  private readonly onNetLost = (_net: connection.NetHandle): void => {
    if (this.live) { this.publishCurrent(); }
  };

  private readonly onNetUnavailable = (): void => {
    if (this.live) { this.publish(false, false); }
  };

  private readonly registrationCallback = (error: Object, _value: void): void => {
    if (this.live && error !== null && error !== undefined) {
      this.hooks.log('source network path monitor callback failed');
    }
  };

  private publishCurrent(): void {
    try {
      const net: connection.NetHandle = connection.getDefaultNetSync();
      const ready: boolean = net.netId > 0;
      this.publish(ready, ready);
    } catch (error) {
      // A permission/service failure is not evidence that the network is down. Keep the
      // reducer in WaitForPath until the OS reports a real state.
      this.hooks.log('source default network observation unavailable');
    }
  }

  private publish(available: boolean, defaultRouteReady: boolean): void {
    if (!this.live || (this.available === available &&
        this.defaultRouteReady === defaultRouteReady)) { return; }
    if (this.generation >= 9007199254740990) {
      this.hooks.log('source network path generation exhausted');
      return;
    }
    this.generation += 1;
    this.available = available;
    this.defaultRouteReady = defaultRouteReady;
    this.hooks.pathChanged(this.generation, available, defaultRouteReady);
  }
}
