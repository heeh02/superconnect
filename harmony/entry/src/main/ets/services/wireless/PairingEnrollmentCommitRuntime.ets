import hilog from '@ohos.hilog';
import { AuthCrypto } from './AuthCrypto';
import { PairingEnrollmentCommitOwner } from './PairingEnrollmentCommitOwner';
import type { EnrollmentCommitToken } from './PairingEnrollmentCommitOwner';
import { PairingStore } from './PairingStore';
import { SecretStore } from './SecretStore';
import { mintAndPersistSecret } from './PairingSecretLifecycle';
import type { SecretPersistResult } from './PairingSecretLifecycle';

/** Executes one write-ahead enrollment commit without owning prompt or transport state. */
export class PairingEnrollmentCommitRuntime {
  private pairing: PairingStore;
  private owner: PairingEnrollmentCommitOwner;

  constructor(pairing: PairingStore, owner: PairingEnrollmentCommitOwner) {
    this.pairing = pairing;
    this.owner = owner;
  }

  start(commit: EnrollmentCommitToken): void {
    this.run(commit).catch((error: Object): void => {
      hilog.warn(0x0, 'SCDIAG', 'enrollment commit failed closed %{public}s', JSON.stringify(error));
      if (this.owner.cancelCommit(commit)) { this.rollbackPersistedCredential(commit); }
    });
  }

  private async run(commit: EnrollmentCommitToken): Promise<void> {
    try { await this.pairing.rememberCleanupRequired(commit.peerId, commit.deviceName); }
    catch (error) {
      this.owner.persistFailed(commit);
      hilog.warn(0x0, 'SCDIAG', 'pairing pending record failed');
      return;
    }
    if (!this.owner.shouldAcceptPersisted(commit)) {
      await this.cleanupPendingEnrollment(commit);
      return;
    }
    const result: SecretPersistResult = await mintAndPersistSecret(
      (): Uint8Array => AuthCrypto.newSecret(), commit.peerId,
      (secret: Uint8Array, peerId: string): Promise<void> => SecretStore.store(secret, peerId));
    if (!result.persisted) {
      hilog.warn(0x0, 'SCDIAG', 'secret store failed on approve %{public}s',
        JSON.stringify(result.error));
      this.owner.cancelCommit(commit);
      await this.cleanupPendingEnrollment(commit);
      return;
    }
    if (this.owner.shouldAcceptPersisted(commit)) {
      try { await this.pairing.trust(commit.peerId, commit.deviceName); }
      catch (error) {
        this.owner.cancelCommit(commit);
        await this.rollbackPersistedCredential(commit);
        return;
      }
      if (this.owner.acceptPersisted(commit)) { return; }
    }
    if (this.owner.shouldRollbackPersisted(commit)) {
      await this.rollbackPersistedCredential(commit);
    }
  }

  private async cleanupPendingEnrollment(commit: EnrollmentCommitToken): Promise<void> {
    if (!this.owner.beginRollback(commit)) { return; }
    try {
      await this.pairing.forget(commit.peerId);
      this.owner.rollbackSucceeded(commit);
    } catch (error) {
      this.owner.rollbackFailed(commit);
      hilog.warn(0x0, 'SCDIAG', 'pairing pending cleanup required');
    }
  }

  private async rollbackPersistedCredential(commit: EnrollmentCommitToken): Promise<void> {
    if (!this.owner.beginRollback(commit)) { return; }
    try {
      await SecretStore.remove(commit.peerId);
      await this.pairing.forget(commit.peerId);
      this.owner.rollbackSucceeded(commit);
    } catch (error) {
      if (!this.owner.rollbackFailed(commit)) { return; }
      try { await this.pairing.rememberCleanupRequired(commit.peerId, commit.deviceName); }
      catch (markerError) { hilog.warn(0x0, 'SCDIAG', 'cleanup marker persistence failed'); }
      hilog.warn(0x0, 'SCDIAG', 'canceled enrollment cleanup required %{public}s',
        JSON.stringify(error));
    }
  }
}
