/** Owns accepted client sockets, their Session adapters, and the single active send slot. */
import socket from '@ohos.net.socket';
import { Session, AuthGate } from '../session/Session';
import { Channel, encodeFrame } from '../protocol/FrameCodec';
import type { ClientReleaseEvent } from '../services/connection/ClientReleaseLifecycle';
import { ClientReleaseKind } from '../services/connection/ClientReleaseLifecycle';
import { exactArrayBuffer } from './ExactByteView';
import { AdmissionAcceptance, TcpAdmissionAdapter } from './TcpAdmissionAdapter';
import { ListenerOrigin } from './TcpServerListenerOwner';
import type { ReceiverPresentationFact } from '../presentation/ReceiverPresentationTypes';
import { PresentationFactKind, presentationFact } from '../presentation/ReceiverPresentationTypes';
import type { RecoveryAnchorIdentity } from '../services/connection/RecoveryAnchorTransaction';
import type { ProductCapabilityProfileV2 } from '../session/CapabilityIntentProfileV2WireCodec';
import type { OpenedRecord } from '../session/CoreSecureConnectionContract';
import { encodeControlError } from '../session/ControlEnvelopeRuntime';
import { ControlEnvelopeErrorReason } from '../session/ControlEnvelopeKinds.generated';
import { OrderedSocketWriter } from './OrderedSocketWriter';

export class TcpClientSocketOwner {
  private log: (message: string) => void;
  private onConnected: () => void;
  private onVideo: ((payload: Uint8Array, isKeyframe: boolean) => void) | null;
  private onVideoConfig: ((width: number, height: number, codec: string, hdr: string,
                           lowLatency: boolean, refreshRate: number) => void) | null;
  private onVideoEpoch: ((epoch: number, firstFrameSeq: number) => void) | null;
  private onRecoveryAnchor: ((identity: RecoveryAnchorIdentity) => void) | null;
  private authGate: AuthGate | null;
  private notifyClientReleased: (event: ClientReleaseEvent) => void;
  private notifyClientAddress: (address: string) => void;
  private currentSession: Session | null = null;
  private currentOwnerId: number = -1;
  private readyOwnerId: number = -1;
  // Presentation follows one candidate until an authenticated owner wins. Extra pending clients
  // never replace the visible active/preparing session merely because their socket was accepted.
  private presentationOwnerId: number = -1;
  private nextOwnerId: number = 0;
  private clients: Map<number, socket.TCPSocketConnection> = new Map<number, socket.TCPSocketConnection>();
  private sessions: Map<number, Session> = new Map<number, Session>();
  private writers: Map<number, OrderedSocketWriter> = new Map<number, OrderedSocketWriter>();
  private origins: Map<number, ListenerOrigin> = new Map<number, ListenerOrigin>();
  private clientAddresses: Map<number, string> = new Map<number, string>();
  private admission: TcpAdmissionAdapter;
  private udpVideoPort: number = 0;
  private udpVideoVersion: number = 0;
  private sessionCapabilities: number;
  private sessionCapabilityIntentProfile: ProductCapabilityProfileV2 | null;
  private notifyPresentation: (fact: ReceiverPresentationFact) => void;

  constructor(log: (message: string) => void,
              onConnected: () => void,
              onVideo: ((payload: Uint8Array, isKeyframe: boolean) => void) | null,
              onVideoConfig: ((width: number, height: number, codec: string, hdr: string,
                               lowLatency: boolean, refreshRate: number) => void) | null,
              onVideoEpoch: ((epoch: number, firstFrameSeq: number) => void) | null,
              onRecoveryAnchor: ((identity: RecoveryAnchorIdentity) => void) | null,
              authGate: AuthGate | null,
              sessionCapabilities: number,
              sessionCapabilityIntentProfile: ProductCapabilityProfileV2 | null,
              notifyClientReleased: (event: ClientReleaseEvent) => void,
              notifyClientAddress: (address: string) => void,
              notifyPresentation: (fact: ReceiverPresentationFact) => void) {
    this.log = log;
    this.onConnected = onConnected;
    this.onVideo = onVideo;
    this.onVideoConfig = onVideoConfig;
    this.onVideoEpoch = onVideoEpoch;
    this.onRecoveryAnchor = onRecoveryAnchor;
    this.authGate = authGate;
    this.sessionCapabilities = sessionCapabilities;
    this.sessionCapabilityIntentProfile = sessionCapabilityIntentProfile;
    this.notifyClientReleased = notifyClientReleased;
    this.notifyClientAddress = notifyClientAddress;
    this.notifyPresentation = notifyPresentation;
    this.admission = new TcpAdmissionAdapter(
      log,
      (ownerId: number, shouldClose: boolean, releases: ClientReleaseEvent[]): void => {
        this.onAdmissionTimedOut(ownerId, shouldClose, releases);
      },
      (ownerId: number): void => { this.onWatchdogTimedOut(ownerId); },
    );
  }

  hasActiveOwner(): boolean { return this.currentOwnerId >= 0; }

  activeOwnerId(): number { return this.currentOwnerId; }

  canReturnInput(): boolean {
    return this.currentOwnerId > 0 && this.readyOwnerId === this.currentOwnerId &&
      this.currentSession?.canReturnInput() === true;
  }

  sendFrame(bytes: Uint8Array): void {
    if (this.currentOwnerId <= 0 || this.currentOwnerId !== this.readyOwnerId) { return; }
    if (this.currentSession !== null && !this.currentSession.sendPreparedFrame(bytes)) {
      this.log('refused prepared input frame');
    }
  }

  setUdpVideoCapability(version: number, port: number): void {
    this.udpVideoVersion = Math.max(0, version);
    this.udpVideoPort = port;
    this.sessions.forEach((session: Session): void => {
      session.setUdpVideoCapability(this.udpVideoVersion, this.udpVideoPort);
    });
  }

  sendControlBytes(payload: Uint8Array): void {
    this.trySendControlBytes(payload);
  }

  trySendControlBytes(payload: Uint8Array): boolean {
    if (this.currentSession === null) { return false; }
    try { this.currentSession.sendControlBytes(payload); return true; }
    catch (e) { this.log('sendControlBytes failed ' + JSON.stringify(e)); return false; }
  }

  openActiveVideoRecord(record: Uint8Array): OpenedRecord | null {
    return this.currentSession?.openAuxiliaryVideoRecord(record) ?? null;
  }

  disconnectActiveForRenegotiation(): void {
    const ownerId: number = this.currentOwnerId;
    if (ownerId < 0) { return; }
    const client: socket.TCPSocketConnection | undefined = this.clients.get(ownerId);
    this.releaseOwner(ownerId);
    if (client !== undefined) {
      client.close().catch((e: Object): void => {
        this.log('renegotiation close failed ' + JSON.stringify(e));
      });
    }
  }

  accept(client: socket.TCPSocketConnection, origin: ListenerOrigin): void {
    const ownerId: number = ++this.nextOwnerId;
    const acceptance: AdmissionAcceptance = this.admission.accept(ownerId);
    if (acceptance.rejected) { this.rejectBusy(client); }
    if (!acceptance.pending) {
      if (!acceptance.rejected) { this.rejectBusy(client); }
      return;
    }

    this.clients.set(ownerId, client);
    this.origins.set(ownerId, origin);
    this.admission.touch(ownerId);
    if (this.currentOwnerId < 0 && this.presentationOwnerId < 0) {
      this.presentationOwnerId = ownerId;
      this.notifyPresentation(presentationFact(PresentationFactKind.AdmissionAccepted, ownerId));
    }
    this.log('client connected owner=' + ownerId +
      (origin === ListenerOrigin.Wired ? ' (wired)' : ' (LAN)') + ' pending authentication');
    const writer: OrderedSocketWriter = new OrderedSocketWriter((bytes: Uint8Array): Promise<void> => {
      const options: socket.TCPSendOptions = { data: exactArrayBuffer(bytes) };
      return client.send(options).then((): void => {});
    });
    this.writers.set(ownerId, writer);
    const sendCompleted = (bytes: Uint8Array): Promise<void> => writer.submit(bytes);
    const sendFn = (bytes: Uint8Array): void => {
      sendCompleted(bytes).catch((e: Object): void =>
        this.log('send error: ' + JSON.stringify(e)));
    };
    const session: Session = new Session(sendFn, sendCompleted, this.log);
    this.sessions.set(ownerId, session);
    this.configureSession(ownerId, client, origin, session);
  }

  closeOwners(origin: ListenerOrigin | null): void {
    const ownerIds: number[] = [];
    this.origins.forEach((ownerOrigin: ListenerOrigin, ownerId: number): void => {
      if (origin === null || ownerOrigin === origin) { ownerIds.push(ownerId); }
    });
    for (const ownerId of ownerIds) {
      const client: socket.TCPSocketConnection | undefined = this.clients.get(ownerId);
      this.releaseOwner(ownerId);
      if (client !== undefined) {
        client.close().catch((e: Object): void => this.log('client close ' + JSON.stringify(e)));
      }
    }
  }

  dispose(): void {
    this.writers.forEach((writer: OrderedSocketWriter): void => { writer.close(); });
    this.closeOwners(null);
    this.admission.dispose();
  }

  private configureSession(ownerId: number,
                           client: socket.TCPSocketConnection,
                           origin: ListenerOrigin,
                           session: Session): void {
    session.onVideo = (payload: Uint8Array, isKeyframe: boolean): void => {
      if (ownerId === this.currentOwnerId && this.onVideo !== null) {
        this.onVideo(payload, isKeyframe);
      }
    };
    session.onVideoConfig = (width: number, height: number, codec: string, hdr: string,
                             lowLatency: boolean, refreshRate: number): void => {
      if (ownerId === this.currentOwnerId && this.onVideoConfig !== null) {
        this.onVideoConfig(width, height, codec, hdr, lowLatency, refreshRate);
      }
    };
    session.onVideoEpoch = (epoch: number, firstFrameSeq: number): void => {
      if (ownerId === this.currentOwnerId && this.onVideoEpoch !== null) {
        this.onVideoEpoch(epoch, firstFrameSeq);
      }
    };
    session.onRecoveryAnchor = (identity: RecoveryAnchorIdentity): void => {
      if (ownerId === this.currentOwnerId && this.onRecoveryAnchor !== null) {
        this.onRecoveryAnchor(identity);
      }
    };
    session.setCapabilityAuthorization(this.sessionCapabilities);
    if (this.sessionCapabilityIntentProfile !== null) {
      session.setCapabilityIntentProductProfile(this.sessionCapabilityIntentProfile);
    }
    session.setOwnerId(ownerId);
    session.setUdpVideoCapability(this.udpVideoVersion, this.udpVideoPort);
    if (this.authGate !== null) { session.setAuthGate(this.authGate); }
    session.setClientLocalhost(origin === ListenerOrigin.Wired);
    this.clientAddresses.set(ownerId, origin === ListenerOrigin.Wired ? '127.0.0.1' : '');
    if (origin === ListenerOrigin.Lan) {
      client.getRemoteAddress().then((remote: socket.NetAddress): void => {
        this.clientAddresses.set(ownerId, remote.address);
        if (ownerId === this.currentOwnerId) { this.notifyClientAddress(remote.address); }
      }).catch((e: Object): void => {
        this.log('getRemoteAddress failed ' + JSON.stringify(e));
      });
    }
    session.onPairingPromptStarted = (): void => {
      this.notifyPresentation(presentationFact(PresentationFactKind.AdmissionAwaitingApproval, ownerId));
      this.admission.pairingPromptStarted(ownerId);
    };
    session.onHandshakeTimerArmed = (): void => { this.admission.handshakeTimerArmed(ownerId); };
    session.onAuthenticationReady = (): boolean => {
      const claimed: boolean = this.claim(ownerId, session);
      if (claimed) {
        if (this.presentationOwnerId !== ownerId) {
          this.presentationOwnerId = ownerId;
          this.notifyPresentation(presentationFact(PresentationFactKind.AdmissionAccepted, ownerId));
        }
        this.notifyPresentation(presentationFact(PresentationFactKind.AdmissionAuthenticated, ownerId));
      } else if (this.presentationOwnerId === ownerId) {
        this.notifyPresentation(presentationFact(PresentationFactKind.AdmissionRejected, ownerId));
      }
      return claimed;
    };
    session.onAdmissionRejected = (): void => {
      this.notifyPresentation(presentationFact(PresentationFactKind.AdmissionRejected, ownerId));
      this.rejectBusy(client, this.writers.get(ownerId));
    };
    session.onSessionReady = (): void => { this.markReady(ownerId); };
    session.onCloseRequested = (): void => {
      this.releaseOwner(ownerId);
      client.close().catch((e: Object): void => this.log('session close ' + JSON.stringify(e)));
    };
    client.on('message', (value: socket.SocketMessageInfo): void => {
      this.admission.touch(ownerId);
      session.onBytes(new Uint8Array(value.message));
    });
    client.on('error', (error: Object): void => {
      this.log('client error owner=' + ownerId + ' ' + JSON.stringify(error));
      session.transportFailed();
    });
    client.on('close', (): void => { this.releaseOwner(ownerId); });
  }

  private rejectBusy(client: socket.TCPSocketConnection,
                     existingWriter?: OrderedSocketWriter): void {
    const writer: OrderedSocketWriter = existingWriter ?? new OrderedSocketWriter(
      (bytes: Uint8Array): Promise<void> => {
        const options: socket.TCPSendOptions = { data: exactArrayBuffer(bytes) };
        return client.send(options).then((): void => {});
      });
    try {
      const payload: Uint8Array | null = encodeControlError(ControlEnvelopeErrorReason.SessionBusy);
      if (payload === null) {
        writer.close(); client.close().catch((e: Object): void => {}); return;
      }
      let frame: Uint8Array;
      try { frame = encodeFrame(Channel.CONTROL, 0, payload); }
      finally { payload.fill(0); }
      writer.submit(frame)
        .then((): void => {
          writer.close();
          client.close().catch((e: Object): void => this.log('busy close ' + JSON.stringify(e)));
        })
        .catch((e: Object): void => {
          writer.close();
          this.log('busy send ' + JSON.stringify(e));
          client.close().catch((closeError: Object): void => {});
        });
    } catch (e) {
      writer.close();
      this.log('rejectBusy failed ' + JSON.stringify(e));
      client.close().catch((closeError: Object): void => {});
    }
  }

  private claim(ownerId: number, session: Session): boolean {
    this.evictStaleSamePeer(ownerId);
    return this.admission.authenticate(
      ownerId,
      (): void => {
        this.currentOwnerId = ownerId;
        this.currentSession = session;
      },
      (event: ClientReleaseEvent): void => { this.disposeOwner(event); },
    );
  }

  private markReady(ownerId: number): void {
    if (ownerId !== this.currentOwnerId || ownerId === this.readyOwnerId) { return; }
    this.readyOwnerId = ownerId;
    this.notifyPresentation(presentationFact(PresentationFactKind.SessionReady, ownerId));
    this.onConnected();
    const address: string = this.clientAddresses.get(ownerId) ?? '';
    if (address !== '') { this.notifyClientAddress(address); }
  }

  private evictStaleSamePeer(ownerId: number): void {
    const activeId: number = this.admission.activeId();
    if (activeId < 0 || activeId === ownerId) { return; }
    const newcomer: Session | undefined = this.sessions.get(ownerId);
    const incumbent: Session | undefined = this.sessions.get(activeId);
    if (newcomer === undefined || incumbent === undefined) { return; }
    const newPeer: string = newcomer.remotePeerId();
    if (newPeer === '' || newPeer !== incumbent.remotePeerId()) { return; }
    this.log('same peer re-connected — evicting stale half-open session owner=' + activeId);
    const staleClient: socket.TCPSocketConnection | undefined = this.clients.get(activeId);
    this.releaseOwner(activeId);
    if (staleClient !== undefined) {
      staleClient.close().catch((e: Object): void => this.log('stale evict close ' + JSON.stringify(e)));
    }
  }

  private onAdmissionTimedOut(ownerId: number, shouldClose: boolean,
                              releases: ClientReleaseEvent[]): void {
    const client: socket.TCPSocketConnection | undefined = this.clients.get(ownerId);
    for (const release of releases) { this.disposeOwner(release); }
    if (shouldClose && client !== undefined) {
      client.close().catch((e: Object): void => this.log('auth timeout close ' + JSON.stringify(e)));
    }
  }

  private onWatchdogTimedOut(ownerId: number): void {
    const client: socket.TCPSocketConnection | undefined = this.clients.get(ownerId);
    this.releaseOwner(ownerId);
    if (client !== undefined) {
      client.close().catch((e: Object): void => this.log('watchdog close ' + JSON.stringify(e)));
    }
  }

  private releaseOwner(ownerId: number): void {
    if (!this.sessions.has(ownerId)) { return; }
    this.writers.get(ownerId)?.close();
    const releaseEvent: ClientReleaseEvent | null = this.admission.release(ownerId);
    if (releaseEvent !== null) {
      this.disposeOwner(releaseEvent);
      return;
    }
    this.log('client release ignored owner=' + ownerId + ' (no admission ownership)');
  }

  private disposeOwner(event: ClientReleaseEvent): void {
    const ownerId: number = event.ownerId;
    const session: Session | undefined = this.sessions.get(ownerId);
    if (session === undefined) { return; }
    this.writers.get(ownerId)?.close();
    this.writers.delete(ownerId);
    const activeReleased: boolean = event.kind === ClientReleaseKind.ActiveReleased;
    const presentationReleased: boolean = this.presentationOwnerId === ownerId;
    this.admission.cleanupOwner(ownerId);
    this.clients.delete(ownerId);
    this.sessions.delete(ownerId);
    this.origins.delete(ownerId);
    this.clientAddresses.delete(ownerId);
    if (activeReleased) {
      this.currentSession = null;
      this.currentOwnerId = -1;
      this.readyOwnerId = -1;
    }
    if (presentationReleased) { this.presentationOwnerId = -1; }
    this.notifyClientReleased(event);
    if (presentationReleased || activeReleased) {
      this.notifyPresentation(presentationFact(PresentationFactKind.SessionClosed, ownerId));
    }
    session.dispose();
    if (activeReleased) { this.notifyClientAddress(''); }
    this.log('client closed owner=' + ownerId + (activeReleased ? ' (active)' : ' (pending)'));
  }
}
