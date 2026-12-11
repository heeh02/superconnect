/**
 * PairingStore — durable, visible and revocable peer state for WIRELESS SC-AUTH. SecretStore owns
 * the cryptographic credential, but a secret is accepted only with a matching durable visible record;
 * pending/cleanup records fail closed and remain removable in the UI. Wired localhost clients never
 * reach this gate. Part of the isolated services/wireless/ module.
 */
import preferences from '@ohos.data.preferences';
import hilog from '@ohos.hilog';
import { common } from '@kit.AbilityKit';

export interface TrustedPeer {
  peerId: string;
  name: string;
  cleanupRequired?: boolean;
}
type PairingMutation = (peers: TrustedPeer[]) => TrustedPeer[];

const STORE: string = 'sc_pairing';
const KEY: string = 'trustedPeers';

export class PairingStore {
  private prefs: preferences.Preferences | null = null;
  private trusted: TrustedPeer[] = [];
  private mutationTail: Promise<void> = Promise.resolve();

  constructor(ctx: common.UIAbilityContext) {
    try {
      this.prefs = preferences.getPreferencesSync(ctx, { name: STORE });
      const json: string = this.prefs.getSync(KEY, '[]') as string;
      this.trusted = JSON.parse(json) as TrustedPeer[];
    } catch (e) {
      hilog.warn(0x0, 'SCDIAG', 'pairing load failed %{public}s', JSON.stringify(e));
      this.prefs = null;
      this.trusted = [];
    }
  }

  isTrusted(peerId: string): boolean {
    return peerId !== '' && this.trusted.some((p: TrustedPeer): boolean =>
      p.peerId === peerId && p.cleanupRequired !== true);
  }

  available(): boolean { return this.prefs !== null; }

  async trust(peerId: string, name: string): Promise<void> {
    if (peerId === '') { return; }
    await this.mutate((peers: TrustedPeer[]): TrustedPeer[] => {
      const existing: TrustedPeer | undefined = peers.find(
        (peer: TrustedPeer): boolean => peer.peerId === peerId);
      if (existing === undefined) {
        peers.push({ peerId: peerId, name: name, cleanupRequired: false });
      } else { existing.name = name; existing.cleanupRequired = false; }
      return peers;
    });
  }

  cleanupRequired(peerId: string): boolean {
    return this.trusted.some((peer: TrustedPeer): boolean =>
      peer.peerId === peerId && peer.cleanupRequired === true);
  }

  async rememberCleanupRequired(peerId: string, name: string): Promise<void> {
    if (peerId === '') { return; }
    await this.mutate((peers: TrustedPeer[]): TrustedPeer[] => {
      const existing: TrustedPeer | undefined = peers.find(
        (peer: TrustedPeer): boolean => peer.peerId === peerId);
      if (existing === undefined) {
        peers.push({ peerId: peerId, name: name, cleanupRequired: true });
      } else { existing.name = name; existing.cleanupRequired = true; }
      return peers;
    });
  }

  async forget(peerId: string): Promise<void> {
    await this.mutate((peers: TrustedPeer[]): TrustedPeer[] => peers.filter(
      (peer: TrustedPeer): boolean => peer.peerId !== peerId));
  }

  list(): TrustedPeer[] { return this.trusted.slice(); }

  private async mutate(mutation: PairingMutation): Promise<void> {
    const execute = async (): Promise<void> => {
      await this.replace(mutation(this.copyPeers(this.trusted)));
    };
    const pending: Promise<void> = this.mutationTail.then(execute, execute);
    this.mutationTail = pending.catch((error: Object): void => {});
    await pending;
  }

  private async replace(next: TrustedPeer[]): Promise<void> {
    const prefs: preferences.Preferences | null = this.prefs;
    if (prefs === null) { throw new Error('pairing preferences unavailable'); }
    const previous: TrustedPeer[] = this.trusted;
    this.trusted = next;
    try {
      prefs.putSync(KEY, JSON.stringify(next));
      await prefs.flush();
    } catch (e) {
      this.trusted = previous;
      try { prefs.putSync(KEY, JSON.stringify(previous)); } catch (restoreError) {}
      hilog.warn(0x0, 'SCDIAG', 'pairing save failed %{public}s', JSON.stringify(e));
      throw e as Error;
    }
  }

  private copyPeers(peers: TrustedPeer[]): TrustedPeer[] {
    return peers.map((peer: TrustedPeer): TrustedPeer => ({
      peerId: peer.peerId, name: peer.name, cleanupRequired: peer.cleanupRequired,
    }));
  }
}
