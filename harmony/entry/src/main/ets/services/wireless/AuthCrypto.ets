/** Platform-only SC-AUTH helpers. Deterministic authentication is owned by Rust auth_v1. */
import cryptoFramework from '@ohos.security.cryptoFramework';
import util from '@ohos.util';
import sc from 'libsuperconnect.so';

/** Platform scalar plus the Rust-derived public key for one enrollment attempt. */
export interface EphemeralKeyPair {
  scalar32: Uint8Array;   // 32-byte big-endian private scalar
  pubX963_65: Uint8Array; // x9.63 uncompressed public key (0x04‖X‖Y, 65 bytes)
}

export class AuthCrypto {
  private static readonly b64: util.Base64Helper = new util.Base64Helper();

  // ── wire codec helpers (base64) ───────────────────────────────────────────
  /** Base64-encode bytes (standard alphabet, padded) — the on-wire representation of all blobs. */
  static toBase64(bytes: Uint8Array): string { return AuthCrypto.b64.encodeToStringSync(bytes); }

  /** Base64-decode (throws on malformed input). */
  static fromBase64(s: string): Uint8Array { return AuthCrypto.b64.decodeSync(s); }

  /** Base64-decode, returning null instead of throwing on malformed input (for untrusted wire fields). */
  static tryFromBase64(s: string): Uint8Array | null {
    try { return AuthCrypto.b64.decodeSync(s); } catch (e) { return null; }
  }

  // ── Keygen / CSPRNG ────────────────────────────────────────────────────────
  /** Platform CSPRNG scalar candidate validated by Rust without an immutable BigInt secret copy. */
  static async newEphemeralPrivateScalar(): Promise<Uint8Array> {
    for (let attempt: number = 0; attempt < 16; attempt++) {
      const scalar: Uint8Array = AuthCrypto.randomBytes(32);
      let publicKey: Uint8Array | null = null;
      try {
        const candidatePublicKey: Uint8Array = sc.coreAuthPublicKey(scalar);
        publicKey = candidatePublicKey;
        if (candidatePublicKey.length === 65) { return scalar; }
      } catch (error) {
      } finally {
        publicKey?.fill(0);
      }
      scalar.fill(0);
    }
    throw new Error('platform failed to generate a valid P-256 scalar');
  }

  /** `n` cryptographically-random bytes (cryptoFramework Random is a CSPRNG). */
  static randomBytes(n: number): Uint8Array {
    let bytes: Uint8Array | null = null;
    try {
      if (!Number.isInteger(n) || n <= 0) throw new Error('invalid secure random length');
      const rand: cryptoFramework.Random = cryptoFramework.createRandom();
      bytes = rand.generateRandomSync(n).data;
      if (bytes.length !== n) throw new Error('unexpected secure random length');
      return bytes;
    } catch (error) {
      bytes?.fill(0);
      throw new Error('secure random unavailable');
    }
  }
  /** A fresh 32-byte per-pair secret. */
  static newSecret(): Uint8Array { return AuthCrypto.randomBytes(32); }

}
