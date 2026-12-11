export enum AdmissionEventKind {
  Accepted = 1,
  PairingPrompt = 2,
  Authenticated = 3,
  TimedOut = 4,
  Closed = 5,
}

export interface AdmissionEvent {
  kind: AdmissionEventKind;
  id: number;
  tokenLow?: number;
  tokenHigh?: number;
}

/** Numeric values intentionally match ScAdmissionEffectV1.kind. */
export enum AdmissionActionKind {
  ArmTimer = 1,
  CancelTimer = 2,
  Claim = 3,
  RejectBusy = 4,
  RejectCapacity = 5,
  Close = 6,
  PendingReleased = 7,
  ActiveReleased = 8,
}

export enum AdmissionTimerKind {
  None = 0,
  Authentication = 1,
  Pairing = 2,
}

export interface AdmissionAction {
  kind: AdmissionActionKind;
  id: number;
  tokenLow: number;
  tokenHigh: number;
  timerKind: AdmissionTimerKind;
  timeoutMs: number;
}
