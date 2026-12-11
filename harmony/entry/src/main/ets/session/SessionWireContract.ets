export enum AuthVerdict { Exempt, Refuse, Steady, Enroll }

export interface AuthDecision {
  verdict: AuthVerdict;
  /** Enroll resolves after the user decides; true means the credential driver persisted the secret. */
  approve?: Promise<boolean>;
}

/** Policy, UI and credential I/O only. Session state and deterministic crypto live elsewhere. */
export interface AuthGate {
  decide(macPeerId: string, deviceName: string, isLocalhost: boolean,
         ownerId: number, token: string): Promise<AuthDecision>;
  secretFor(macPeerId: string): Promise<Uint8Array | null>;
  /** Optional initiator-only store seam; it must not apply receiver wireless/prompt policy. */
  sourceCredentialFor?: (peerId: string) => Promise<Uint8Array | null>;
  storeSourceCredential?: (peerId: string, deviceName: string,
                           candidate: Uint8Array) => Promise<boolean>;
}

export type SendFn = (bytes: Uint8Array) => void;
/** Typed source-media fact; completion is the ordered writer's actual send result. */
export type SendMediaFn = (bytes: Uint8Array, keyframe: boolean) => Promise<void>;
export type SendCompletionFn = (bytes: Uint8Array) => Promise<void>;
export type LogFn = (msg: string) => void;

export interface HdrCaps { hlg: boolean; pq: boolean; }

export interface HelloAckCaps {
  codecs: string[];
  pen: boolean;
  screenWidth: number;
  screenHeight: number;
  scale: number;
  refreshRate: number;
  refreshRateMax: number;
  hdr?: HdrCaps;
}

export interface ControlMsg {
  type: string;
  seq?: number;
  t0?: number;
  t1?: number;
  role?: string;
  protocolVersion?: number;
  width?: number;
  height?: number;
  codec?: string;
  hdr?: string;
  lowLatency?: boolean;
  refreshRate?: number;
  caps?: HelloAckCaps;
  peerId?: string;
  platform?: string;
  deviceName?: string;
  supportedRoles?: string[];
  acceptedRole?: string;
  desiredRole?: string;
  appVersion?: string;
  message?: string;
  reason?: string;
  pairingToken?: string;
  udpVideoPort?: number;
  udpVideoVersion?: number;
  frameMetaVersion?: number;
  videoEpoch?: number;
  firstFrameSeq?: number;
  authVersion?: number;
  recordVersion?: number;
  ephPub?: string;
  nonce?: string;
  needsPairing?: boolean;
  encSecret?: string;
  salt?: string;
  aeadNonce?: string;
  proof?: string;
  macNonce?: string;
  capabilityNegotiationVersion?: number;
  capabilityIntentNegotiationVersion?: number;
  projectionMode?: string;
  mediaRecoveryVersion?: number;
  schemaVersion?: number;
  streamGenerationHi?: number;
  streamGenerationLo?: number;
  recoveryIdHi?: number;
  recoveryIdLo?: number;
  sourceFrameId?: number;
}
