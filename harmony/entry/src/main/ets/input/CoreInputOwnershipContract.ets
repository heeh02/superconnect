/** Frozen numeric values from superconnect_input_ownership.h v1. */
export enum CoreInputOwnershipEventKind {
  Begin = 1,
  DriverReady = 2,
  DriverFailed = 3,
  Input = 4,
  EscapeGesture = 5,
  ReleaseRequested = 6,
  ConnectionLost = 7,
  DriverReleased = 8,
  ResetSendSettled = 9,
}

export enum CoreInputOwnershipEffectKind {
  InstallDriver = 1,
  ForwardInput = 2,
  SendRemoteReset = 3,
  ReleaseDriver = 4,
  OwnershipChanged = 5,
  Fatal = 6,
}

export enum CoreInputKind { Key = 1, Pointer = 2 }
export enum CoreInputResetOutcome { Sent = 1, TransportUnavailable = 2 }
export enum CoreInputOwnershipState { Local = 0, Arming = 1, Remote = 2, Releasing = 3 }
export enum CoreInputOwnershipFatalReason {
  DriverFailed = 1,
  ActionIdExhausted = 2,
  InputSequenceExhausted = 3,
}

export interface CoreInputOwnershipEvent {
  kind: CoreInputOwnershipEventKind;
  generation: number;
  inputKind?: CoreInputKind;
  resetOutcome?: CoreInputResetOutcome;
  sequence?: number;
  driverOperationId?: number;
  remoteResetId?: number;
}

export interface CoreInputOwnershipEffect {
  kind: CoreInputOwnershipEffectKind;
  value: number;
  generation: number;
  sequence: number;
  driverOperationId: number;
  remoteResetId: number;
}

export interface CoreInputOwnershipSnapshot {
  state: CoreInputOwnershipState;
  activeGeneration: number;
}
