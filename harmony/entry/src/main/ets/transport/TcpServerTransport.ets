/** Public receiver transport facade; socket, listener, and admission ownership live in atomic modules. */
import socket from '@ohos.net.socket';
import { AuthGate } from '../session/Session';
import type { ClientReleaseEvent } from '../services/connection/ClientReleaseLifecycle';
import { ListenerRoute } from '../services/connection/ListenerLifecycleContract';
import { TcpClientSocketOwner } from './TcpClientSocketOwner';
import {
  ListenerBindFailure, ListenerBindSuccess, ListenerOrigin, TcpServerListenerOwner,
} from './TcpServerListenerOwner';
import type { ReceiverPresentationFact } from '../presentation/ReceiverPresentationTypes';
import type { RecoveryAnchorIdentity } from '../services/connection/RecoveryAnchorTransaction';
import type { ProductCapabilityProfileV2 } from '../session/CapabilityIntentProfileV2WireCodec';
import type { OpenedRecord } from '../session/CoreSecureConnectionContract';

export enum ServerStatus {
  Listening,
  Connected,
  ListenFailed,
}

export class TcpServerTransport {
  private clients: TcpClientSocketOwner;
  private listeners: TcpServerListenerOwner;
  onListenerBound: ((result: ListenerBindSuccess) => void) | null = null;
  onListenerBindFailed: ((result: ListenerBindFailure) => void) | null = null;
  onClientReleased: ((event: ClientReleaseEvent) => void) | null = null;
  onClientAddress: ((address: string) => void) | null = null;

  constructor(log: (message: string) => void,
              onStatus: (status: ServerStatus) => void,
              onVideo: ((payload: Uint8Array, isKeyframe: boolean) => void) | null = null,
              onVideoConfig: ((width: number, height: number, codec: string, hdr: string,
                               lowLatency: boolean, refreshRate: number) => void) | null = null,
              onVideoEpoch: ((epoch: number, firstFrameSeq: number) => void) | null = null,
              onRecoveryAnchor: ((identity: RecoveryAnchorIdentity) => void) | null = null,
              authGate: AuthGate | null = null,
              sessionCapabilities: number = 0,
              sessionCapabilityIntentProfile: ProductCapabilityProfileV2 | null = null,
              onPresentation: ((fact: ReceiverPresentationFact) => void) | null = null) {
    this.clients = new TcpClientSocketOwner(
      log,
      (): void => { onStatus(ServerStatus.Connected); },
      onVideo,
      onVideoConfig,
      onVideoEpoch,
      onRecoveryAnchor,
      authGate,
      sessionCapabilities,
      sessionCapabilityIntentProfile,
      (event: ClientReleaseEvent): void => {
        if (this.onClientReleased !== null) { this.onClientReleased(event); }
      },
      (address: string): void => {
        if (this.onClientAddress !== null) { this.onClientAddress(address); }
      },
      (fact: ReceiverPresentationFact): void => { onPresentation?.(fact); },
    );
    this.listeners = new TcpServerListenerOwner(
      log,
      (client: socket.TCPSocketConnection, origin: ListenerOrigin): void => {
        this.clients.accept(client, origin);
      },
      (origin: ListenerOrigin | null): void => { this.clients.closeOwners(origin); },
      (result: ListenerBindSuccess): void => {
        if (this.onListenerBound !== null) { this.onListenerBound(result); }
      },
      (result: ListenerBindFailure): void => {
        if (this.onListenerBindFailed !== null) { this.onListenerBindFailed(result); }
      },
    );
  }

  canReturnInput(): boolean { return this.clients.canReturnInput(); }
  sendFrame(bytes: Uint8Array): void { this.clients.sendFrame(bytes); }

  /** The product's compiled optional-media capability. */
  setUdpVideoCapability(version: number, port: number): void {
    this.clients.setUdpVideoCapability(version, port);
  }

  /** Send canonical CONTROL bytes without a platform JSON re-encode. */
  sendControlBytes(payload: Uint8Array): void { this.clients.sendControlBytes(payload); }

  trySendControlBytes(payload: Uint8Array): boolean {
    return this.clients.trySendControlBytes(payload);
  }

  openActiveVideoRecord(record: Uint8Array): OpenedRecord | null {
    return this.clients.openActiveVideoRecord(record);
  }

  /** Close only the active session so its next hello can renegotiate auxiliary-channel metadata. */
  disconnectActiveForRenegotiation(): void { this.clients.disconnectActiveForRenegotiation(); }

  hasActiveOwner(): boolean { return this.clients.hasActiveOwner(); }

  activeOwnerId(): number { return this.clients.activeOwnerId(); }

  startListener(route: ListenerRoute, attemptId: number, endpointGeneration: number,
                address: string, preferredPort: number, portAttempts: number): Promise<void> {
    return this.listeners.start(
      route, attemptId, endpointGeneration, address, preferredPort, portAttempts,
    );
  }

  stopListener(route: ListenerRoute, attemptId: number): Promise<void> {
    return this.listeners.stop(route, attemptId);
  }

  async stop(): Promise<void> {
    const listenersStopped: Promise<void> = this.listeners.stopAll();
    this.clients.dispose();
    await listenersStopped;
  }
}
