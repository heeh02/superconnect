export enum ListenerEventKind {
  AppStarted = 1,
  AppStopped = 2,
  WirelessEndpointAvailable = 3,
  WirelessEndpointChanged = 4,
  WirelessEndpointUnavailable = 5,
  BindSucceeded = 6,
  BindFailed = 7,
  TimerFired = 8,
}

export enum ListenerEffectKind {
  StartListener = 1,
  StopListener = 2,
  ArmTimer = 3,
  CancelTimer = 4,
  Status = 5,
}

export enum ListenerRoute {
  None = 0,
  Wired = 1,
  Wireless = 2,
}

export enum ListenerStatus {
  None = 0,
  AppStarted = 1,
  AppStopped = 2,
  Binding = 3,
  Listening = 4,
  RetryScheduled = 5,
  EndpointUnavailable = 6,
  RouteStopped = 7,
  IdentifierSpaceExhausted = 8,
}

export enum ListenerPhase {
  Stopped = 1,
  Binding = 2,
  Listening = 3,
  WaitingRetry = 4,
}

export interface ListenerEvent {
  kind: ListenerEventKind;
  route?: ListenerRoute;
  endpointGeneration?: number;
  attemptId?: number;
  timerToken?: number;
}

export interface ListenerEffect {
  kind: ListenerEffectKind;
  route: ListenerRoute;
  status: ListenerStatus;
  backoffStep: number;
  endpointGeneration: number;
  attemptId: number;
  timerToken: number;
  delayMs: number;
}

export interface ListenerLifecycleSnapshot {
  running: boolean;
  wirelessObservationGeneration: number;
  wirelessEndpointGeneration: number;
  wiredPhase: ListenerPhase;
  wirelessPhase: ListenerPhase;
  wiredAttemptId: number;
  wirelessAttemptId: number;
  wiredRetryToken: number;
  wirelessRetryToken: number;
  wiredBackoffStep: number;
  wirelessBackoffStep: number;
  nextOperationId: number;
}
