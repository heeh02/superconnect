/**
 * MdnsAdvertiser — advertises the receiver on the LAN over mDNS/Bonjour (`_superconnect._tcp`) so a
 * Mac on the same Wi‑Fi auto-discovers this tablet. Driven by WirelessService: advertise ONLY after
 * the LAN socket is listening on the concrete Wi-Fi address, and remove it on toggle-off.
 * Part of the isolated services/wireless/ module.
 */
import mdns from '@ohos.net.mdns';
import hilog from '@ohos.hilog';
import { common } from '@kit.AbilityKit';

const SERVICE_TYPE: string = '_superconnect._tcp';

export class MdnsAdvertiser {
  private ctx: common.UIAbilityContext;
  // The service we INTEND to have registered (null = none). Updated synchronously by callers.
  private advertised: mdns.LocalServiceInfo | null = null;
  // The service actually registered with the system mDNS responder (null = none).
  private registered: mdns.LocalServiceInfo | null = null;
  // Serializes remove→add. Without this, a re-advertise fired addLocalService while the previous
  // async removeLocalService was still in flight: the add could fail (service already exists) or the
  // late remove could unregister the FRESH registration — silently leaving nothing advertised, which
  // is exactly what made the tablet vanish from the Mac after a network switch.
  private chain: Promise<void> = Promise.resolve();

  constructor(ctx: common.UIAbilityContext) { this.ctx = ctx; }

  /** Publish the service (serialized remove-then-add, so re-advertise is clean and order-safe).
   *  `peerId` is published as a TXT attribute `pid` so the Mac can collapse the SAME tablet seen at
   *  two LAN IPs / over BLE vs mDNS into one card (the BLE advert carries the same identity's first
   *  8 bytes). UUID is ASCII, so charCodeAt gives the UTF-8 bytes directly. */
  advertise(serviceName: string, port: number, peerId: string): void {
    const pidBytes: number[] = [];
    for (let i = 0; i < peerId.length; i++) { pidBytes.push(peerId.charCodeAt(i) & 0xff); }
    const info: mdns.LocalServiceInfo = {
      serviceType: SERVICE_TYPE,
      serviceName: serviceName,
      port: port,
      serviceAttribute: [{ key: 'pid', value: pidBytes }],
    };
    this.advertised = info;
    this.chain = this.chain
      .then((): Promise<void> => this.removeRegistered())
      .then((): Promise<void> => {
        if (this.advertised !== info) { return Promise.resolve(); }   // superseded meanwhile
        return mdns.addLocalService(this.ctx, info).then((): void => {
          this.registered = info;
          hilog.info(0x0, 'SCDIAG', 'mDNS advertised %{public}s :%{public}d', serviceName, port);
        }).catch((e: Object): void => {
          hilog.warn(0x0, 'SCDIAG', 'mDNS advertise failed %{public}s', JSON.stringify(e));
        });
      });
  }

  /** Stop advertising (serialized after any in-flight advertise). Safe to call when not advertising. */
  unadvertise(): void {
    this.advertised = null;
    this.chain = this.chain.then((): Promise<void> => this.removeRegistered());
  }

  /** Remove the live registration with BOUNDED RETRY on failure. The Stage-0a code nulled
   *  `registered` BEFORE the system call: if the remove failed, the zombie registration stayed
   *  alive in the system responder while we forgot it — the following addLocalService then
   *  collided ("already exists") with nothing left to clean, and the tablet silently vanished
   *  from the Mac's discovery. Keep tracking the service until the remove actually succeeds
   *  (or the retries are exhausted, in which case the NEXT advertise/unadvertise tries again). */
  private removeRegistered(): Promise<void> {
    const prev: mdns.LocalServiceInfo | null = this.registered;
    if (prev === null) { return Promise.resolve(); }
    return this.removeWithRetry(prev);
  }

  private async removeWithRetry(prev: mdns.LocalServiceInfo): Promise<void> {
    const delays: number[] = [400, 800, 1200];
    for (let attempt: number = 0; attempt <= delays.length; attempt++) {
      try {
        await mdns.removeLocalService(this.ctx, prev);
        if (this.registered === prev) { this.registered = null; }
        hilog.info(0x0, 'SCDIAG', 'mDNS removed');
        return;
      } catch (e) {
        if (attempt >= delays.length) {
          hilog.warn(0x0, 'SCDIAG', 'mDNS remove failed permanently (kept tracked for next cycle) %{public}s', JSON.stringify(e));
          return;
        }
        hilog.warn(0x0, 'SCDIAG', 'mDNS remove failed (retry %{public}d) %{public}s', attempt + 1, JSON.stringify(e));
        await new Promise<void>((resolve: () => void): void => { setTimeout(resolve, delays[attempt]); });
      }
    }
  }
}
