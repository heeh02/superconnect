export type PairingRevocationEffect = () => Promise<boolean>;

/** Coalesces same-peer removal and exposes a revision fence for decisions awaiting secure I/O. */
export class PairingRevocationOwner {
  private active: Map<string, Promise<boolean>> = new Map<string, Promise<boolean>>();
  private revisionValue: number = 0;

  isBusy(): boolean { return this.active.size > 0; }
  revision(): number { return this.revisionValue; }

  run(peerId: string, effect: PairingRevocationEffect): Promise<boolean> {
    const existing: Promise<boolean> | undefined = this.active.get(peerId);
    if (existing !== undefined) { return existing; }
    this.bumpRevision();
    let started: Promise<boolean>;
    try { started = effect(); }
    catch (error) { started = Promise.reject(error as Object); }
    let owned: Promise<boolean>;
    owned = started.then((result: boolean): boolean => {
      this.finish(peerId, owned);
      return result;
    }).catch((error: Object): Promise<boolean> => {
      this.finish(peerId, owned);
      return Promise.reject(error);
    });
    this.active.set(peerId, owned);
    return owned;
  }

  private finish(peerId: string, owned: Promise<boolean>): void {
    if (this.active.get(peerId) !== owned) { return; }
    this.active.delete(peerId);
    this.bumpRevision();
  }

  private bumpRevision(): void {
    if (this.revisionValue >= Number.MAX_SAFE_INTEGER) {
      throw new Error('pairing revocation revision exhausted');
    }
    this.revisionValue += 1;
  }
}
