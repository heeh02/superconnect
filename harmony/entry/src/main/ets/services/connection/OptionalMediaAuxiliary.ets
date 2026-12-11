// Product-neutral seam for an optional realtime media side channel.  The reliable receiver owns only
// this lifecycle surface; products without the optional route supply no factory and cannot construct or
// advertise a private transport implementation.
export class OptionalMediaAuxiliaryHooks {
  readonly onFrame: (frame: Uint8Array, isKeyframe: boolean) => void;
  readonly onNeedReliableAnchor: () => void;
  readonly onProbe: (token: number) => void;
  readonly publishPort: (port: number) => void;
  readonly renegotiateReliableSession: () => void;
  readonly log: (message: string) => void;

  constructor(onFrame: (frame: Uint8Array, isKeyframe: boolean) => void,
              onNeedReliableAnchor: () => void,
              onProbe: (token: number) => void,
              publishPort: (port: number) => void,
              renegotiateReliableSession: () => void,
              log: (message: string) => void) {
    this.onFrame = onFrame;
    this.onNeedReliableAnchor = onNeedReliableAnchor;
    this.onProbe = onProbe;
    this.publishPort = publishPort;
    this.renegotiateReliableSession = renegotiateReliableSession;
    this.log = log;
  }
}

export interface OptionalMediaAuxiliary {
  start(bindAddress: string): void;
  stop(): void;
  setExpectedSource(address: string): void;
  prepareEpoch(epoch: number, firstFrameSeq: number): void;
  notifyAnchorAccepted(): void;
}

export interface OptionalMediaAuxiliaryFactory {
  create(hooks: OptionalMediaAuxiliaryHooks): OptionalMediaAuxiliary;
}

export function effectiveLowLatency(requested: boolean, auxiliaryAvailable: boolean): boolean {
  return requested && auxiliaryAvailable;
}

export interface OptionalMediaCapability {
  version: number;
  port: number;
}

export function normalizeOptionalMediaCapability(version: number, port: number): OptionalMediaCapability {
  if (version <= 0) {
    return { version: 0, port: 0 };
  }
  return { version: version, port: Math.max(0, port) };
}
