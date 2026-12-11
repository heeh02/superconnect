import type { EphemeralKeyPair } from '../services/wireless/AuthCrypto';
import type { ControlEnvelopeErrorReason } from './ControlEnvelopeKinds.generated';
import type { CoreSessionEvent, CoreSessionFatalReason } from './CoreSessionContract';

export interface EnrollmentEnvelope {
  encryptedSecret: Uint8Array;
  salt: Uint8Array;
  nonce: Uint8Array;
}

export interface ArtifactRecord {
  bytes?: Uint8Array;
  keyPair?: EphemeralKeyPair;
  envelope?: EnrollmentEnvelope;
  invalid?: boolean;
}

export interface DriverCallbacks {
  /** Initiator-only hello effect; responder composition leaves this unset. */
  sendHello?: (publicKey: Uint8Array) => void;
  /** Source hello completion; the dialer awaits the actual ordered socket write when present. */
  sendHelloCompleted?: (publicKey: Uint8Array) => Promise<void>;
  /** Source control completion for Auth and video_config; ordinary receiver writes stay unchanged. */
  sendControlBytesCompleted?: (payload: Uint8Array) => Promise<void>;
  sendControlError: (reason: ControlEnvelopeErrorReason) => void;
  sendSessionFatalError: (reason: CoreSessionFatalReason) => void;
  sendControlBytes: (payload: Uint8Array) => void;
  submitFinalControlBytes: (
    payload: Uint8Array, generation: number, operation: number,
  ) => Promise<void>;
  submitFinalHelloAck: (generation: number, operation: number) => Promise<void>;
  releaseFinalAckOutbound: () => void;
  sendHelloAck: (nonce: Uint8Array | null, enrollment: boolean,
                 publicKey: Uint8Array | null) => void;
  claimAdmission: () => boolean;
  pairingPromptStarted: () => void;
  handshakeTimerArmed: () => void;
  admissionRejected: () => void;
  ready: () => void;
  closeTransport: () => void;
}

export interface PendingEnrollment {
  operation: number;
  localKey: number;
  peerKey: number;
}

export interface EffectExecution {
  follow?: CoreSessionEvent;
  close?: boolean;
  closeHandled?: boolean;
}
