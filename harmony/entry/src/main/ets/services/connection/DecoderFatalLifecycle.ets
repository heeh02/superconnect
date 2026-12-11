export enum DecoderFatalStateKind {
  Inactive,
  AwaitingAnchor,
  Active,
  Rebuilding,
  RebuildFailed,
}

export enum DecoderFatalEventKind {
  Configured,
  Fatal,
  RebuildFinished,
  AnchorAccepted,
  Reset,
}

export interface DecoderFatalEvent {
  kind: DecoderFatalEventKind;
  generation: number;
  replacementGeneration: number;
  errorCode: number;
}

export enum DecoderFatalActionKind {
  RebuildCodec,
  RequestReliableAnchor,
}

export interface DecoderFatalAction {
  kind: DecoderFatalActionKind;
  generation: number;
  errorCode: number;
}

export interface DecoderFatalSnapshot {
  kind: DecoderFatalStateKind;
  generation: number;
  errorCode: number;
}

/**
 * Pure ArkTS-side driver lifecycle. Native guarantees the callback's decoder generation is current;
 * this reducer adds idempotence across queued JS work and ensures each fatal generation can perform
 * at most one reset/rebuild. Platform decoder calls are effects executed by ReceiverConnection.
 */
export class DecoderFatalLifecycle {
  private state: DecoderFatalStateKind = DecoderFatalStateKind.Inactive;
  private generation: number = 0;
  private errorCode: number = 0;
  // A config can arrive before XComponent creates its Surface, in which case setVideoSize returns 0.
  // Remember that the receiver is armed so the first native fatal event may authoritatively supply its
  // non-zero generation. Reset clears this latch, so a late event after stop remains a no-op.
  private configArmed: boolean = false;

  apply(event: DecoderFatalEvent): DecoderFatalAction[] {
    switch (event.kind) {
      case DecoderFatalEventKind.Configured:
        return this.configured(event.generation);
      case DecoderFatalEventKind.Fatal:
        return this.fatal(event.generation, event.errorCode);
      case DecoderFatalEventKind.RebuildFinished:
        return this.rebuildFinished(event.generation, event.replacementGeneration);
      case DecoderFatalEventKind.AnchorAccepted:
        return this.anchorAccepted(event.generation);
      case DecoderFatalEventKind.Reset:
        this.state = DecoderFatalStateKind.Inactive;
        this.generation = 0;
        this.errorCode = 0;
        this.configArmed = false;
        return [];
      default:
        return [];
    }
  }

  snapshot(): DecoderFatalSnapshot {
    return {
      kind: this.state,
      generation: this.generation,
      errorCode: this.errorCode,
    };
  }

  private configured(generation: number): DecoderFatalAction[] {
    this.configArmed = true;
    if (generation <= 0) {
      return [];
    }
    if (generation === this.generation && this.state !== DecoderFatalStateKind.RebuildFailed) {
      return [];
    }
    const recoveringFromFailure: boolean = this.state === DecoderFatalStateKind.RebuildFailed;
    this.state = DecoderFatalStateKind.AwaitingAnchor;
    this.generation = generation;
    this.errorCode = 0;
    return recoveringFromFailure
      ? [this.action(DecoderFatalActionKind.RequestReliableAnchor, generation, 0)]
      : [];
  }

  private fatal(generation: number, errorCode: number): DecoderFatalAction[] {
    if (generation <= 0 || !this.configArmed) {
      return [];
    }
    const adoptsNativeGeneration: boolean = this.generation === 0
      && this.state === DecoderFatalStateKind.Inactive;
    if (!adoptsNativeGeneration && generation !== this.generation) {
      return [];
    }
    if (this.state === DecoderFatalStateKind.Rebuilding
        || this.state === DecoderFatalStateKind.RebuildFailed) {
      return [];
    }
    this.state = DecoderFatalStateKind.Rebuilding;
    this.generation = generation;
    this.errorCode = errorCode;
    return [this.action(DecoderFatalActionKind.RebuildCodec, generation, errorCode)];
  }

  private rebuildFinished(generation: number, replacementGeneration: number): DecoderFatalAction[] {
    if (generation <= 0 || generation !== this.generation
        || this.state !== DecoderFatalStateKind.Rebuilding) {
      return [];
    }
    if (replacementGeneration <= 0 || replacementGeneration === generation) {
      this.state = DecoderFatalStateKind.RebuildFailed;
      return [];
    }
    this.state = DecoderFatalStateKind.AwaitingAnchor;
    this.generation = replacementGeneration;
    this.errorCode = 0;
    return [this.action(DecoderFatalActionKind.RequestReliableAnchor, replacementGeneration, 0)];
  }

  private anchorAccepted(generation: number): DecoderFatalAction[] {
    if (generation <= 0 || !this.configArmed) {
      return [];
    }
    if (this.generation === 0 && this.state === DecoderFatalStateKind.Inactive) {
      this.generation = generation;
      this.state = DecoderFatalStateKind.Active;
      return [];
    }
    if (generation === this.generation && this.state === DecoderFatalStateKind.AwaitingAnchor) {
      this.state = DecoderFatalStateKind.Active;
    }
    return [];
  }

  private action(kind: DecoderFatalActionKind, generation: number,
                 errorCode: number): DecoderFatalAction {
    return { kind: kind, generation: generation, errorCode: errorCode };
  }
}
