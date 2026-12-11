/** Socket-only executor for Rust listener effects. It owns no retry or endpoint policy. */
import socket from '@ohos.net.socket';
import { ListenerRoute } from '../services/connection/ListenerLifecycleContract';

export enum ListenerOrigin {
  Wired,
  Lan,
}

export interface ListenerBindSuccess {
  route: ListenerRoute;
  attemptId: number;
  endpointGeneration: number;
  address: string;
  port: number;
}

export interface ListenerBindFailure {
  route: ListenerRoute;
  attemptId: number;
  endpointGeneration: number;
  address: string;
}

interface ListenerSlot {
  route: ListenerRoute;
  attemptId: number;
  endpointGeneration: number;
  address: string;
  server: socket.TCPSocketServer | null;
}

export class TcpServerListenerOwner {
  private wired: ListenerSlot | null = null;
  private wireless: ListenerSlot | null = null;
  private acceptingEffects: boolean = true;
  private log: (message: string) => void;
  private onClient: (client: socket.TCPSocketConnection, origin: ListenerOrigin) => void;
  private closeOwners: (origin: ListenerOrigin | null) => void;
  private onBound: (result: ListenerBindSuccess) => void;
  private onFailed: (result: ListenerBindFailure) => void;

  constructor(log: (message: string) => void,
              onClient: (client: socket.TCPSocketConnection, origin: ListenerOrigin) => void,
              closeOwners: (origin: ListenerOrigin | null) => void,
              onBound: (result: ListenerBindSuccess) => void,
              onFailed: (result: ListenerBindFailure) => void) {
    this.log = log;
    this.onClient = onClient;
    this.closeOwners = closeOwners;
    this.onBound = onBound;
    this.onFailed = onFailed;
  }

  /** Execute exactly one core-issued bind attempt across the supplied platform port range. */
  async start(route: ListenerRoute, attemptId: number, endpointGeneration: number,
              address: string, preferredPort: number, portAttempts: number): Promise<void> {
    if (!this.acceptingEffects) { return; }
    if ((route !== ListenerRoute.Wired && route !== ListenerRoute.Wireless) || attemptId <= 0 ||
        address === '' || preferredPort <= 0 || portAttempts <= 0 || portAttempts > 8 ||
        (route === ListenerRoute.Wired && endpointGeneration !== 0) ||
        (route === ListenerRoute.Wireless && endpointGeneration <= 0)) {
      throw new Error('invalid listener start effect');
    }
    if (this.slot(route) !== null) {
      throw new Error('listener start effect arrived before matching stop');
    }
    const value: ListenerSlot = {
      route: route,
      attemptId: attemptId,
      endpointGeneration: endpointGeneration,
      address: address,
      server: null,
    };
    this.setSlot(route, value);
    await this.tryPort(value, preferredPort, portAttempts, 0);
  }

  /** Stop only the matching attempt. A stale stop effect cannot close a newer listener. */
  async stop(route: ListenerRoute, attemptId: number): Promise<void> {
    const value: ListenerSlot | null = this.slot(route);
    if (value === null || value.attemptId !== attemptId) { return; }
    this.setSlot(route, null);
    this.closeOwners(this.origin(route));
    if (value.server !== null) {
      try { await value.server.close(); } catch (e) {
        this.log(this.routeName(route) + ' listener close ' + JSON.stringify(e));
      }
    }
  }

  /** Final transport teardown. Core normally emits route stops first; this is the socket safety net. */
  async stopAll(): Promise<void> {
    this.acceptingEffects = false;
    const wired: ListenerSlot | null = this.wired;
    const wireless: ListenerSlot | null = this.wireless;
    this.wired = null;
    this.wireless = null;
    this.closeOwners(null);
    await this.closeSlot(wireless);
    await this.closeSlot(wired);
  }

  private async tryPort(value: ListenerSlot, preferredPort: number,
                        portAttempts: number, index: number): Promise<void> {
    if (!this.isCurrent(value)) { return; }
    if (index >= portAttempts) {
      this.setSlot(value.route, null);
      this.log('listen failed: ' + value.address + ':' + preferredPort + '..' +
        (preferredPort + portAttempts - 1));
      this.onFailed({
        route: value.route,
        attemptId: value.attemptId,
        endpointGeneration: value.endpointGeneration,
        address: value.address,
      });
      return;
    }

    const port: number = preferredPort + index;
    const server: socket.TCPSocketServer = socket.constructTCPSocketServerInstance();
    try {
      await server.listen({ address: value.address, port: port, family: 1 });
    } catch (e) {
      this.log('listen ' + value.address + ':' + port + ' failed (' + JSON.stringify(e) + ')');
      try { await server.close(); } catch (closeError) {}
      await this.tryPort(value, preferredPort, portAttempts, index + 1);
      return;
    }

    try {
      await server.setExtraOptions({ TCPNoDelay: true });
    } catch (e) {
      this.log('TCPNoDelay failed ' + value.address + ':' + port + ' ' + JSON.stringify(e));
    }
    if (!this.isCurrent(value)) {
      try { await server.close(); } catch (e) {}
      return;
    }
    value.server = server;
    server.on('connect', (client: socket.TCPSocketConnection): void => {
      if (this.isCurrent(value)) {
        this.onClient(client, this.origin(value.route));
      } else {
        client.close().catch((e: Object): void => {});
      }
    });
    this.log(this.routeName(value.route) + ' TCP server listening on ' + value.address + ':' + port);
    this.onBound({
      route: value.route,
      attemptId: value.attemptId,
      endpointGeneration: value.endpointGeneration,
      address: value.address,
      port: port,
    });
  }

  private slot(route: ListenerRoute): ListenerSlot | null {
    return route === ListenerRoute.Wired ? this.wired : this.wireless;
  }

  private setSlot(route: ListenerRoute, value: ListenerSlot | null): void {
    if (route === ListenerRoute.Wired) { this.wired = value; } else { this.wireless = value; }
  }

  private isCurrent(value: ListenerSlot): boolean {
    return this.acceptingEffects && this.slot(value.route) === value;
  }

  private origin(route: ListenerRoute): ListenerOrigin {
    return route === ListenerRoute.Wired ? ListenerOrigin.Wired : ListenerOrigin.Lan;
  }

  private routeName(route: ListenerRoute): string {
    return route === ListenerRoute.Wired ? 'wired' : 'LAN';
  }

  private async closeSlot(value: ListenerSlot | null): Promise<void> {
    if (value === null || value.server === null) { return; }
    try { await value.server.close(); } catch (e) {
      this.log(this.routeName(value.route) + ' listener close ' + JSON.stringify(e));
    }
  }
}
