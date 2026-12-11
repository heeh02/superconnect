import sc from 'libsuperconnect.so';
import type { CoreListenerHandle } from 'libsuperconnect.so';
import {
  ListenerEffectKind, ListenerPhase, ListenerRoute, ListenerStatus,
} from './ListenerLifecycleContract';
import type {
  ListenerEffect, ListenerEvent, ListenerLifecycleSnapshot,
} from './ListenerLifecycleContract';
import {
  LISTENER_API_VERSION, decodeListenerEffects, decodeListenerSnapshot,
  encodeListenerConfig, encodeListenerEvent,
} from './ListenerLifecycleRecordCodec';
import type {
  ListenerWireEffect, ListenerWireSnapshot,
} from './ListenerLifecycleRecordCodec';

/** Active pull adapter. Rust owns all listener state; this object owns only its opaque handle. */
export class CoreListenerLifecycleRuntime {
  private handle: CoreListenerHandle | null = null;

  constructor() {
    try {
      if (sc.coreListenerAbiVersion() !== LISTENER_API_VERSION) { return; }
      this.handle = sc.coreListenerNew(encodeListenerConfig([1000, 2000, 5000, 10000]));
    } catch (e) {
      this.handle = null;
    }
  }

  isAvailable(): boolean { return this.handle !== null; }

  apply(event: ListenerEvent): ListenerEffect[] {
    const handle: CoreListenerHandle | null = this.handle;
    if (handle === null) { throw new Error('Rust listener lifecycle unavailable'); }
    const wire: ListenerWireEffect[] = decodeListenerEffects(sc.coreListenerApply(
      handle,
      encodeListenerEvent({
        kind: event.kind,
        route: event.route ?? ListenerRoute.None,
        endpointGeneration: event.endpointGeneration ?? 0,
        attemptId: event.attemptId ?? 0,
        timerToken: event.timerToken ?? 0,
      }),
    ));
    return wire.map((effect: ListenerWireEffect): ListenerEffect => ({
      kind: effect.kind as ListenerEffectKind,
      route: effect.route as ListenerRoute,
      status: effect.status as ListenerStatus,
      backoffStep: effect.backoffStep,
      endpointGeneration: effect.endpointGeneration,
      attemptId: effect.attemptId,
      timerToken: effect.timerToken,
      delayMs: effect.delayMs,
    }));
  }

  snapshot(): ListenerLifecycleSnapshot {
    const handle: CoreListenerHandle | null = this.handle;
    if (handle === null) { throw new Error('Rust listener lifecycle unavailable'); }
    const value: ListenerWireSnapshot = decodeListenerSnapshot(sc.coreListenerSnapshot(handle));
    return {
      running: value.running,
      wirelessObservationGeneration: value.wirelessObservationGeneration,
      wirelessEndpointGeneration: value.wirelessEndpointGeneration,
      wiredPhase: value.wiredPhase as ListenerPhase,
      wirelessPhase: value.wirelessPhase as ListenerPhase,
      wiredAttemptId: value.wiredAttemptId,
      wirelessAttemptId: value.wirelessAttemptId,
      wiredRetryToken: value.wiredRetryToken,
      wirelessRetryToken: value.wirelessRetryToken,
      wiredBackoffStep: value.wiredBackoffStep,
      wirelessBackoffStep: value.wirelessBackoffStep,
      nextOperationId: value.nextOperationId,
    };
  }

  dispose(): void {
    const handle: CoreListenerHandle | null = this.handle;
    this.handle = null;
    if (handle !== null) { try { sc.coreListenerFree(handle); } catch (e) {} }
  }
}
