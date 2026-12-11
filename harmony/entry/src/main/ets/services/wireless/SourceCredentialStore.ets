import { PairingStore } from './PairingStore';
import { SecretStore } from './SecretStore';

/** Source-side pairing credential seam; it never consults the receiver wireless-enable policy. */
export class SourceCredentialStore {
  private readonly pairing: PairingStore;

  constructor(pairing: PairingStore) { this.pairing = pairing; }

  async existing(peerId: string): Promise<Uint8Array | null> {
    if (!this.validPeer(peerId) || !this.pairing.available() ||
        !this.pairing.isTrusted(peerId) || this.pairing.cleanupRequired(peerId)) return null;
    const secret: Uint8Array | null = await SecretStore.secret(peerId);
    if (secret === null || secret.length === 32) return secret;
    secret.fill(0);
    return null;
  }

  async persist(peerId: string, deviceName: string, candidate: Uint8Array): Promise<boolean> {
    if (!this.validPeer(peerId) || deviceName.length === 0 || deviceName.length > 128 ||
        candidate.length !== 32 || !this.pairing.available()) return false;
    let stored: boolean = false;
    try {
      await SecretStore.store(candidate, peerId);
      stored = true;
      await this.pairing.trust(peerId, deviceName);
      return true;
    } catch (error) {
      if (stored) {
        try { await SecretStore.remove(peerId); }
        catch (cleanupError) {
          try { await this.pairing.rememberCleanupRequired(peerId, deviceName); }
          catch (markerError) {}
        }
      }
      return false;
    }
  }

  private validPeer(peerId: string): boolean {
    return peerId.length > 0 && peerId.length <= 128 && !/[\u0000-\u001f\u007f]/.test(peerId);
  }
}
