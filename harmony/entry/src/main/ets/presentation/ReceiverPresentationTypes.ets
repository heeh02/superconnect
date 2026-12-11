/** Stable values mirror superconnect_receiver_presentation.h exactly. */
export enum ReceiverPhase {
  Idle = 1,
  Listening = 2,
  Authenticating = 3,
  AwaitingApproval = 4,
  PreparingMedia = 5,
  AwaitingAnchor = 6,
  Streaming = 7,
  Recovering = 8,
  Degraded = 9,
  Failed = 10,
}

export enum ControlOwnership {
  Unavailable = 0,
  Local = 1,
  Arming = 2,
  Remote = 3,
  Releasing = 4,
}

export enum PresentationTone {
  Neutral = 1,
  Busy = 2,
  Waiting = 3,
  Success = 4,
  Failure = 5,
}

export enum PresentationReason {
  None = 0,
  WirelessEndpointChanged = 1,
  ListenerRetry = 2,
  ListenerBindFailed = 3,
  DecoderBacklog = 4,
  DecoderInputFailure = 5,
  DecoderFatal = 6,
  DecoderRebuildFailed = 7,
  UdpFallback = 8,
  SessionClosed = 9,
  SessionFailed = 10,
  SoftwareVideoPath = 11,
  InputFailure = 12,
  ApprovalRejected = 13,
}

export enum PresentationAutoAction {
  None = 0,
  RebindWirelessListener = 1,
  RetryListener = 2,
  RequestAnchor = 3,
  RebuildDecoderAndRequestAnchor = 4,
  FallBackToReliableTransport = 5,
  ResumeListening = 6,
}

export enum ReceiverProjectionMode {
  Extend = 1,
  Mirror = 2,
  Primary = 3,
}

export enum ReceiverMediaProgressPhase {
  AwaitingAnchor = 1,
  Active = 2,
  Recovering = 3,
  Fatal = 4,
}

export enum ReceiverMediaBottleneck {
  None = 0,
  AwaitingAnchor = 1,
  DecoderSubmit = 2,
  DecoderOutput = 3,
  RenderCalled = 4,
  Presented = 5,
  Fatal = 6,
}

export enum ReceiverMediaFatalReason {
  None = 0,
  Decoder = 1,
  Renderer = 2,
  Surface = 3,
  Internal = 4,
}

/** Driver facts only. UI strings and executable effects never cross this boundary. */
export enum PresentationFactKind {
  ListenerStarting = 1,
  ListenerListening = 2,
  ListenerRebinding = 3,
  ListenerRetryScheduled = 4,
  ListenerFailed = 5,
  AdmissionAccepted = 6,
  AdmissionAwaitingApproval = 7,
  AdmissionAuthenticated = 8,
  AdmissionRejected = 9,
  CapabilityCommitted = 10,
  SessionReady = 11,
  SessionClosed = 12,
  SessionFailed = 13,
  MediaConfigured = 14,
  MediaAwaitingAnchor = 15,
  MediaAnchorDecoded = 16,
  MediaAnchorPresented = 17,
  MediaRecoveryStarted = 18,
  MediaHealthy = 19,
  MediaDegraded = 20,
  MediaFailed = 21,
  MediaProgress = 22,
  InputLocal = 23,
  InputArming = 24,
  InputRemote = 25,
  InputReleasing = 26,
  InputUnavailable = 27,
  InputFailed = 28,
}

export interface ReceiverPresentationFact {
  kind: PresentationFactKind;
  generation: number;
  reason: PresentationReason;
  first: number;
  second: number;
  third: number;
  revision: number;
  primary: boolean;
}

export function presentationFact(kind: PresentationFactKind, generation: number = 0,
                                 reason: PresentationReason = PresentationReason.None,
                                 first: number = 0, second: number = 0,
                                 third: number = 0, revision: number = 0,
                                 primary: boolean = false): ReceiverPresentationFact {
  return {
    kind: kind, generation: generation, reason: reason,
    first: first, second: second, third: third, revision: revision, primary: primary,
  };
}

export interface ReceiverPresentationSnapshot {
  phase: ReceiverPhase;
  control: ControlOwnership;
  tone: PresentationTone;
  reason: PresentationReason;
  autoAction: PresentationAutoAction;
  noticeReason: PresentationReason;
  noticeAction: PresentationAutoAction;
  projection: ReceiverProjectionMode;
  mediaProgressPhase: ReceiverMediaProgressPhase;
  mediaBottleneck: ReceiverMediaBottleneck;
  mediaFatalReason: ReceiverMediaFatalReason;
  generation: number;
  progressRevision: number;
  videoWidth: number;
  videoHeight: number;
  retryDelayMs: number;
  listenerReady: boolean;
  anchorDecoded: boolean;
  anchorPresented: boolean;
  showsVideo: boolean;
  outputPathKnown: boolean;
  softwareVideoPath: boolean;
  inputReturnSupported: boolean;
}

export interface ReceiverPresentationUpdate {
  accepted: boolean;
  changed: boolean;
  rejection: number;
  snapshot: ReceiverPresentationSnapshot;
}

export interface ReceiverPresentationCopy {
  phase: string;
  headline: string;
  detail: string;
  autoAction: string;
  controlHint: string;
  accessibility: string;
  notice: string;
  noticeAction: string;
}

/** Placeholder used only until the active Rust owner publishes its first snapshot. */
export function receiverPresentationInitialSnapshot(): ReceiverPresentationSnapshot {
  return {
    phase: ReceiverPhase.Idle,
    control: ControlOwnership.Unavailable,
    tone: PresentationTone.Neutral,
    reason: PresentationReason.None,
    autoAction: PresentationAutoAction.None,
    noticeReason: PresentationReason.None,
    noticeAction: PresentationAutoAction.None,
    projection: ReceiverProjectionMode.Extend,
    mediaProgressPhase: ReceiverMediaProgressPhase.AwaitingAnchor,
    mediaBottleneck: ReceiverMediaBottleneck.AwaitingAnchor,
    mediaFatalReason: ReceiverMediaFatalReason.None,
    generation: 0,
    progressRevision: 0,
    videoWidth: 0,
    videoHeight: 0,
    retryDelayMs: 0,
    listenerReady: false,
    anchorDecoded: false,
    anchorPresented: false,
    showsVideo: false,
    outputPathKnown: false,
    softwareVideoPath: false,
    inputReturnSupported: true,
  };
}
