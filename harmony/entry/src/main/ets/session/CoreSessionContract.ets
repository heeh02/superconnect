/** Numeric values are the frozen superconnect_session.h v1 ABI. */
export enum CoreSessionSide { Initiator = 1, Responder = 2 }
export enum CoreSessionOrigin { TrustedLocal = 1, MutualAuthenticationRequired = 2 }
export enum CoreSessionMediaRole { Host = 1, Receiver = 2 }
export enum CoreSessionCredentialState { None = 0, Missing = 1, Present = 2, Unavailable = 3 }

export enum CoreSessionPhase {
  Idle = 0, Transport = 1, Hello = 2, Credential = 3, Enrollment = 4, MutualAuth = 5,
  Admission = 6, FinalAck = 7, CapabilityCommit = 8, Ready = 9, Streaming = 10,
  Closing = 11, Closed = 12, Fatal = 13,
}

export enum CoreSessionEventKind {
  Start = 1, TransportOpened = 2, PeerHelloAck = 3, PeerHello = 4,
  CredentialLoaded = 5, EnrollmentOpened = 6, EnrollmentApproved = 7,
  EnrollmentPrepared = 8, ChallengeGenerated = 9, AuthProofCreated = 10,
  PeerAuth = 11, PeerProofVerified = 12, AdmissionClaimSucceeded = 13,
  AdmissionClaimFailed = 14, MutualProofCreated = 15, PeerAuthAck = 16,
  MutualProofVerified = 17, CredentialWriteCompleted = 18, FinalAckSubmitted = 19,
  CapabilitiesCommitted = 20, StreamingStarted = 21, CloseRequested = 22,
  TransportClosed = 23, TransportFailed = 24, TimerFired = 25,
}

export enum CoreSessionEffectKind {
  OpenTransport = 1, ArmHandshakeTimer = 2, CancelHandshakeTimer = 3, SendHello = 4,
  LoadCredential = 5, OpenEnrollment = 6, RequestEnrollmentApproval = 7,
  PrepareEnrollment = 8, GenerateChallenge = 9, SendHelloAck = 10,
  SendEnrollment = 11, CreateAuthProof = 12, VerifyPeerProof = 13,
  ClaimAdmission = 14, CreateMutualProof = 15, SubmitFinalAuthAck = 16,
  SubmitFinalHelloAck = 17, SendAuth = 18, VerifyMutualProof = 19,
  WriteCredential = 20, CancelCredentialWrite = 21, CommitCapabilities = 22,
  NotifyReady = 23, NotifyStreaming = 24, CloseTransport = 25, NotifyClosed = 26,
  ReleaseAdmission = 27, NotifyFatal = 28,
}

export enum CoreSessionFatalReason {
  None = 0, AuthenticationRequired = 1, AuthenticationFailed = 2,
  UnexpectedReenrollment = 3, CredentialUnavailable = 4, CapabilityCommitFailed = 5,
  AdmissionRejected = 6, HandshakeTimedOut = 7, IdentifierSpaceExhausted = 8,
  TransportFailed = 9, FinalAckFailed = 10, PairingRejected = 11,
}

export interface CoreSessionConfig {
  generation: number;
  firstOperationId: number;
  localEnrollmentKey: number;
  side: CoreSessionSide;
  mediaRole: CoreSessionMediaRole;
  origin: CoreSessionOrigin;
  localIdentity: string;
}

export interface CoreSessionEvent {
  kind: CoreSessionEventKind;
  generation?: number;
  operation?: number;
  timerToken?: number;
  admissionClaim?: number;
  credentialState?: CoreSessionCredentialState;
  credential?: number;
  candidateCredential?: number;
  challenge?: number;
  localChallenge?: number;
  peerChallenge?: number;
  proof?: number;
  envelope?: number;
  localEnrollmentKey?: number;
  peerEnrollmentKey?: number;
  authVersion?: number;
  enrollment?: boolean;
  approved?: boolean;
  valid?: boolean;
  success?: boolean;
  peerIdentity?: string;
}

export interface CoreSessionEffect {
  kind: CoreSessionEffectKind;
  fatalReason: CoreSessionFatalReason;
  presence: number;
  generation: number;
  operation: number;
  timerToken: number;
  admissionClaim: number;
  credential: number;
  candidateCredential: number;
  challenge: number;
  localChallenge: number;
  peerChallenge: number;
  proof: number;
  envelope: number;
  localEnrollmentKey: number;
  peerEnrollmentKey: number;
  authVersion: number;
  mediaRole: CoreSessionMediaRole;
  enrollment: boolean;
  identity: string;
}

export interface CoreSessionSnapshot {
  generation: number;
  phase: CoreSessionPhase;
  pendingTimerCount: number;
  pendingOperationCount: number;
  invariantsHold: boolean;
}

/** v1 freezes Mac/source → tablet/receiver. v2+ must explicitly offer that complementary role. */
export function acceptsReceiverCapabilities(protocolVersion: number | undefined,
                                            desiredRole: string | undefined,
                                            supportedRoles: string[] | undefined): boolean {
  const version: number = protocolVersion ?? 1;
  if (version <= 1 && desiredRole === undefined && supportedRoles === undefined) { return true; }
  const desiredSource: boolean = desiredRole === 'host' || desiredRole === 'source';
  if (!desiredSource || supportedRoles === undefined || supportedRoles.length === 0) { return false; }
  for (const role of supportedRoles) {
    if (role === 'host' || role === 'source') { return true; }
  }
  return false;
}
