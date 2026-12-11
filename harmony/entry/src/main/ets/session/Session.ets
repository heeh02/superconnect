/** Tablet-side CONTROL session; owns frozen wire ordering and authenticated media admission. */
import { Channel, encodeFrame } from '../protocol/FrameCodec';
import {
  normalizeOptionalMediaCapability,
  OptionalMediaCapability,
} from '../services/connection/OptionalMediaAuxiliary';
import { AuthWireKind, decodeAuthWire } from './AuthWireRuntime';
import type { AuthWireMessage } from './AuthWireRuntime';
import { SessionHandshakeDriver } from './SessionHandshakeDriver';
import {
  CoreSessionFatalReason, CoreSessionMediaRole, CoreSessionSide,
} from './CoreSessionContract';
import type { CoreSecureInboundFrame, OpenedRecord } from './CoreSecureConnectionContract';
import type {
  AuthGate, HelloAckCaps, LogFn, SendCompletionFn, SendFn, SendMediaFn,
} from './SessionWireContract';
import { SessionOutboundRuntime } from './SessionOutboundRuntime';
import type { KeyframeRequestReason, RecoveryAnchorIdentity } from '../services/connection/RecoveryAnchorTransaction';
import type { ProductCapabilityProfileV2 } from './CapabilityIntentProfileV2WireCodec';
import { decodeVideoConfig } from './VideoConfigWireRuntime';
import type { CanonicalVideoConfig } from './VideoConfigWireRuntime';
import {
  decodeSessionControl, encodeSessionControl, SessionControlKind,
  SESSION_CONTROL_T1,
} from './SessionControlWire';
import {
  decodeSessionHello, SessionHelloKind,
} from './SessionHelloWireRuntime';
import type { SessionHelloMessage } from './SessionHelloWireRuntime';
import { SourceSessionWireEffects } from './SourceSessionWireEffects';
import {
  sendSourceHello as sendSourceHelloPayload,
  sendSourceHelloCompleted as sendSourceHelloWithCompletion,
} from './SourceSessionHelloSender';
import {
  createSourceSessionMediaSenderHooks,
  sendSourceRecoveryAnchorAndVideo,
  sendSourceVideoConfig,
  sendSourceVideo,
} from './SourceSessionMediaSender';
import type { SourceSessionMediaSenderHooks } from './SourceSessionMediaSender';
import { handleSessionRecoveryControl } from './SessionRecoveryControlRouter';
import { SessionDisplayCapabilities } from './SessionDisplayCapabilities';
import { encodeReceiverHelloAck } from './ReceiverHelloAckWire';
import { sessionHelloControl } from './SessionHelloControlAdapter';
import {
  encodeControlError,
  encodeSessionFatalError,
  hasControlField,
  ControlEnvelopeKind,
} from './ControlEnvelopeRuntime';
import type { ControlEnvelopeEvent } from './ControlEnvelopeRuntime';
import { ControlEnvelopeField } from './ControlEnvelopeKinds.generated';
import { ControlEnvelopeErrorReason } from './ControlEnvelopeKinds.generated';

export { AuthVerdict } from './SessionWireContract';
export type { AuthDecision, AuthGate } from './SessionWireContract';
export class Session {
  private readonly side: CoreSessionSide;
  private readonly mediaRole: CoreSessionMediaRole;
  private outbound: SessionOutboundRuntime;
  private disposed: boolean = false;
  private log: LogFn;
  private handshake: SessionHandshakeDriver;
  private readonly sourceMedia: SourceSessionMediaSenderHooks;
  // Bound UDP video port advertised in hello_ack; zero keeps the reliable TCP path.
  private udpVideoPort: number = 0;
  private udpVideoVersion: number = 0;
  setClientLocalhost(v: boolean): void { this.handshake.setClientLocalhost(v); }
  /** The transport's per-connection clientId — used to cancel this session's pairing prompt. */
  setOwnerId(id: number): void { this.handshake.setOwnerId(id); }

  /** Product-authorized role/projection/transport facts; the Rust reducer owns selection. */
  setCapabilityAuthorization(bits: number): void { this.handshake.setCapabilityAuthorization(bits); }

  /** Product-composition six-axis upper bound; never projected from v1 capability bits. */
  setCapabilityIntentProductProfile(profile: ProductCapabilityProfileV2): void {
    this.handshake.setCapabilityIntentProductProfile(profile);
  }

  /** The connected peer's v2 identity ('' until hello / for a v1 peer). Read by the transport so a
   *  re-connect from the SAME authenticated peer can evict the stale half-open session it replaces. */
  remotePeerId(): string { return this.handshake.remotePeerId(); }
  peerMediaRecoveryVersion(): number { return this.handshake.peerMediaRecoveryVersion(); }

  /** Install the SC-AUTH-v1 trust gate (the transport does this per connection when wireless is on). */
  setAuthGate(gate: AuthGate): void {
    this.handshake.setAuthGate(gate);
  }

  setUdpVideoCapability(version: number, port: number): void {
    const capability: OptionalMediaCapability = normalizeOptionalMediaCapability(version, port);
    this.udpVideoVersion = capability.version;
    this.udpVideoPort = capability.port;
    this.handshake.setUdpVideoCapability(capability.version, capability.port);
  }

  /** Atomically claim the receiver slot after authentication. false means another peer won the race. */
  onAuthenticationReady: (() => boolean) | null = null;
  /** The gate returned Enroll and its user prompt is now active; replace the ordinary auth deadline. */
  onPairingPromptStarted: (() => void) | null = null;
  /** ScSession armed its authoritative handshake timer; cancel the admission safety duplicate. */
  onHandshakeTimerArmed: (() => void) | null = null;
  /** Ask the transport to send session_busy and close after the framed error drains. */
  onAdmissionRejected: (() => void) | null = null;
  /** Rust ScSession emitted NotifyReady; the media pipeline may now be built exactly once. */
  onSessionReady: (() => void) | null = null;
  /** Rust ScSession owns close ordering; the socket remains a platform effect. */
  onCloseRequested: (() => void) | null = null;
  /** VIDEO-channel payloads (Annex-B H.264 access units) + keyframe flag. */
  onVideo: ((payload: Uint8Array, isKeyframe: boolean) => void) | null = null;

  /** Negotiated video_config; refreshRate zero means unknown. */
  onVideoConfig: ((width: number, height: number, codec: string, hdr: string, lowLatency: boolean,
                   refreshRate: number) => void) | null = null;

  /** GOP epoch announced immediately before its reliable TCP keyframe. */
  onVideoEpoch: ((epoch: number, firstFrameSeq: number) => void) | null = null;
  /** Reliable transaction that must match the following TCP keyframe's v2 metadata exactly. */
  onRecoveryAnchor: ((identity: RecoveryAnchorIdentity) => void) | null = null;
  /** Source-only media recovery feedback from a receiver. */
  onKeyframeRequested: ((reason: KeyframeRequestReason) => void) | null = null;
  onRecoveryAnchorAccepted: ((identity: RecoveryAnchorIdentity) => void) | null = null;
  onRecoveryAnchorOutput: ((identity: RecoveryAnchorIdentity) => void) | null = null;

  private readonly displayCaps: SessionDisplayCapabilities;
  // TCP callbacks may coalesce handshake, activation and capability records in
  // one read. Keep socket ingress serial until Core's one-frame barrier clears.
  private ingressSerial: Promise<void> = Promise.resolve();
  private ingressBusy: boolean = false;
  private ingressPending: number = 0;
  private ingressBuffers: Set<Uint8Array> = new Set<Uint8Array>();
  constructor(send: SendFn, sendCompleted: SendCompletionFn, log: LogFn,
              side: CoreSessionSide = CoreSessionSide.Responder,
              mediaRole: CoreSessionMediaRole = CoreSessionMediaRole.Receiver,
              sendMedia?: SendMediaFn) {
    this.side = side;
    this.mediaRole = mediaRole;
    this.outbound = new SessionOutboundRuntime(
      send, sendCompleted,
      (channel: number, flags: number, payload: Uint8Array): Uint8Array =>
        this.framePayload(channel, flags, payload),
      sendMedia,
    );
    this.log = log;
    this.handshake = new SessionHandshakeDriver(log, {
      sendHello: (publicKey: Uint8Array): void => { this.sendSourceHello(publicKey); },
      sendHelloCompleted: (publicKey: Uint8Array): Promise<void> =>
        this.sendSourceHelloCompleted(publicKey),
      sendControlBytesCompleted: (payload: Uint8Array): Promise<void> =>
        this.outbound.sendCompletedFrame(Channel.CONTROL, 0, payload),
      sendControlError: (reason: ControlEnvelopeErrorReason): void => {
        const payload: Uint8Array | null = encodeControlError(reason);
        if (payload !== null) this.sendControlBytes(payload);
        else this.handshake.transportFailed();
      },
      sendSessionFatalError: (reason: CoreSessionFatalReason): void => {
        const payload: Uint8Array | null = encodeSessionFatalError(reason);
        if (payload !== null) this.sendControlBytes(payload);
      },
      sendControlBytes: (payload: Uint8Array): void => { this.sendControlBytes(payload); },
      submitFinalControlBytes: (
        payload: Uint8Array, generation: number, operation: number,
      ): Promise<void> => this.submitFinalControlBytes(payload, generation, operation),
      submitFinalHelloAck: (
        generation: number, operation: number,
      ): Promise<void> => this.submitFinalHelloAck(generation, operation),
      releaseFinalAckOutbound: (): void => this.outbound.releaseAfterCommitCapabilities(),
      sendHelloAck: (nonce: Uint8Array | null, enrollment: boolean,
                     publicKey: Uint8Array | null): void => {
        this.sendHelloAck(nonce, enrollment, publicKey);
      },
      claimAdmission: (): boolean => this.onAuthenticationReady === null || this.onAuthenticationReady(),
      pairingPromptStarted: (): void => {
        if (this.onPairingPromptStarted !== null) { this.onPairingPromptStarted(); }
      },
      handshakeTimerArmed: (): void => {
        if (this.onHandshakeTimerArmed !== null) { this.onHandshakeTimerArmed(); }
      },
      admissionRejected: (): void => {
        if (this.onAdmissionRejected !== null) { this.onAdmissionRejected(); }
      },
      ready: (): void => {
        if (this.onSessionReady !== null) { this.onSessionReady(); }
      },
      closeTransport: (): void => {
        if (this.onCloseRequested !== null) { this.onCloseRequested(); }
      },
    }, side, mediaRole);
    this.sourceMedia = createSourceSessionMediaSenderHooks(
      (): boolean => this.isSourceReady(),
      (): number => this.handshake.ownerGeneration(),
      (fields: Uint32Array, payload: Uint8Array): Promise<Uint8Array> =>
        this.handshake.sealVideoFrame(fields, payload),
      (frame: Uint8Array, keyframe: boolean): Promise<void> =>
        this.outbound.sendSealed(frame, keyframe),
      (payload: Uint8Array): Promise<void> =>
        this.outbound.sendCompletedFrame(Channel.CONTROL, 0, payload),
      (): void => { this.handshake.transportFailed(); },
    );
    this.displayCaps = new SessionDisplayCapabilities(
      log, (payload: Uint8Array): void => { this.sendControlBytes(payload); },
      (): boolean => this.side === CoreSessionSide.Responder && this.handshake.isReady());
  }

  /** Remove the rotation listener — call on disconnect so the subscription doesn't dangle. */
  dispose(): void {
    this.disposed = true;
    this.displayCaps.dispose();
    for (const pending of this.ingressBuffers) { pending.fill(0); }
    this.ingressBuffers.clear();
    this.outbound.dispose();
    this.handshake.dispose();
  }
  /** Report a platform transport failure into the reducer; its effects own cleanup and close. */
  transportFailed(): void { this.handshake.transportFailed(); }

  isSourceReady(): boolean {
    return !this.disposed && this.side === CoreSessionSide.Initiator && this.handshake.isReady();
  }

  async sendVideoAccessUnit(payload: Uint8Array, keyframe: boolean, ptsUs: number,
                            sourceFrameID: number, accessUnitSeq: number,
                            streamEpoch: number): Promise<boolean> {
    return sendSourceVideo(this.sourceMedia, payload, keyframe, ptsUs,
      sourceFrameID, accessUnitSeq, streamEpoch);
  }

  async sendSourceVideoConfig(width: number, height: number, refreshRate: number): Promise<boolean> {
    return sendSourceVideoConfig(this.sourceMedia, width, height, refreshRate);
  }

  /** Queue the anchor and matching IDR back-to-back, then await both native writes. */
  async sendSourceRecoveryAnchorAndVideo(identity: RecoveryAnchorIdentity, payload: Uint8Array,
                                         keyframe: boolean, ptsUs: number,
                                         sourceFrameID: number, accessUnitSeq: number,
                                         streamEpoch: number): Promise<boolean> {
    return sendSourceRecoveryAnchorAndVideo(this.sourceMedia, identity, payload, keyframe,
      ptsUs, sourceFrameID, accessUnitSeq, streamEpoch);
  }

  /** Feed raw bytes from the socket. */
  onBytes(data: Uint8Array): void {
    const owned: Uint8Array = data.slice();
    data.fill(0);
    this.ingressBuffers.add(owned);
    // Set the fence before queueing so a concurrent UDP callback cannot enter
    // the same Core owner in the microtask gap before this read starts.
    this.ingressPending += 1;
    this.ingressBusy = true;
    this.ingressSerial = this.ingressSerial.then(async (): Promise<void> => {
      try { await this.processInbound(owned); }
      finally {
        owned.fill(0);
        this.ingressBuffers.delete(owned);
        this.ingressPending = Math.max(0, this.ingressPending - 1);
        if (this.ingressPending === 0) { this.ingressBusy = false; }
      }
    }).catch((error: Error): void => {
      owned.fill(0);
      this.log('secure inbound serial task failed: ' + JSON.stringify(error));
    });
  }

  private async processInbound(data: Uint8Array): Promise<void> {
    try {
      let frames: CoreSecureInboundFrame[] = this.handshake.pushBytes(data);
      data.fill(0);
      while (frames.length > 0) {
        if (frames.length !== 1) { throw new Error('secure ingress exposed multiple frames'); }
        await this.routeInbound(frames[0]);
        // Do not expose the next coalesced frame until the current CONTROL,
        // record activation or capability completion has crossed the driver.
        await this.handshake.waitForIdle();
        frames = this.handshake.advanceBuffered();
      }
    } catch (e) {
      this.log('secure connection rejected inbound bytes: ' + JSON.stringify(e));
    } finally {
      data.fill(0);
    }
  }

  private async routeInbound(frame: CoreSecureInboundFrame): Promise<void> {
    const flags: number = frame.flags;
    const payload: Uint8Array = frame.payload;
    try {
      if (frame.channel === Channel.CONTROL) {
        if (frame.control === null) {
          this.log('canonical CONTROL classification missing');
          await this.handshake.transportFailed();
          return;
        }
        await this.handleControl(payload, frame.control);
      } else if (frame.channel === Channel.VIDEO) {
        // VIDEO pre-auth gate (defense-in-depth): drop video before the `auth` proof verifies.
        if (!this.handshake.isReady()) { this.log('drop VIDEO frame pre-ready'); return; }
        const isKeyframe: boolean = (flags & 0x01) !== 0;
        if (this.onVideo !== null) { this.onVideo(payload, isKeyframe); }
      } else {
        this.log('ignoring channel ' + frame.channel + ' (Phase 0)');
      }
    } finally {
      if (frame.channel === Channel.CONTROL) payload.fill(0);
    }
  }

  sendControlBytes(payload: Uint8Array): void {
    if (!this.outbound.sendOrdinary(Channel.CONTROL, 0, payload)) this.handshake.transportFailed();
  }

  private submitFinalControlBytes(
    payload: Uint8Array, generation: number, operation: number,
  ): Promise<void> {
    return this.outbound.submitFinal(Channel.CONTROL, 0, payload, generation, operation);
  }

  sendPreparedFrame(bytes: Uint8Array): boolean {
    const accepted: boolean | undefined = this.outbound.sendPrepared(bytes);
    if (accepted === false) { this.handshake.transportFailed(); }
    return accepted === true;
  }

  openAuxiliaryVideoRecord(record: Uint8Array): OpenedRecord | null {
    if (!this.handshake.hasAuthenticatedRecords() || this.ingressBusy) { return null; }
    try {
      const frames: CoreSecureInboundFrame[] = this.handshake.pushBytes(
        encodeFrame(Channel.VIDEO, 0, record));
      if (frames.length !== 1 || frames[0].channel !== Channel.VIDEO ||
          frames[0].control !== null) {
        this.log('invalid auxiliary video record result');
        this.handshake.transportFailed();
        return null;
      }
      const output: OpenedRecord = { flags: frames[0].flags, payload: frames[0].payload };
      // UDP carries one already-authenticated media record. There are no typed
      // session effects to await, so clear the Core barrier before the next
      // datagram; a buffered TCP frame is an invariant violation and fails closed.
      const buffered: CoreSecureInboundFrame[] = this.handshake.advanceBuffered();
      if (buffered.length !== 0) {
        this.log('unexpected buffered frame during auxiliary video open');
        this.handshake.transportFailed();
        output.payload.fill(0);
        return null;
      }
      return output;
    } catch (e) { return null; }
  }

  private framePayload(channel: number, flags: number, payload: Uint8Array): Uint8Array {
    return this.handshake.sealFrame(channel, flags, payload);
  }

  private async handleControl(payload: Uint8Array, envelope: ControlEnvelopeEvent): Promise<void> {
    if (envelope.kind === ControlEnvelopeKind.Ping ||
        envelope.kind === ControlEnvelopeKind.Pong ||
        envelope.kind === ControlEnvelopeKind.Bye) {
      const control = decodeSessionControl(payload);
      if (control === null) { await this.handshake.transportFailed(); return; }
      if (control.kind === SessionControlKind.Ping) {
        const reply = encodeSessionControl({ kind: SessionControlKind.Pong,
          presence: control.presence | SESSION_CONTROL_T1, sequence: control.sequence,
          t0: control.t0, t1: Math.max(1, Date.now() * 1000), t2: 0 });
        if (reply === null) { await this.handshake.transportFailed(); return; }
        this.sendControlBytes(reply);
      } else if (control.kind === SessionControlKind.Bye) {
        this.log('peer said bye'); await this.handshake.requestClose();
      }
      return;
    }
    if (await handleSessionRecoveryControl(payload, envelope, {
      side: this.side,
      transportFailed: (): Promise<void> => this.handshake.transportFailed(),
      keyframeRequested: (reason: KeyframeRequestReason): void => {
        this.onKeyframeRequested?.(reason);
      },
      anchorAccepted: (identity: RecoveryAnchorIdentity): void => {
        this.onRecoveryAnchorAccepted?.(identity);
      },
      anchorOutput: (identity: RecoveryAnchorIdentity): void => {
        this.onRecoveryAnchorOutput?.(identity);
      },
    })) return;
    if (envelope.kind === ControlEnvelopeKind.RecoveryAnchor) {
      if (!hasControlField(envelope, ControlEnvelopeField.Generation) ||
          !hasControlField(envelope, ControlEnvelopeField.Operation) ||
          !hasControlField(envelope, ControlEnvelopeField.Value0) || envelope.value0Hi !== 0) {
        await this.handshake.transportFailed(); return;
      }
      const recovery: RecoveryAnchorIdentity = {
        generationHi: envelope.generationHi, generationLo: envelope.generationLo,
        recoveryIdHi: envelope.operationHi, recoveryIdLo: envelope.operationLo,
        sourceFrameId: envelope.value0Lo,
      };
      if (!this.handshake.isReady()) { this.log('ignore recovery_anchor pre-ready'); return; }
      if (this.onRecoveryAnchor === null) { this.log('ignore recovery_anchor without owner'); return; }
      this.onRecoveryAnchor(recovery);
      return;
    }
    if (envelope.kind === ControlEnvelopeKind.Auth ||
        envelope.kind === ControlEnvelopeKind.AuthAck ||
        envelope.kind === ControlEnvelopeKind.PairSecret) {
      const auth: AuthWireMessage | null = decodeAuthWire(payload);
      if (auth === null) { await this.handshake.transportFailed(); return; }
      if (this.side === CoreSessionSide.Responder && auth.kind === AuthWireKind.Auth) {
        await this.handshake.handleAuth(auth);
      } else if (this.side === CoreSessionSide.Initiator && auth.kind === AuthWireKind.AuthAck) {
        await this.handshake.handleAuthAck(auth);
      } else if (this.side === CoreSessionSide.Initiator && auth.kind === AuthWireKind.PairSecret) {
        await this.handshake.handlePairSecret(auth);
      } else { this.log('unexpected auth wire message for session side'); await this.handshake.transportFailed(); }
      return;
    }
    if (envelope.kind === ControlEnvelopeKind.Hello ||
        envelope.kind === ControlEnvelopeKind.HelloAck) {
      const hello: SessionHelloMessage | null = decodeSessionHello(payload);
      if (hello === null) { await this.handshake.transportFailed(); return; }
      if (this.side === CoreSessionSide.Responder && hello.kind === SessionHelloKind.Hello) {
        await this.handshake.handleHello(sessionHelloControl(hello));
      } else if (this.side === CoreSessionSide.Initiator && hello.kind === SessionHelloKind.HelloAck) {
        await this.handshake.handleHelloAck(sessionHelloControl(hello));
      } else { this.log('unexpected hello message for session side'); await this.handshake.transportFailed(); }
      return;
    }
    if (envelope.kind === ControlEnvelopeKind.VideoConfig) {
      const videoConfig: CanonicalVideoConfig | null = decodeVideoConfig(payload);
      if (videoConfig === null) { await this.handshake.transportFailed(); return; }
      if (!this.handshake.isReady()) { this.log('ignore video_config pre-ready'); return; }
      const refreshRate: number = videoConfig.refreshRate === 0
        ? this.displayCaps.refreshRateMax() : videoConfig.refreshRate;
      this.log('video_config ' + videoConfig.width + '×' + videoConfig.height +
        ' h264 hdr=off ll=' + videoConfig.lowLatency + ' fps=' + refreshRate);
      if (this.onVideoConfig !== null) this.onVideoConfig(
        videoConfig.width, videoConfig.height, 'h264', 'off', videoConfig.lowLatency, refreshRate);
      return;
    }
    switch (envelope.kind) {
      case ControlEnvelopeKind.Capability:
        await this.handshake.handleCapability(payload);
        break;
      case ControlEnvelopeKind.CapabilityIntentProfileV2:
        await this.handshake.handleCapabilityIntentProfile(payload);
        break;
      case ControlEnvelopeKind.CapabilityIntentV2:
        await this.handshake.handleCapabilityIntent(payload);
        break;
      case ControlEnvelopeKind.VideoEpoch:
        if (!this.handshake.isReady()) { this.log('ignore video_epoch pre-ready'); break; }
        if (hasControlField(envelope, ControlEnvelopeField.Generation) &&
            hasControlField(envelope, ControlEnvelopeField.Value0) &&
            envelope.generationHi === 0 && envelope.value0Hi === 0 && this.onVideoEpoch !== null) {
          this.onVideoEpoch(envelope.generationLo, envelope.value0Lo);
        } else {
          this.log('ignore malformed video_epoch');
        }
        break;
      default:
        this.log('unexpected typed CONTROL kind=' + envelope.kind);
        await this.handshake.transportFailed();
    }
  }

  /** Emit the frozen CONTROL hello_ack from platform capability data selected by Rust effects. */
  private sendHelloAck(nonce: Uint8Array | null, needsPairing: boolean,
                       tabletEphPub: Uint8Array | null): void {
    this.sendControlBytes(this.helloAckPayload(nonce, needsPairing, tabletEphPub));
  }

  private submitFinalHelloAck(generation: number, operation: number): Promise<void> {
    return this.submitFinalControlBytes(
      this.helloAckPayload(null, false, null), generation, operation);
  }

  private helloAckPayload(nonce: Uint8Array | null, needsPairing: boolean,
                          tabletEphPub: Uint8Array | null): Uint8Array {
    const caps: HelloAckCaps = this.displayCaps.current();
    this.displayCaps.markAdvertised(caps);
    return encodeReceiverHelloAck({
      caps: caps, udpVideoVersion: this.udpVideoVersion, udpVideoPort: this.udpVideoPort,
      peerUdpVideoVersion: this.handshake.peerUdpVideoVersion(),
      peerFrameMetaVersion: this.handshake.peerFrameMetaVersion(),
      challenge: nonce, needsPairing: needsPairing, enrollmentKey: tabletEphPub,
    });
  }

  private sendSourceHello(publicKey: Uint8Array): void {
    if (this.side !== CoreSessionSide.Initiator) { throw new Error('source hello on responder session'); }
    sendSourceHelloPayload(this.displayCaps.current(), publicKey,
      (payload: Uint8Array): void => this.sendControlBytes(payload));
  }

  private async sendSourceHelloCompleted(publicKey: Uint8Array): Promise<void> {
    if (this.side !== CoreSessionSide.Initiator) { throw new Error('source hello on responder session'); }
    await sendSourceHelloWithCompletion(this.displayCaps.current(), publicKey,
      (payload: Uint8Array): Promise<void> =>
        this.outbound.sendCompletedFrame(Channel.CONTROL, 0, payload));
  }

}
