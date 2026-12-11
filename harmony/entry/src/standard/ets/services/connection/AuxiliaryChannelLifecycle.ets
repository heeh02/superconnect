export enum AuxiliaryStateKind {
  Disabled,
  StartingWorker,
  WorkerReady,
  StartingFallback,
  FallbackReady,
  Failed,
}

export enum AuxiliaryEventKind {
  Start,
  Stop,
  WorkerReady,
  WorkerFailed,
  WorkerTimedOut,
  RuntimeFailed,
  FallbackReady,
  FallbackFailed,
}

export interface AuxiliaryEvent {
  kind: AuxiliaryEventKind;
  generation: number;
  adapterId: number;
  port: number;
}

export enum AuxiliaryActionKind {
  StartWorker,
  StartFallback,
  StopAdapter,
  PublishPort,
  RenegotiateTcp,
}

export interface AuxiliaryAction {
  kind: AuxiliaryActionKind;
  generation: number;
  adapterId: number;
  port: number;
}

/// Pure lifecycle for the optional UDP video path. TCP remains authoritative when this path fails.
export class AuxiliaryChannelLifecycle {
  private state: AuxiliaryStateKind = AuxiliaryStateKind.Disabled;
  private generation: number = 0;
  private adapterId: number = 0;
  private advertisedPort: number = 0;

  apply(event: AuxiliaryEvent): AuxiliaryAction[] {
    if (event.kind === AuxiliaryEventKind.Start) {
      return this.start(event.generation);
    }
    if (event.kind === AuxiliaryEventKind.Stop) {
      return this.stop(event.generation);
    }
    if (event.generation !== this.generation) {
      return this.stopLateAdapter(event.adapterId);
    }

    switch (event.kind) {
      case AuxiliaryEventKind.WorkerReady:
        if (this.state !== AuxiliaryStateKind.StartingWorker || event.port <= 0) {
          return this.stopLateAdapter(event.adapterId);
        }
        this.state = AuxiliaryStateKind.WorkerReady;
        this.adapterId = event.adapterId;
        this.advertisedPort = event.port;
        return [this.action(AuxiliaryActionKind.PublishPort, 0, event.port)];
      case AuxiliaryEventKind.WorkerFailed:
      case AuxiliaryEventKind.WorkerTimedOut:
        if (this.state !== AuxiliaryStateKind.StartingWorker) {
          return this.stopLateAdapter(event.adapterId);
        }
        this.state = AuxiliaryStateKind.StartingFallback;
        this.adapterId = 0;
        return [
          this.action(AuxiliaryActionKind.StopAdapter, event.adapterId),
          this.action(AuxiliaryActionKind.StartFallback, 0, 0),
        ];
      case AuxiliaryEventKind.RuntimeFailed:
        return this.runtimeFailed(event);
      case AuxiliaryEventKind.FallbackReady:
        return this.fallbackReady(event);
      case AuxiliaryEventKind.FallbackFailed:
        return this.fallbackFailed(event);
      default:
        return [];
    }
  }

  stateKind(): AuxiliaryStateKind {
    return this.state;
  }

  currentGeneration(): number {
    return this.generation;
  }

  currentAdvertisedPort(): number {
    return this.advertisedPort;
  }

  private start(generation: number): AuxiliaryAction[] {
    const actions: AuxiliaryAction[] = [];
    if (this.adapterId > 0) {
      actions.push(this.action(AuxiliaryActionKind.StopAdapter, this.adapterId));
    }
    if (this.advertisedPort > 0) {
      actions.push(this.action(AuxiliaryActionKind.PublishPort, 0, 0));
    }
    this.state = AuxiliaryStateKind.StartingWorker;
    this.generation = generation;
    this.adapterId = 0;
    this.advertisedPort = 0;
    actions.push(this.action(AuxiliaryActionKind.StartWorker));
    return actions;
  }

  private stop(generation: number): AuxiliaryAction[] {
    const actions: AuxiliaryAction[] = [];
    if (this.adapterId > 0) {
      actions.push(this.action(AuxiliaryActionKind.StopAdapter, this.adapterId));
    }
    actions.push(this.action(AuxiliaryActionKind.PublishPort, 0, 0));
    this.state = AuxiliaryStateKind.Disabled;
    this.generation = generation;
    this.adapterId = 0;
    this.advertisedPort = 0;
    return actions;
  }

  private runtimeFailed(event: AuxiliaryEvent): AuxiliaryAction[] {
    if (event.adapterId !== this.adapterId) {
      return this.stopLateAdapter(event.adapterId);
    }
    if (this.state === AuxiliaryStateKind.WorkerReady) {
      this.state = AuxiliaryStateKind.StartingFallback;
      this.adapterId = 0;
      return [this.action(AuxiliaryActionKind.StartFallback, 0, this.advertisedPort)];
    }
    if (this.state === AuxiliaryStateKind.FallbackReady) {
      this.state = AuxiliaryStateKind.Failed;
      this.adapterId = 0;
      this.advertisedPort = 0;
      return [
        this.action(AuxiliaryActionKind.PublishPort, 0, 0),
        this.action(AuxiliaryActionKind.RenegotiateTcp),
      ];
    }
    return this.stopLateAdapter(event.adapterId);
  }

  private fallbackReady(event: AuxiliaryEvent): AuxiliaryAction[] {
    if (this.state !== AuxiliaryStateKind.StartingFallback || event.port <= 0) {
      return this.stopLateAdapter(event.adapterId);
    }
    if (this.advertisedPort > 0 && event.port !== this.advertisedPort) {
      this.state = AuxiliaryStateKind.Failed;
      this.adapterId = 0;
      this.advertisedPort = 0;
      return [
        this.action(AuxiliaryActionKind.StopAdapter, event.adapterId),
        this.action(AuxiliaryActionKind.PublishPort, 0, 0),
        this.action(AuxiliaryActionKind.RenegotiateTcp),
      ];
    }
    this.state = AuxiliaryStateKind.FallbackReady;
    this.adapterId = event.adapterId;
    if (this.advertisedPort === 0) {
      this.advertisedPort = event.port;
      return [this.action(AuxiliaryActionKind.PublishPort, 0, event.port)];
    }
    return [];
  }

  private fallbackFailed(event: AuxiliaryEvent): AuxiliaryAction[] {
    if (this.state !== AuxiliaryStateKind.StartingFallback) {
      return this.stopLateAdapter(event.adapterId);
    }
    const hadAdvertisedPort = this.advertisedPort > 0;
    this.state = AuxiliaryStateKind.Failed;
    this.adapterId = 0;
    this.advertisedPort = 0;
    const actions: AuxiliaryAction[] = [
      this.action(AuxiliaryActionKind.StopAdapter, event.adapterId),
      this.action(AuxiliaryActionKind.PublishPort, 0, 0),
    ];
    if (hadAdvertisedPort) {
      actions.push(this.action(AuxiliaryActionKind.RenegotiateTcp));
    }
    return actions;
  }

  private stopLateAdapter(adapterId: number): AuxiliaryAction[] {
    return adapterId > 0 ? [this.action(AuxiliaryActionKind.StopAdapter, adapterId)] : [];
  }

  private action(kind: AuxiliaryActionKind, adapterId: number = 0, port: number = 0): AuxiliaryAction {
    return {
      kind: kind,
      generation: this.generation,
      adapterId: adapterId,
      port: port,
    };
  }
}
