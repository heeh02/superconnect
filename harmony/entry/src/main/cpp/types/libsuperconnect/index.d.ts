// Type declarations for the native module `libsuperconnect.so`.
// ArkTS: import sc from 'libsuperconnect.so'

/** Rust wire ABI marker. Production startup fails closed unless this is v1. */
export const coreWireAbiVersion: () => number;
/** Commercial verifier linkage marker. It never grants access by itself. */
export const commercialVerifierAvailable: () => boolean;
export interface CommercialGrantVerification {
  readonly status: number;
  readonly grant: number; // 1=supporter, 2=all-device when status is 0
  readonly validity: number; // 1=online, 2=offline grace when status is 0
  readonly expiresAtUnixSeconds: number;
  readonly offlineGraceUntilUnixSeconds: number;
  readonly grantVersion: number;
}
/** Verifies SC-LICENSE-v1 in Rust. A non-zero status is a rejection, never an exception-based grant. */
export const commercialGrantVerify: (
  token: Uint8Array,
  publicKeySEC1: Uint8Array,
  issuer: string,
  audience: string,
  deviceThumbprintSHA256: Uint8Array,
  nowUnixSeconds: number,
  lastTrustedServerUnixSeconds: number,
) => CommercialGrantVerification;

/** Rust SC-AUTH-v1 marker. Wireless authentication fails closed unless this is v1. */
export const coreAuthAbiVersion: () => number;
export const coreAuthWireEncode: (record: Uint8Array) => Uint8Array | null;
export const coreAuthWireDecode: (wire: Uint8Array) => Uint8Array | null;
export const coreAuthValidatePeerId: (peerId: string) => boolean;
export const coreAuthCreateProof: (
  pairSecret: Uint8Array,
  proverId: string,
  verifierId: string,
  nonce: Uint8Array,
) => Uint8Array;
export const coreAuthVerifyProof: (
  proof: Uint8Array,
  pairSecret: Uint8Array,
  proverId: string,
  verifierId: string,
  nonce: Uint8Array,
) => boolean;
export const coreAuthPublicKey: (privateScalar: Uint8Array) => Uint8Array;
export const coreAuthDerivePairKey: (
  privateScalar: Uint8Array,
  peerPublicKey: Uint8Array,
  pairingSalt: Uint8Array,
) => Uint8Array;
export const coreAuthSealPairSecret: (
  pairSecret: Uint8Array,
  pairKey: Uint8Array,
  nonce: Uint8Array,
) => Uint8Array;
export const coreAuthOpenPairSecret: (
  sealedSecret: Uint8Array,
  pairKey: Uint8Array,
  nonce: Uint8Array,
) => Uint8Array;

/** Canonical SC-RECORD-v1 authenticated record layer. Handles are single-owner and serial. */
export const coreRecordAbiVersion: () => number;
export interface CoreRecordSealerHandle { readonly __coreRecordSealerHandle: never; }
export interface CoreRecordOpenerHandle { readonly __coreRecordOpenerHandle: never; }
export interface CoreRecordOpenResult {
  readonly flags: number;
  readonly payload: Uint8Array;
}
export const coreRecordContextDerive: (
  initiatorPeerId: string,
  responderPeerId: string,
  responderChallenge: Uint8Array,
  initiatorChallenge: Uint8Array,
) => Uint8Array;
export const coreRecordSealerNew: (config: Uint8Array) => CoreRecordSealerHandle;
export const coreRecordOpenerNew: (config: Uint8Array) => CoreRecordOpenerHandle;
export const coreRecordSeal: (
  handle: CoreRecordSealerHandle,
  recordType: number,
  flags: number,
  plaintext: Uint8Array,
) => Uint8Array;
export const coreRecordOpen: (
  handle: CoreRecordOpenerHandle,
  expectedRecordType: number,
  record: Uint8Array,
) => CoreRecordOpenResult;
export const coreRecordSealerFree: (handle: CoreRecordSealerHandle) => void;
export const coreRecordOpenerFree: (handle: CoreRecordOpenerHandle) => void;

/** Canonical Auth -> Record -> Capability -> Ready owner and authenticated frame data plane. */
export interface CoreSecureConnectionHandle {
  readonly __coreSecureConnectionHandle: never;
}
export interface CoreSecureInboundFrame {
  readonly channel: number;
  readonly flags: number;
  readonly payload: Uint8Array;
  readonly control: Uint8Array | null;
}
export const coreSecureConnectionAbiVersion: () => number;
export const coreSecureConnectionNew:
  (config: Uint8Array) => CoreSecureConnectionHandle;
export const coreSecureConnectionApplySession:
  (handle: CoreSecureConnectionHandle, event: Uint8Array) => Uint8Array;
export const coreSecureConnectionObserveRecordVersion:
  (handle: CoreSecureConnectionHandle, generation: number, version: number) => Uint8Array;
export const coreSecureConnectionRecordMaterialPrepared:
  (handle: CoreSecureConnectionHandle, material: Uint8Array) => Uint8Array;
export const coreSecureConnectionRecordsActivated:
  (handle: CoreSecureConnectionHandle, generation: number, operation: number,
   success: boolean) => Uint8Array;
export const coreSecureConnectionSnapshot:
  (handle: CoreSecureConnectionHandle) => Uint8Array;
export const coreSecureConnectionSealFrame:
  (handle: CoreSecureConnectionHandle, channel: number, flags: number,
   payload: Uint8Array) => Uint8Array;
/** Native worker path: Rust VideoMeta-v2 + SC-RECORD seal, with only sealed bytes returned to ArkTS. */
export const coreSecureConnectionSealVideoAsync:
  (handle: CoreSecureConnectionHandle, fields: Uint32Array, payload: Uint8Array) => Promise<Uint8Array>;
export const coreSecureConnectionPush:
  (handle: CoreSecureConnectionHandle, bytes: Uint8Array) => CoreSecureInboundFrame[];
export const coreSecureConnectionDrainEffects:
  (handle: CoreSecureConnectionHandle) => Uint8Array;
export const coreSecureConnectionFree: (handle: CoreSecureConnectionHandle) => void;

/** Canonical connection recovery reducer used by the Harmony Source owner. */
export interface CoreConnectionRecoveryHandle {
  readonly __coreConnectionRecoveryHandle: never;
}
export const coreConnectionRecoveryAbiVersion: () => number;
export const coreConnectionRecoveryNew: (config: Uint8Array) => CoreConnectionRecoveryHandle;
export const coreConnectionRecoveryApply: (
  handle: CoreConnectionRecoveryHandle, event: Uint8Array) => Uint8Array;
export const coreConnectionRecoverySnapshot: (
  handle: CoreConnectionRecoveryHandle) => Uint8Array;
export const coreConnectionRecoveryFree: (handle: CoreConnectionRecoveryHandle) => void;

/** Opaque, single-owner ScSession reducer. Inputs/outputs are exact versioned C ABI records. */
export interface CoreSessionHandle { readonly __coreSessionHandle: never; }
export const coreSessionAbiVersion: () => number;
export const coreSessionNew: (config: Uint8Array) => CoreSessionHandle;
export const coreSessionApply: (handle: CoreSessionHandle, event: Uint8Array) => Uint8Array;
export const coreSessionSnapshot: (handle: CoreSessionHandle) => Uint8Array;
export const coreSessionHelloWireEncode: (record: Uint8Array) => Uint8Array | null;
export const coreSessionHelloWireDecode: (wire: Uint8Array) => Uint8Array | null;
export const coreControlEnvelopeDecode: (wire: Uint8Array) => Uint8Array | null;
export const coreControlCapsUpdateEncode: (record: Uint8Array) => Uint8Array | null;
export const coreControlTextEncode: (text: Uint8Array) => Uint8Array | null;
export const coreControlErrorEncode: (reason: number) => Uint8Array | null;
export const coreControlSessionFatalErrorEncode: (reason: number) => Uint8Array | null;
/** UDP auxiliary tokens are exactly UInt32; wider CONTROL identities stay in the raw ABI record. */
export const coreControlUdpAuxEncode: (kind: number, token: number) => Uint8Array | null;
export const coreControlAuxAnchorAcceptedEncode:
  (generationHi: number, generationLo: number, sourceFrameId: number) => Uint8Array | null;
export const coreSessionFree: (handle: CoreSessionHandle) => void;

/** Opaque single-owner ScInputOwnership reducer; all records are exact v1 C ABI bytes. */
export interface CoreInputOwnershipHandle { readonly __coreInputOwnershipHandle: never; }
/** Production input forwarding fails closed unless this marker is v1. */
export const coreInputOwnershipAbiVersion: () => number;
export const coreInputOwnershipNew: (config: Uint8Array) => CoreInputOwnershipHandle;
export const coreInputOwnershipApply:
  (handle: CoreInputOwnershipHandle, event: Uint8Array) => Uint8Array;
export const coreInputOwnershipSnapshot:
  (handle: CoreInputOwnershipHandle) => Uint8Array;
export const coreInputResetWireEncode: (record: Uint8Array) => Uint8Array | null;
export const coreInputResetWireDecode: (wire: Uint8Array) => Uint8Array | null;
export const coreSessionControlWireEncode: (record: Uint8Array) => Uint8Array | null;
export const coreSessionControlWireDecode: (wire: Uint8Array) => Uint8Array | null;
export const coreInputOwnershipFree: (handle: CoreInputOwnershipHandle) => void;

/** Opaque, single-owner role/capability negotiation reducer. */
export interface CoreCapabilityHandle { readonly __coreCapabilityHandle: never; }
export const coreCapabilityAbiVersion: () => number;
export const coreCapabilityNew: (config: Uint8Array) => CoreCapabilityHandle;
export const coreCapabilityApply: (handle: CoreCapabilityHandle, event: Uint8Array) => Uint8Array;
export const coreCapabilitySnapshot: (handle: CoreCapabilityHandle) => Uint8Array;
export const coreCapabilityFree: (handle: CoreCapabilityHandle) => void;
export const coreCapabilityWireEncode: (event: Uint8Array) => Uint8Array | null;
export const coreCapabilityWireDecode: (wire: Uint8Array) => Uint8Array | null;

/** Opaque, single-owner active capability-intent v2 reducer. */
export interface CoreCapabilityIntentV2Handle {
  readonly __coreCapabilityIntentV2Handle: never;
}
export const coreCapabilityIntentV2AbiVersion: () => number;
export const coreCapabilityIntentV2New:
  (config: Uint8Array) => CoreCapabilityIntentV2Handle;
export const coreCapabilityIntentV2Apply:
  (handle: CoreCapabilityIntentV2Handle, event: Uint8Array) => Uint8Array;
export const coreCapabilityIntentV2Snapshot:
  (handle: CoreCapabilityIntentV2Handle) => Uint8Array;
export const coreCapabilityIntentV2Free:
  (handle: CoreCapabilityIntentV2Handle) => void;
export const coreCapabilityIntentV2WireEncode:
  (record: Uint8Array) => Uint8Array | null;
export const coreCapabilityIntentV2WireDecode:
  (wire: Uint8Array) => Uint8Array | null;
export const coreCapabilityIntentV2ProfileWireEncode:
  (record: Uint8Array) => Uint8Array | null;
export const coreCapabilityIntentV2ProfileWireDecode:
  (wire: Uint8Array) => Uint8Array | null;

/** Opaque, single-owner receiver listener lifecycle reducer. */
export interface CoreListenerHandle { readonly __coreListenerHandle: never; }
/** Production startup fails closed unless the portable listener ABI is v1. */
export const coreListenerAbiVersion: () => number;
export const coreListenerNew: (config: Uint8Array) => CoreListenerHandle;
export const coreListenerApply: (handle: CoreListenerHandle, event: Uint8Array) => Uint8Array;
export const coreListenerSnapshot: (handle: CoreListenerHandle) => Uint8Array;
export const coreListenerFree: (handle: CoreListenerHandle) => void;

/** Opaque, single-owner Rust receiver presentation reducer. */
export interface CoreReceiverPresentationHandle {
  readonly __coreReceiverPresentationHandle: never;
}
export const coreReceiverPresentationAbiVersion: () => number;
export const coreReceiverPresentationNew:
  (config: Uint8Array) => CoreReceiverPresentationHandle;
export const coreReceiverPresentationApply:
  (handle: CoreReceiverPresentationHandle, event: Uint8Array) => Uint8Array;
export const coreReceiverPresentationSnapshot:
  (handle: CoreReceiverPresentationHandle) => Uint8Array;
export const coreReceiverPresentationFree:
  (handle: CoreReceiverPresentationHandle) => void;

/** Process-wide single-owner ScReceiverProgress. Records are exact little-endian C ABI bytes. */
export const coreReceiverProgressAbiVersion: () => number;
export const coreReceiverProgressNowUs: () => number;
export const coreReceiverProgressBegin: (config: Uint8Array) => void;
export const coreReceiverProgressApply: (event: Uint8Array) => Uint8Array;
export const coreReceiverProgressSnapshot: (observedAtUs: number) => Uint8Array;
export const coreReceiverProgressWireEncode: (record: Uint8Array) => Uint8Array | null;
export const coreReceiverProgressWireDecode: (source: Uint8Array) => Uint8Array | null;
export const coreMediaRecoveryWireEncode: (record: Uint8Array) => Uint8Array | null;
export const coreMediaRecoveryWireDecode: (source: Uint8Array) => Uint8Array | null;
export const coreKeyframeRequestWireEncode: (record: Uint8Array) => Uint8Array | null;
export const coreKeyframeRequestWireDecode: (source: Uint8Array) => Uint8Array | null;
export const coreVideoConfigWireEncode: (record: Uint8Array) => Uint8Array | null;
export const coreVideoConfigWireDecode: (source: Uint8Array) => Uint8Array | null;
export const coreReceiverProgressClose: () => void;
export interface ReceiverProgressStageEvent {
  stage: number; // 2=DecoderSubmit, 3=DecoderOutput (ScReceiverProgress event values)
  sessionGeneration: number;
  sourceFrameId: number;
}
export const coreReceiverProgressWatchFrame: (sourceFrameId: number) => void;
export const setReceiverProgressStageCallback:
  (callback: ((event: ReceiverProgressStageEvent) => void) | null) => void;

/** Rust ScMediaRecovery is always linked; UDP effects remain capability-negotiated. */
export const coreMediaRecoveryAbiVersion: () => number;
export interface CoreMediaRecoveryHandle {
  readonly __coreMediaRecoveryHandle: never;
}
export const coreMediaRecoveryNew: (config: Uint8Array) => CoreMediaRecoveryHandle;
export const coreMediaRecoveryApply: (
  handle: CoreMediaRecoveryHandle, event: Uint8Array) => Uint8Array;
export const coreMediaRecoverySnapshot: (
  handle: CoreMediaRecoveryHandle) => Uint8Array;
export const coreMediaRecoveryFree: (handle: CoreMediaRecoveryHandle) => void;

/** Rust-owned UDP video packetizer and reassembler. Each ArkTS worker owns its own handle. */
export const coreUdpVideoAvailable: () => boolean;
export interface CoreUdpVideoReassemblerHandle {
  readonly __coreUdpVideoReassemblerHandle: never;
}
export interface CoreUdpVideoPacketInfo {
  readonly isKeyframe: boolean;
  readonly fragIndex: number;
  readonly fragCount: number;
  readonly frameSeq: number;
  readonly gopEpoch: number;
  readonly payload: Uint8Array;
}
export interface CoreUdpVideoFrame {
  readonly frame: Uint8Array;
  readonly isKeyframe: boolean;
}
export interface CoreUdpVideoIngestResult {
  readonly kind: number; // 0=incomplete, 1=frame, 2=stale, 3=malformed
  readonly frames: CoreUdpVideoFrame[];
}
export interface CoreUdpVideoActivateResult {
  readonly activated: boolean;
  readonly frames: CoreUdpVideoFrame[];
}
export interface CoreUdpVideoState {
  readonly needsKeyframe: boolean;
  readonly shouldRequestKeyframe: boolean;
  readonly hasPendingEpoch: boolean;
}
export const coreUdpVideoPacketize: (
  prefix: Uint8Array,
  frame: Uint8Array,
  frameSeq: number,
  gopEpoch: number,
  isKeyframe: boolean,
  maxPayload: number,
) => Uint8Array[];
export const coreUdpVideoParse: (packet: Uint8Array) => CoreUdpVideoPacketInfo | null;
export const coreUdpVideoProbeEncode: (token: number) => Uint8Array;
export const coreUdpVideoProbeDecode: (packet: Uint8Array) => number | null;
export const coreUdpVideoReassemblerNew: () => CoreUdpVideoReassemblerHandle;
export const coreUdpVideoReassemblerReset: (handle: CoreUdpVideoReassemblerHandle) => void;
export const coreUdpVideoReassemblerPrepareEpoch: (
  handle: CoreUdpVideoReassemblerHandle,
  epoch: number,
  hasFirstSequence: boolean,
  firstSequence: number,
) => void;
export const coreUdpVideoReassemblerActivateEpoch: (
  handle: CoreUdpVideoReassemblerHandle,
) => CoreUdpVideoActivateResult;
export const coreUdpVideoReassemblerIngest: (
  handle: CoreUdpVideoReassemblerHandle,
  packet: Uint8Array,
) => CoreUdpVideoIngestResult;
export const coreUdpVideoReassemblerState: (
  handle: CoreUdpVideoReassemblerHandle,
) => CoreUdpVideoState;
export const coreUdpVideoReassemblerFree: (handle: CoreUdpVideoReassemblerHandle) => void;

/** Opaque, serial admission owner backed by the portable Rust reducer. */
export interface CoreAdmissionHandle { readonly __coreAdmissionHandle: never; }
export const coreAdmissionNew: (maxPending: number) => CoreAdmissionHandle;
/**
 * Event fields are kind, owner low/high, token low/high. The returned Uint32Array contains
 * 8-word effect records: kind, timerKind, owner low/high, token low/high, timeout low/high.
 */
export const coreAdmissionApply: (
  handle: CoreAdmissionHandle,
  kind: number,
  ownerLow: number,
  ownerHigh: number,
  tokenLow: number,
  tokenHigh: number,
) => Uint32Array;
/** active owner low/high, pending count, configured maximum. */
export const coreAdmissionSnapshot: (handle: CoreAdmissionHandle) => Uint32Array;
export const coreAdmissionFree: (handle: CoreAdmissionHandle) => void;

/** Opaque, single-owner pull decoder. No native pointer is exposed or retained by ArkTS. */
export interface CoreFrameDecoderHandle { readonly __coreFrameDecoderHandle: never; }

export interface CoreDecodedFrame {
  channel: number;
  flags: number;
  payload: Uint8Array;
}

export interface CoreVideoMetaDecode {
  result: number; // 1=absent, 2=valid, 3=malformed
  version: number;
  isSynthetic: boolean;
  isKeyframe: boolean;
  sourceFrameID: number;
  captureTimeMs: number;
  accessUnitSeq: number;
  payloadOffset: number;
  streamEpochLo: number;
  streamEpochHi: number;
}

export const coreEncodeFrame:
  (channel: number, flags: number, payload: Uint8Array) => Uint8Array;
export const coreFrameDecoderNew: () => CoreFrameDecoderHandle;
export const coreFrameDecoderPush:
  (handle: CoreFrameDecoderHandle, bytes: Uint8Array) => CoreDecodedFrame[];
export const coreFrameDecoderReset: (handle: CoreFrameDecoderHandle) => void;
export const coreFrameDecoderFree: (handle: CoreFrameDecoderHandle) => void;
export const coreEncodeInput:
  (integerFields: Uint32Array, floatFields: Float32Array) => Uint8Array;
/** Canonical Rust VideoFrameMeta v1/v2 prefix. fields =
 *  [wireVersion, isSynthetic, isKeyframe, sourceFrameID, captureTimeMs,
 *   accessUnitSeq, streamEpochLo, streamEpochHi]. */
export const coreEncodeVideoMeta: (fields: Uint32Array) => Uint8Array;
export const coreParseVideoMeta: (payload: Uint8Array) => CoreVideoMetaDecode;

/** Set the incoming video resolution (backing pixels) before frames arrive.
 *  Optional frameRate = negotiated stream rate (0/absent = no decoder frame-rate hint). */
/** Returns the active decoder generation, or 0 while no Surface/codec is available. */
export const setVideoSize: (width: number, height: number, frameRate?: number) => number;

/** Feed one Annex-B H.264/HEVC access unit (may include parameter sets on keyframes).
 *  Optional sourceFrameId (FrameIdentityV1): the Mac's frame identity from the VideoFrameMeta
 *  wire header (0/absent = legacy/unknown). Carried through the codec so decoderStats can name
 *  which desktop state is actually on screen.
 *
 *  Result: 0=Accepted into the native ordered pending queue, 1=DroppedAwaitingKeyframe,
 *  2=DecoderNotReady, 3=InputFailure, 4=Backlog. Accepted is an ordering barrier, not a promise
 *  of codec output; a later codec failure is reported through setDecoderEventCallback. */
export const pushVideo: (data: Uint8Array, isKeyframe: boolean, sourceFrameId?: number) => number;

/** True if the device has a HARDWARE HEVC decoder. */
export const supportsHevc: () => boolean;

/** HW HEVC decoder 10-bit/HDR support, bitmask: bit0=Main10 (10-bit), bit1=Main10 HDR10 (PQ). */
export const hdrDecodeCaps: () => number;

/** Select the decoder codec ("h264" | "hevc") before frames arrive. */
export const setCodec: (codec: string) => void;

/** Enable HDR decode/presentation ("off" | "hlg" | "pq") before frames arrive. */
export const setHdr: (mode: string) => void;

/** Paid pro-mode: shallower decode queue (cap 2 vs 3) to trim standing decode latency. */
export const setLowLatency: (on: boolean) => void;

/** End the native decoder generation. With expectedFatalGeneration, only that currently-fatal
 *  generation may be detached; stale/duplicate work returns false without touching a new codec. */
export const resetVideoSession: (expectedFatalGeneration?: number) => boolean;

/** True while the picture is frozen awaiting a keyframe (backlog drop) — the ink overlay pauses its fade. */
export const isAwaitingKeyframe: () => boolean;

/** The decoder's frame-identity pipeline ends + keyframe-gate state (FrameIdentityV1). */
export interface DecoderStats {
  lastSubmittedFrameId: number;  // last AU successfully submitted to OH_AVCodec (Mac sourceFrameID)
  lastOutputFrameId: number;     // last AU the codec OUTPUT (rendered or stale-dropped)
  lastRenderCalledFrameId: number; // last AU handed to RenderOutputBuffer (not panel-scan proof)
  decoderSubmitted: number;      // successful PushInputBuffer calls in this decoder generation
  decoderOutput: number;         // output callbacks in this decoder generation
  renderCalled: number;          // RenderOutputBuffer calls in this decoder generation
  decoderGeneration: number;     // current non-zero native codec generation; 0 = no live codec
  awaitingKeyframe: boolean;
}

/** decoderStats(): polled frame-identity accounting (receiver half of the FR120 contract). */
export const decoderStats: () => DecoderStats;

export interface DecoderEvent {
  reason: number;             // 1=backlog, 2=input_failure, 3=fatal_codec_error
  decoderGeneration: number; // codec instance that originated the event
  errorCode: number;          // native OH_AVCodec error; 0 for recoverable dependency/backlog events
  fatal: boolean;             // true requires full generation rebuild, false only requests an anchor
}

/** Decoder-local loss/fatal notification. The object form is current; number remains accepted by the
 *  receiver for compatibility with older native modules that only emitted reason. Pass null to clear. */
export const setDecoderEventCallback: (cb: ((event: DecoderEvent | number) => void) | null) => void;

/** Capture-only source seam. The callback receives copied H.264 access units after system picker consent.
 *  This API does not create SC-RECORD, authenticate a peer, or write a socket. */
export interface SourceCaptureVideoEvent {
  readonly type: 'video';
  readonly generation: number;
  readonly data: ArrayBuffer;
  readonly ptsUs: number;
  readonly keyframe: boolean;
  readonly width: number;
  readonly height: number;
}
export interface SourceCaptureStateEvent {
  readonly type: 'state';
  readonly generation: number;
  readonly state: string;
  readonly code: number;
  readonly errorCode: number;
}
export type SourceCaptureEvent = SourceCaptureVideoEvent | SourceCaptureStateEvent;
/** Opens the system screen-only picker; StartScreenCapture runs only after user selection.
 * The generation is echoed on every event so a restarted owner can reject stale callbacks. */
/** The callback is process-lifetime single-owner: a restart must pass the same function object. */
export const startSourceCapture: (
  width: number,
  height: number,
  generation: number,
  callback: (event: SourceCaptureEvent) => void,
) => number;
/** Stops capture (when active) and releases the native capture owner. */
export const stopSourceCapture: () => number;
/** Requests the next encoder output to be an IDR for a canonical recovery transaction. */
export const requestSourceKeyframe: () => boolean;
