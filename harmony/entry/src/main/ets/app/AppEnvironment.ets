import { ConnectionManager } from '../services/ConnectionManager';
import { ReceiverConnection } from '../services/connection/role/ReceiverConnection';
import { WirelessService } from '../services/wireless/WirelessService';
import { initStablePeerId } from '../services/DeviceIdentity';
import {
  HARMONY_PRODUCT_MARKER,
  optionalMediaAuxiliaryFactory,
  privateUdpVideoVersion,
  sessionCapabilityAuthorization,
  sessionCapabilityIntentProfile,
} from 'entry/ets/product/ProductComposition';
import { common } from '@kit.AbilityKit';
import { SourceConnectionOwner } from '../services/connection/role/SourceConnectionOwner';
import { SourceBackgroundTaskOwner } from '../services/SourceBackgroundTaskOwner';

export interface SourceStatusSnapshot {
  state: string;
  detail: string;
}

// AppEnvironment is the receiver composition root. Any future outbound implementation must provide a
// real capture/encode/client-transport driver; it must not be represented by an always-failing
// production stub or silently selected through this receiver-only graph.
export class AppEnvironment {
  static current: AppEnvironment | null = null;
  readonly manager: ConnectionManager;
  readonly wireless: WirelessService;
  readonly source: SourceConnectionOwner;
  sourceState: string = 'idle';
  sourceDetail: string = '';
  sourceAddress: string = '';
  sourcePort: string = '8888';
  onSourceChanged: ((state: string, detail: string) => void) | null = null;

  constructor(port: number, ctx: common.UIAbilityContext) {
    console.info(`[Superconnect] composition=${HARMONY_PRODUCT_MARKER}`);
    initStablePeerId(ctx);   // load-or-mint the persisted cross-transport peer id once, at startup
    this.wireless = new WirelessService(ctx);
    const background = new SourceBackgroundTaskOwner(ctx, (): void => {
      this.source.stop().catch((): void => {});
    });
    this.source = new SourceConnectionOwner(this.wireless, {
      status: (state: string, detail: string): void => {
        this.sourceState = state; this.sourceDetail = detail;
        this.onSourceChanged?.(state, detail);
      },
      log: (message: string): void => { this.manager.onLog?.(message); },
    }, background);
    AppEnvironment.current = this;
    // The receiver always owns the fixed USB listener, consults the TOFU gate for LAN clients,
    // reports LAN listen-success so WirelessService can advertise over mDNS, and reports client-gone
    // so a stale pairing prompt for a vanished peer is cleared.
    const receiver: ReceiverConnection = new ReceiverConnection(
      port,
      this.wireless,   // SC-AUTH-v1 trust gate (WirelessService implements AuthGate)
      (address: string, listenPort: number): void => {
        if (listenPort > 0) {
          this.wireless.onLanListening(address, listenPort);
        } else {
          this.wireless.onLanStopped();
        }
      },
      (ownerId: number): void => this.wireless.cancelPairing(ownerId),
      optionalMediaAuxiliaryFactory(),
      privateUdpVideoVersion(),
      sessionCapabilityAuthorization(),
      sessionCapabilityIntentProfile(),
    );
    this.manager = new ConnectionManager(receiver);
    // Toggling or roaming updates only the LAN listener; wired USB remains live.
    this.wireless.setLanEndpoint((address: string): void => { receiver.setLanEndpoint(address); });
  }

  async dispose(): Promise<void> {
    if (AppEnvironment.current === this) { AppEnvironment.current = null; }
    await this.source.stop();
    await this.manager.stop();
    this.wireless.dispose();
  }
}
