import { ConnectionEngine } from '../ConnectionEngine';
import { ConnectionStatus } from '../../../models/ConnectionStatus';
import { StreamInfo } from '../../../models/StreamInfo';
import { TcpServerTransport, ServerStatus } from '../../../transport/TcpServerTransport';
import { AuthGate } from '../../../session/Session';
import {
  OptionalMediaAuxiliary,
  OptionalMediaAuxiliaryFactory,
  OptionalMediaAuxiliaryHooks,
} from '../OptionalMediaAuxiliary';
import type { ClientReleaseAction, ClientReleaseEvent } from '../ClientReleaseLifecycle';
import { ClientReleaseActionKind, ClientReleaseLifecycle } from '../ClientReleaseLifecycle';
import { ReceiverListenerRuntime } from '../ReceiverListenerRuntime';
import type { ReceiverListenerHooks } from '../ReceiverListenerRuntime';
import { VideoSubmissionPath } from '../VideoSubmissionPolicy';
import { ReceiverMediaRuntime, ReceiverMediaRuntimeHooks } from './ReceiverMediaRuntime';
import type { RecoveryAnchorIdentity } from '../RecoveryAnchorTransaction';
import { encodeInputReset, encodeKeyframeRequest, encodeRecoveryControl,
  RecoveryAnchorWireKind } from '../RecoveryAnchorTransaction';
import type { ReceiverProgressSnapshot } from '../ReceiverProgress';
import type { ReceiverPresentationFact } from '../../../presentation/ReceiverPresentationTypes';
import {
  PresentationFactKind,
  PresentationReason,
  presentationFact,
} from '../../../presentation/ReceiverPresentationTypes';
import type { InputSender } from '../../../input/Sender';
import {
  ReceiverInputOwnershipDriver,
  ReceiverInputOwnershipHooks,
} from '../../../input/ReceiverInputOwnershipDriver';
import { CoreInputOwnershipState } from '../../../input/CoreInputOwnershipContract';
import type { ProductCapabilityProfileV2 } from '../../../session/CapabilityIntentProfileV2WireCodec';
import {
  encodeControlAuxAnchorAccepted,
  encodeControlUdpAux,
  ControlEnvelopeKind,
} from '../../../session/ControlEnvelopeRuntime';

// ReceiverConnection — the tablet's REAL role: receive a screen stream and display it
// (VIDEO → native decoder; video_config → codec/HDR/size), while the Rust-owned input driver
// admits local input and executes forwarding effects over this role's transport. This is the
// sole shipping Harmony ConnectionEngine and is selected directly by AppEnvironment.
export class ReceiverConnection implements ConnectionEngine {
  private port: number;
  // Both wired and LAN peers must authenticate before the receiver can become ready.
  private authGate: AuthGate | null;
  // Fired when the socket starts listening — WirelessService advertises over mDNS when on LAN.
  private onListeningFn: ((address: string, port: number) => void) | null;
  // Fired with a disconnecting client's clientId — WirelessService clears its stale pairing prompt.
  private onClientGoneFn: ((ownerId: number) => void) | null;
  private transport: TcpServerTransport | null = null;
  // The private UDP path is an optional auxiliary channel. Its controller owns adapter generations,
  // startup timeout, worker/fallback replacement, source retention, and advertised-port changes.
  private auxiliaryFactory: OptionalMediaAuxiliaryFactory | null;
  private privateUdpVersion: number;
  private sessionCapabilities: number;
  private sessionCapabilityIntentProfile: ProductCapabilityProfileV2 | null;
  private udpController: OptionalMediaAuxiliary | null = null;
  private udpExpectedSource: string = '';
  private mediaRuntime: ReceiverMediaRuntime;
  private inputOwnership: ReceiverInputOwnershipDriver;
  private clientReleaseLifecycle: ClientReleaseLifecycle = new ClientReleaseLifecycle();
  private listenerRuntime: ReceiverListenerRuntime | null = null;
  private latestLanAddress: string = '';
  // UDP starvation watchdog (FrameIdentityV1 auto-fallback): armed only while video_config says the
  // Mac INTENDS UDP P-frames (lowLatency=true). If no complete UDP frame arrives for two consecutive
  // seconds — even on an idle desktop, heartbeat resends should flow ~1.25/s — the path is dead and
  // we ask the Mac (once) to downgrade this session to TCP.
  private udpWatchTimer: number = -1;
  private udpFrameCount: number = 0;
  private udpWatchLastCount: number = 0;
  private udpWatchMisses: number = 0;
  onStatus?: (s: ConnectionStatus) => void;
  onStreamInfo?: (info: StreamInfo) => void;
  onLog?: (msg: string) => void;
  onLowLatency?: (on: boolean) => void;   // low-latency mode (video_config.lowLatency) → UI local-ink overlay
  onPresentation?: (fact: ReceiverPresentationFact) => void;
  onReceiverProgress?: (snapshot: ReceiverProgressSnapshot) => void;

  constructor(port: number,
              authGate: AuthGate | null = null,
              onListeningFn: ((address: string, port: number) => void) | null = null,
              onClientGoneFn: ((ownerId: number) => void) | null = null,
              auxiliaryFactory: OptionalMediaAuxiliaryFactory | null = null,
              privateUdpVersion: number = 0,
              sessionCapabilities: number = 0,
              sessionCapabilityIntentProfile: ProductCapabilityProfileV2 | null = null) {
    this.port = port;
    this.authGate = authGate;
    this.onListeningFn = onListeningFn;
    this.onClientGoneFn = onClientGoneFn;
    this.auxiliaryFactory = auxiliaryFactory;
    this.privateUdpVersion = auxiliaryFactory === null ? 0 : privateUdpVersion;
    this.sessionCapabilities = sessionCapabilities;
    this.sessionCapabilityIntentProfile = sessionCapabilityIntentProfile;
    this.inputOwnership = new ReceiverInputOwnershipDriver(
      (bytes: Uint8Array): void => { this.transport?.sendFrame(bytes); },
      {
        sendReset: (reason: string): boolean => {
          const payload: Uint8Array | null = encodeInputReset(reason);
          return payload !== null && (this.transport?.trySendControlBytes(payload) ?? false);
        },
        ownershipChanged: (state: CoreInputOwnershipState): void => {
          this.publishInputOwnership(state);
        },
        fatal: (reason: number): void => {
          this.onLog?.('Rust input ownership fatal reason=' + reason);
          this.onStatus?.(ConnectionStatus.Failed);
        },
        log: (message: string): void => { this.onLog?.(message); },
      } as ReceiverInputOwnershipHooks,
    );
    this.mediaRuntime = new ReceiverMediaRuntime(new ReceiverMediaRuntimeHooks(
      (reason: string): void => {
        const payload: Uint8Array | null = encodeKeyframeRequest(reason);
        if (payload !== null) { this.transport?.sendControlBytes(payload); }
      },
      (): void => {
        const payload: Uint8Array | null = encodeKeyframeRequest('config_rearm');
        if (payload !== null) { this.transport?.sendControlBytes(payload); }
      },
      (epochHi: number, epochLo: number, sourceFrameId: number): void => {
        const payload: Uint8Array | null = encodeControlAuxAnchorAccepted(
          epochHi, epochLo, sourceFrameId);
        if (payload !== null) this.transport?.sendControlBytes(payload);
      },
      (identity: RecoveryAnchorIdentity): void => {
        const payload: Uint8Array | null = encodeRecoveryControl(
          RecoveryAnchorWireKind.Accepted, identity);
        if (payload !== null) { this.transport?.sendControlBytes(payload); }
      },
      (identity: RecoveryAnchorIdentity): void => {
        const payload: Uint8Array | null = encodeRecoveryControl(
          RecoveryAnchorWireKind.Output, identity);
        if (payload !== null) { this.transport?.sendControlBytes(payload); }
      },
      (): void => { this.udpController?.notifyAnchorAccepted(); },
      (): void => { this.udpFrameCount += 1; },
      (report: Uint8Array): void => { this.transport?.sendControlBytes(report); },
      (snapshot: ReceiverProgressSnapshot): void => { this.onReceiverProgress?.(snapshot); },
      (): void => { this.onStatus?.(ConnectionStatus.Streaming); },
      (width: number, height: number, codec: string, hdr: string): void => {
        this.onStreamInfo?.({ width: width, height: height, codec: codec, hdr: hdr });
      },
      (enabled: boolean): void => { this.onLowLatency?.(enabled); },
      (kind: PresentationFactKind, reason: PresentationReason, first: number, second: number): void => {
        this.publishMediaFact(kind, reason, first, second);
      },
      (message: string): void => { this.onLog?.(message); },
    ));
  }

  start(): void {
    if (this.transport !== null) { return; }
    if (!this.mediaRuntime.isProgressAvailable()) {
      this.onLog?.('Rust receiver progress ABI unavailable; receiver failed closed');
      this.onStatus?.(ConnectionStatus.Failed);
      return;
    }
    if (!this.inputOwnership.isAvailable()) {
      this.onLog?.('Rust input ownership ABI unavailable; receiver failed closed');
      this.onStatus?.(ConnectionStatus.Failed);
      return;
    }
    const transport: TcpServerTransport = new TcpServerTransport(
      (msg: string): void => { this.onLog?.(msg); },
      (s: ServerStatus): void => { this.handleServerStatus(s); },
      // VIDEO channel → native decoder (renders onto the XComponent surface). In the Standard hybrid path the
      // Mac sends KEYFRAMES over this reliable TCP channel (P-frames go over UDP) — feed them to the same
      // decoder and clear the UDP loss latch, since the decoder just re-anchored on a clean IDR.
      (payload: Uint8Array, isKeyframe: boolean): void => {
        this.mediaRuntime.pushVideo(payload, isKeyframe, VideoSubmissionPath.Tcp);
      },
      // video_config → set codec + HDR mode + resolution on native, which starts decode.
      (width: number, height: number, codec: string, hdr: string, lowLatency: boolean,
       refreshRate: number): void => {
        const authorizedLowLatency: boolean = this.mediaRuntime.configure(
          width, height, codec, hdr, lowLatency, refreshRate,
          this.auxiliaryFactory !== null,
          this.udpController !== null,
        );
        // The UDP starvation watchdog tracks the Mac's INTENT: only a lowLatency=true config means
        // P-frames are expected over UDP.
        this.setUdpWatch(authorizedLowLatency);
      },
      // video_epoch arrives immediately before the matching TCP IDR. Block UDP now; the keyframe
      // callback above activates this epoch only after sc.pushVideo has accepted the IDR.
      (epoch: number, firstFrameSeq: number): void => {
        this.udpController?.prepareEpoch(epoch, firstFrameSeq);
      },
      (identity: RecoveryAnchorIdentity): void => {
        this.mediaRuntime.prepareRecoveryAnchor(identity);
      },
      this.authGate,
      this.sessionCapabilities,
      this.sessionCapabilityIntentProfile,
      (fact: ReceiverPresentationFact): void => { this.onPresentation?.(fact); },
    );
    this.transport = transport;
    transport.onClientReleased = (event: ClientReleaseEvent): void => {
      this.handleClientReleased(event);
    };
    transport.onClientAddress = (addr: string): void => {
      // Remote-address discovery may resolve after the first video frame; it is routing metadata, not
      // a media-generation boundary. Only typed ActiveReleased may reset the stream epoch.
      this.udpExpectedSource = addr;
      this.udpController?.setExpectedSource(addr);
    };
    const listeners: ReceiverListenerRuntime = new ReceiverListenerRuntime(
      transport,
      {
        onServerStatus: (status: ServerStatus): void => { this.handleServerStatus(status); },
        onWirelessListening: (address: string, port: number): void => {
          this.stopUdpReceiver();
          this.startUdpReceiver(address);
          this.onListeningFn?.(address, port);
        },
        onWirelessStopped: (): void => {
          this.stopUdpReceiver();
          this.onListeningFn?.('', 0);
        },
        onLog: (message: string): void => { this.onLog?.(message); },
        onPresentation: (fact: ReceiverPresentationFact): void => { this.onPresentation?.(fact); },
      } as ReceiverListenerHooks,
      this.port,
    );
    if (!listeners.isAvailable()) {
      this.transport = null;
      listeners.dispose();
      transport.stop().catch((e: Object): void => {});
      this.onLog?.('Rust listener lifecycle ABI unavailable; receiver failed closed');
      this.onPresentation?.(presentationFact(PresentationFactKind.ListenerFailed, 0,
        PresentationReason.ListenerBindFailed));
      this.onStatus?.(ConnectionStatus.Failed);
      return;
    }
    this.listenerRuntime = listeners;
    this.mediaRuntime.start();
    try {
      listeners.start(this.latestLanAddress);
    } catch (e) {
      this.listenerRuntime = null;
      listeners.dispose();
      this.mediaRuntime.stop();
      this.transport = null;
      transport.stop().catch((closeError: Object): void => {});
      this.onLog?.('listener runtime startup failed ' + JSON.stringify(e));
      this.onPresentation?.(presentationFact(PresentationFactKind.ListenerFailed, 0,
        PresentationReason.ListenerBindFailed));
      this.onStatus?.(ConnectionStatus.Failed);
      return;
    }
    this.mediaRuntime.startProgressReporting();
  }

  private handleClientReleased(event: ClientReleaseEvent): void {
    const actions: ClientReleaseAction[] = this.clientReleaseLifecycle.apply(event);
    for (const action of actions) {
      if (action.kind === ClientReleaseActionKind.CancelPairing) {
        // WirelessService must dismiss the exact owner's prompt for BOTH pending and active disposal.
        this.onClientGoneFn?.(action.ownerId);
      } else if (action.kind === ClientReleaseActionKind.ResetMedia) {
        // ActiveReleased is the only path allowed to invalidate the live media generation. Rebuild the
        // native codec on the next video_config so no pending/in-flight AU from the old session survives.
        this.setUdpWatch(false);
        this.inputOwnership.connectionLost();
        this.mediaRuntime.releaseActiveSession();
      } else if (action.kind === ClientReleaseActionKind.PublishListening) {
        this.onStatus?.(ConnectionStatus.Listening);
      }
    }
  }

  private handleServerStatus(status: ServerStatus): void {
    if (status === ServerStatus.Connected) {
      if (!this.mediaRuntime.beginSession()) {
        this.onLog?.('Rust receiver progress owner rejected active session');
        this.onStatus?.(ConnectionStatus.Failed);
        return;
      }
      this.inputOwnership.transportConnected();
    }
    this.onStatus?.(this.mapServerStatus(status));
  }

  /** Arm/disarm the UDP starvation watchdog to match the Mac's declared routing (video_config). */
  private setUdpWatch(expectUdp: boolean): void {
    if (this.udpWatchTimer >= 0) {
      clearInterval(this.udpWatchTimer);
      this.udpWatchTimer = -1;
    }
    this.udpWatchMisses = 0;
    this.udpWatchLastCount = this.udpFrameCount;
    if (!expectUdp) { return; }
    this.udpWatchTimer = setInterval((): void => {
      if (this.udpFrameCount !== this.udpWatchLastCount) {
        this.udpWatchLastCount = this.udpFrameCount;
        this.udpWatchMisses = 0;
        return;
      }
      this.udpWatchMisses += 1;
      if (this.udpWatchMisses < 2) { return; }
      // Two full seconds without a single complete UDP frame while the Mac believes UDP is live —
      // heartbeats alone should deliver ~1.25 frames/s. Tell the Mac once; it re-announces
      // video_config(ll=false) on downgrade, which disarms this watchdog via setUdpWatch.
      clearInterval(this.udpWatchTimer);
      this.udpWatchTimer = -1;
      this.onLog?.('UDP starved ≥2s in low-latency mode → udp_unavailable');
      this.mediaRuntime.beginReliableTransportFallback();
      const unavailable: Uint8Array | null = encodeControlUdpAux(
        ControlEnvelopeKind.UdpUnavailable, 0);
      if (unavailable !== null) this.transport?.sendControlBytes(unavailable);
    }, 1000);
  }

  /**
   * Start the Standard low-latency UDP video receiver — PURELY ADDITIVE: it runs alongside the
   * TCP listener and never blocks or delays it (isolation), so a UDP bind failure/slowness can't touch
   * the proven TCP path. Feeds the SAME decoder (sc.pushVideo); on loss, asks the Mac for an IDR over
   * TCP CONTROL. The bound port is pushed to the transport so each hello_ack advertises it; if a client
   * connects before the (local, fast) bind resolves, that first session just uses TCP and the next
   * reconnect picks up UDP. The Mac only sends UDP when negotiated, enabled, and connected wirelessly.
  */
  private startUdpReceiver(bindAddress: string): void {
    const factory: OptionalMediaAuxiliaryFactory | null = this.auxiliaryFactory;
    if (factory === null) {
      this.transport?.setUdpVideoCapability(0, 0);
      return;
    }
    const hooks: OptionalMediaAuxiliaryHooks = new OptionalMediaAuxiliaryHooks(
      (frame: Uint8Array, isKeyframe: boolean): void => {
        const opened = this.transport?.openActiveVideoRecord(frame) ?? null;
        if (opened === null) {
          this.onLog?.('drop unauthenticated UDP video record');
          const request: Uint8Array | null = encodeKeyframeRequest('udp_auth');
          if (request !== null) { this.transport?.sendControlBytes(request); }
          return;
        }
        this.mediaRuntime.pushVideo(
          opened.payload, (opened.flags & 0x01) !== 0, VideoSubmissionPath.Udp);
      },
      (): void => {
        const request: Uint8Array | null = encodeKeyframeRequest('udp_gap');
        if (request !== null) { this.transport?.sendControlBytes(request); }
      },
      // UDP viability probe (FrameIdentityV1): the Mac proves the path before routing P-frames over
      // UDP. Echo the token over reliable TCP — the ack, not the datagram's arrival, is what counts.
      (token: number): void => {
        this.onLog?.('UDP probe received → ack token=' + token);
        const ack: Uint8Array | null = encodeControlUdpAux(ControlEnvelopeKind.UdpProbeAck, token);
        if (ack !== null) this.transport?.sendControlBytes(ack);
      },
      (port: number): void => {
        this.transport?.setUdpVideoCapability(this.privateUdpVersion, port);
      },
      (): void => { this.transport?.disconnectActiveForRenegotiation(); },
      (message: string): void => { this.onLog?.(message); },
    );
    const controller: OptionalMediaAuxiliary = factory.create(hooks);
    this.udpController = controller;
    controller.setExpectedSource(this.udpExpectedSource);
    controller.start(bindAddress);
  }

  async stop(): Promise<void> {
    const t: TcpServerTransport | null = this.transport;
    const listeners: ReceiverListenerRuntime | null = this.listenerRuntime;
    this.listenerRuntime = null;
    this.inputOwnership.setCaptureEnabled(false, 'application_exit');
    this.inputOwnership.connectionLost();
    this.setUdpWatch(false);
    this.mediaRuntime.stop();
    listeners?.dispose();
    this.stopUdpReceiver();
    this.transport = null;
    if (t !== null) {
      try { await t.stop(); }
      catch (e) { this.onLog?.('transport close ' + JSON.stringify(e)); }
    }
  }

  /** Apply the current Wi-Fi endpoint without restarting the fixed USB listener. */
  setLanEndpoint(address: string): void {
    this.latestLanAddress = address;
    try {
      this.listenerRuntime?.observeWirelessEndpoint(address);
    } catch (e) {
      this.onLog?.('listener endpoint update failed ' + JSON.stringify(e));
      this.onPresentation?.(presentationFact(PresentationFactKind.ListenerFailed, 0,
        PresentationReason.ListenerBindFailed));
      this.onStatus?.(ConnectionStatus.Failed);
    }
  }

  private stopUdpReceiver(): void {
    const controller: OptionalMediaAuxiliary | null = this.udpController;
    this.udpController = null;
    this.udpExpectedSource = '';
    controller?.setExpectedSource('');
    controller?.stop();
    if (controller === null) {
      this.transport?.setUdpVideoCapability(0, 0);
    }
  }

  inputSender(): InputSender { return this.inputOwnership; }

  canReturnInput(): boolean {
    return this.inputOwnership.isAvailable() && this.transport?.canReturnInput() === true;
  }

  setInputCaptureEnabled(enabled: boolean, reason: string): boolean {
    const capture: boolean = enabled && this.canReturnInput();
    this.inputOwnership.setCaptureEnabled(capture, reason);
    return capture;
  }

  // Map the transport's TYPED lifecycle status to the UI ConnectionStatus. A typed switch (not the
  // old substring match on free-form strings) means a transport-internal event can never silently
  // mis-map into the UI's display/input gating — the coupling that disabled keyboard+touch when a
  // surplus client was rejected. Streaming is emitted directly (on the first video frame), not here.
  private mapServerStatus(s: ServerStatus): ConnectionStatus {
    switch (s) {
      case ServerStatus.Connected:    return ConnectionStatus.Connected;
      case ServerStatus.ListenFailed: return ConnectionStatus.Failed;
      case ServerStatus.Listening:    return ConnectionStatus.Listening;
      default:                        return ConnectionStatus.Idle;
    }
  }

  private publishMediaFact(kind: PresentationFactKind, reason: PresentationReason,
                           first: number, second: number): void {
    const generation: number = this.transport?.activeOwnerId() ?? -1;
    if (generation > 0) {
      this.onPresentation?.(presentationFact(kind, generation, reason, first, second));
    }
  }

  private publishInputOwnership(state: CoreInputOwnershipState): void {
    const generation: number = this.transport?.activeOwnerId() ?? -1;
    if (generation <= 0) { return; }
    this.onPresentation?.(presentationFact(
      state === CoreInputOwnershipState.Remote
        ? PresentationFactKind.InputRemote : PresentationFactKind.InputLocal,
      generation,
    ));
  }
}
