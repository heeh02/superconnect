export type SecretPersist = (secret: Uint8Array, peerId: string) => Promise<void>;
export type SecretMint = () => Uint8Array;
export type SecretRemove = (peerId: string) => Promise<void>;
export type SecretForget = (peerId: string) => Promise<void>;

export interface SecretPersistResult {
  persisted: boolean;
  error: Object | null;
}

/** Presence checks never retain the secure-store result returned only for policy selection. */
export function consumeExistingSecret(existing: Uint8Array | null): boolean {
  if (existing === null) { return false; }
  existing.fill(0);
  return true;
}

/** Mint and persist once, return one result, and always overwrite the sole owned secret buffer. */
export async function mintAndPersistSecret(
  mint: SecretMint,
  peerId: string,
  persist: SecretPersist,
): Promise<SecretPersistResult> {
  let secret: Uint8Array | null = null;
  try {
    secret = mint();
    if (secret.length !== 32) throw new Error('invalid pair secret length');
    await persist(secret, peerId);
    return { persisted: true, error: null };
  } catch (error) {
    return { persisted: false, error: error as Object };
  } finally {
    secret?.fill(0);
  }
}

/** Remove the cryptographic credential before hiding its visible revocation record. */
export async function removeSecretThenForget(
  peerId: string,
  remove: SecretRemove,
  forget: SecretForget,
  failed: (error: Object) => void,
): Promise<boolean> {
  try {
    await remove(peerId);
    await forget(peerId);
    return true;
  } catch (error) {
    try { failed(error as Object); } catch (callbackError) {}
    return false;
  }
}
