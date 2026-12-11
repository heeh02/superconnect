import {
  ListenerBindFailure, ListenerBindSuccess,
} from '../../transport/TcpServerListenerOwner';
import { TcpServerTransport, ServerStatus } from '../../transport/TcpServerTransport';
import { CoreListenerLifecycleRuntime } from './CoreListenerLifecycleRuntime';
import {
  ListenerEffectKind, ListenerEventKind, ListenerPhase, ListenerRoute, ListenerStatus,
} from './ListenerLifecycleContract';
import type {
  ListenerEffect, ListenerLifecycleSnapshot,
} from './ListenerLifecycleContract';
import type { ReceiverPresentationFact } from '../../presentation/ReceiverPresentationTypes';
import {
  PresentationFactKind,
  PresentationReason,
  presentationFact,
} from '../../presentation/ReceiverPresentationTypes';

interface ListenerTimer {
  token: number;
  handle: number;
}

export interface ReceiverListenerHooks {
  onServerStatus: (status: ServerStatus) => void;
  onWirelessListening: (address: string, port: number) => void;
  onWirelessStopped: () => void;
  onLog: (message: string) => void;
  onPresentation: (fact: ReceiverPresentationFact) => void;
}

/**
 * Drives concrete Harmony sockets from Rust pull effects. Addresses, sockets and timer handles are
 * platform data; start/stop/retry/generation decisions never live here.
 */
export class ReceiverListenerRuntime {
  private readonly core: CoreListenerLifecycleRuntime = new CoreListenerLifecycleRuntime();
  private readonly transport: TcpServerTransport;
  private readonly hooks: ReceiverListenerHooks;
  private readonly preferredPort: number;
  private readonly wirelessAddresses: Map<number, string> = new Map<number, string>();
  private readonly timers: Map<number, ListenerTimer> = new Map<number, ListenerTimer>();
  private readonly cancelledAttempts: Set<number> = new Set<number>();
  private wiredOperations: Promise<void> = Promise.resolve();
  private wirelessOperations: Promise<void> = Promise.resolve();
  private observationGeneration: number = 0;
  private closed: boolean = false;
  private wirelessPort: number = 0;

  constructor(transport: TcpServerTransport, hooks: ReceiverListenerHooks,
              preferredPort: number = 8888) {
    if (preferredPort !== 8888) { throw new Error('unsupported receiver listener port'); }
    this.transport = transport;
    this.hooks = hooks;
    this.preferredPort = preferredPort;
    transport.onListenerBound = (result: ListenerBindSuccess): void => {
      this.bindSucceeded(result);
    };
    transport.onListenerBindFailed = (result: ListenerBindFailure): void => {
      this.bindFailed(result);
    };
  }

  isAvailable(): boolean { return this.core.isAvailable(); }

  start(initialWirelessAddress: string): void {
    if (this.closed || !this.core.isAvailable()) { throw new Error('listener runtime unavailable'); }
    this.observeWirelessEndpoint(initialWirelessAddress);
    this.execute(this.core.apply({ kind: ListenerEventKind.AppStarted }));
  }

  /** Every platform observation gets a new generation, including same-IP network replacement. */
  observeWirelessEndpoint(address: string): void {
    if (this.closed || !this.core.isAvailable()) { return; }
    if (this.observationGeneration >= 9007199254740991) {
      this.hooks.onServerStatus(ServerStatus.ListenFailed);
      this.hooks.onLog('wireless endpoint generation exhausted');
      return;
    }
    this.observationGeneration += 1;
    const before: ListenerLifecycleSnapshot = this.core.snapshot();
    if (address !== '' && before.wirelessObservationGeneration > 0) {
      this.hooks.onPresentation(presentationFact(PresentationFactKind.ListenerRebinding, 0,
        PresentationReason.WirelessEndpointChanged,
        before.wiredPhase === ListenerPhase.Listening ? 1 : 0));
    }
    const kind: ListenerEventKind = address === ''
      ? ListenerEventKind.WirelessEndpointUnavailable
      : (before.wirelessEndpointGeneration === 0
        ? ListenerEventKind.WirelessEndpointAvailable
        : ListenerEventKind.WirelessEndpointChanged);
    if (address !== '') { this.wirelessAddresses.set(this.observationGeneration, address); }
    const effects: ListenerEffect[] = this.core.apply({
      kind: kind,
      route: ListenerRoute.Wireless,
      endpointGeneration: this.observationGeneration,
    });
    const after: ListenerLifecycleSnapshot = this.core.snapshot();
    if (after.wirelessObservationGeneration === this.observationGeneration) {
      this.pruneAddresses(after.wirelessEndpointGeneration);
      if (after.wirelessEndpointGeneration === 0) { this.wirelessPort = 0; }
    }
    this.execute(effects);
  }

  snapshot(): ListenerLifecycleSnapshot { return this.core.snapshot(); }

  currentWirelessPort(): number { return this.wirelessPort; }

  dispose(): void {
    if (this.closed) { return; }
    if (this.core.isAvailable()) {
      this.execute(this.core.apply({ kind: ListenerEventKind.AppStopped }));
    }
    this.closed = true;
    this.transport.onListenerBound = null;
    this.transport.onListenerBindFailed = null;
    this.timers.forEach((timer: ListenerTimer): void => { clearTimeout(timer.handle); });
    this.timers.clear();
    this.wirelessAddresses.clear();
    this.core.dispose();
  }

  private bindSucceeded(result: ListenerBindSuccess): void {
    if (this.closed) { return; }
    const effects: ListenerEffect[] = this.core.apply({
      kind: ListenerEventKind.BindSucceeded,
      route: result.route,
      attemptId: result.attemptId,
    });
    const accepted: boolean = effects.some((effect: ListenerEffect): boolean =>
      effect.kind === ListenerEffectKind.Status && effect.status === ListenerStatus.Listening &&
      effect.route === result.route && effect.attemptId === result.attemptId);
    this.execute(effects);
    if (!accepted || result.route !== ListenerRoute.Wireless) { return; }
    const state: ListenerLifecycleSnapshot = this.core.snapshot();
    if (state.wirelessEndpointGeneration !== result.endpointGeneration) { return; }
    this.wirelessPort = result.port;
    this.hooks.onWirelessListening(result.address, result.port);
  }

  private bindFailed(result: ListenerBindFailure): void {
    if (this.closed) { return; }
    const effects: ListenerEffect[] = this.core.apply({
      kind: ListenerEventKind.BindFailed,
      route: result.route,
      attemptId: result.attemptId,
    });
    if (effects.length > 0 && result.route === ListenerRoute.Wireless) {
      this.wirelessPort = 0;
    }
    this.execute(effects);
  }

  private execute(effects: ListenerEffect[]): void {
    for (const effect of effects) {
      if (effect.kind === ListenerEffectKind.StartListener) {
        this.startListener(effect);
      } else if (effect.kind === ListenerEffectKind.StopListener) {
        if (effect.route === ListenerRoute.Wireless) {
          this.wirelessPort = 0;
          this.hooks.onWirelessStopped();
        }
        this.stopListener(effect);
      } else if (effect.kind === ListenerEffectKind.ArmTimer) {
        this.armTimer(effect);
      } else if (effect.kind === ListenerEffectKind.CancelTimer) {
        this.cancelTimer(effect.route, effect.timerToken);
      } else if (effect.kind === ListenerEffectKind.Status) {
        this.publishStatus(effect);
      }
    }
  }

  private startListener(effect: ListenerEffect): void {
    const address: string = effect.route === ListenerRoute.Wired
      ? '127.0.0.1'
      : (this.wirelessAddresses.get(effect.endpointGeneration) ?? '');
    if (address === '') {
      this.hooks.onServerStatus(ServerStatus.ListenFailed);
      this.hooks.onLog('missing wireless endpoint generation ' + effect.endpointGeneration);
      return;
    }
    this.enqueueRoute(effect.route, (): Promise<void> => {
      if (this.closed || this.cancelledAttempts.delete(effect.attemptId)) {
        return Promise.resolve();
      }
      return this.transport.startListener(
        effect.route,
        effect.attemptId,
        effect.endpointGeneration,
        address,
        this.preferredPort,
        effect.route === ListenerRoute.Wireless ? 8 : 1,
      );
    }, (): void => {
      this.bindFailed({
        route: effect.route,
        attemptId: effect.attemptId,
        endpointGeneration: effect.endpointGeneration,
        address: address,
      });
    });
  }

  /** A stop invalidates an in-flight bind immediately; the route chain still awaits close before start. */
  private stopListener(effect: ListenerEffect): void {
    this.cancelledAttempts.add(effect.attemptId);
    const stopping: Promise<void> = this.transport.stopListener(effect.route, effect.attemptId)
      .catch((e: Object): void => {
        this.hooks.onLog('listener stop failed ' + JSON.stringify(e));
      });
    const previous: Promise<void> = effect.route === ListenerRoute.Wired
      ? this.wiredOperations
      : this.wirelessOperations;
    const next: Promise<void> = previous
      .then((): Promise<void> => stopping)
      .then((): void => { this.cancelledAttempts.delete(effect.attemptId); });
    if (effect.route === ListenerRoute.Wired) {
      this.wiredOperations = next;
    } else {
      this.wirelessOperations = next;
    }
  }

  private armTimer(effect: ListenerEffect): void {
    if (this.timers.has(effect.route)) {
      throw new Error('Rust armed overlapping listener timers');
    }
    const handle: number = setTimeout((): void => {
      const current: ListenerTimer | undefined = this.timers.get(effect.route);
      if (this.closed || current === undefined || current.token !== effect.timerToken) { return; }
      this.timers.delete(effect.route);
      this.execute(this.core.apply({
        kind: ListenerEventKind.TimerFired,
        route: effect.route,
        timerToken: effect.timerToken,
      }));
    }, effect.delayMs);
    this.timers.set(effect.route, { token: effect.timerToken, handle: handle });
  }

  private cancelTimer(route: ListenerRoute, token: number): void {
    const current: ListenerTimer | undefined = this.timers.get(route);
    if (current === undefined || current.token !== token) { return; }
    clearTimeout(current.handle);
    this.timers.delete(route);
  }

  private publishStatus(effect: ListenerEffect): void {
    if (effect.status === ListenerStatus.Binding) {
      const state: ListenerLifecycleSnapshot = this.core.snapshot();
      if (!this.transport.hasActiveOwner() && state.wiredPhase !== ListenerPhase.Listening &&
          state.wirelessPhase !== ListenerPhase.Listening) {
        this.hooks.onPresentation(presentationFact(PresentationFactKind.ListenerStarting));
      }
      return;
    }
    if (effect.status === ListenerStatus.Listening) {
      this.hooks.onPresentation(presentationFact(PresentationFactKind.ListenerListening));
      if (!this.transport.hasActiveOwner()) { this.hooks.onServerStatus(ServerStatus.Listening); }
      return;
    }
    if (effect.status === ListenerStatus.IdentifierSpaceExhausted) {
      this.hooks.onPresentation(presentationFact(PresentationFactKind.ListenerFailed, 0,
        PresentationReason.ListenerBindFailed));
      this.hooks.onServerStatus(ServerStatus.ListenFailed);
      this.hooks.onLog('listener identifier space exhausted');
      return;
    }
    if (effect.status !== ListenerStatus.RetryScheduled) { return; }
    const retryState: ListenerLifecycleSnapshot = this.core.snapshot();
    const anotherRouteReady: boolean = effect.route === ListenerRoute.Wired
      ? retryState.wirelessPhase === ListenerPhase.Listening
      : retryState.wiredPhase === ListenerPhase.Listening;
    this.hooks.onPresentation(presentationFact(PresentationFactKind.ListenerRetryScheduled, 0,
      PresentationReason.ListenerRetry, anotherRouteReady ? 1 : 0, effect.delayMs));
    if (this.transport.hasActiveOwner()) { return; }
    const state: ListenerLifecycleSnapshot = this.core.snapshot();
    if (state.wiredPhase !== ListenerPhase.Listening &&
        state.wirelessPhase !== ListenerPhase.Listening) {
      this.hooks.onServerStatus(ServerStatus.ListenFailed);
    }
  }

  private pruneAddresses(currentGeneration: number): void {
    const remove: number[] = [];
    this.wirelessAddresses.forEach((address: string, generation: number): void => {
      if (generation !== currentGeneration) { remove.push(generation); }
    });
    for (const generation of remove) { this.wirelessAddresses.delete(generation); }
  }

  /** Preserve core effect order while awaiting asynchronous socket close/bind operations. */
  private enqueueRoute(route: ListenerRoute, operation: () => Promise<void>,
                       onFailure: (() => void) | null = null): void {
    const previous: Promise<void> = route === ListenerRoute.Wired
      ? this.wiredOperations
      : this.wirelessOperations;
    const next: Promise<void> = previous
      .then((): Promise<void> => operation())
      .catch((e: Object): void => {
        this.hooks.onLog('listener platform effect failed ' + JSON.stringify(e));
        if (!this.closed && onFailure !== null) { onFailure(); }
      });
    if (route === ListenerRoute.Wired) {
      this.wiredOperations = next;
    } else {
      this.wirelessOperations = next;
    }
  }
}
