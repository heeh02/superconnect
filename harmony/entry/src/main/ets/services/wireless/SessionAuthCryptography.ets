import sc from 'libsuperconnect.so';

/** Directional SC-AUTH-v1 values. The Session never constructs an arbitrary context string. */
export interface AuthProofDirection {
  proverId: string;
  verifierId: string;
  nonce: Uint8Array;
}

export class AuthProofDirections {
  static macToTablet(macPeerId: string, tabletPeerId: string,
                     tabletNonce: Uint8Array): AuthProofDirection {
    return { proverId: macPeerId, verifierId: tabletPeerId, nonce: tabletNonce };
  }

  static tabletToMac(macPeerId: string, tabletPeerId: string,
                     macNonce: Uint8Array): AuthProofDirection {
    return { proverId: tabletPeerId, verifierId: macPeerId, nonce: macNonce };
  }
}

/** Deterministic authentication seam. Entropy, secure storage, UI and JSON remain platform-owned. */
export interface SessionAuthCryptography {
  validatePeerId(peerId: string): void;
  publicKey(privateScalar: Uint8Array): Uint8Array;
  createProof(secret: Uint8Array, direction: AuthProofDirection): Uint8Array;
  verifyProof(proof: Uint8Array, secret: Uint8Array, direction: AuthProofDirection): boolean;
  derivePairKey(privateScalar: Uint8Array, peerPublicKey: Uint8Array,
                salt: Uint8Array): Uint8Array;
  sealPairSecret(secret: Uint8Array, pairKey: Uint8Array, nonce: Uint8Array): Uint8Array;
  openPairSecret(sealedSecret: Uint8Array, pairKey: Uint8Array, nonce: Uint8Array): Uint8Array;
}

/** Sole Standard implementation backed by the portable Rust auth_v1 C ABI through NAPI. */
export class RustSessionAuthCryptography implements SessionAuthCryptography {
  private ensureAbi(): void {
    let version: number = 0;
    try { version = sc.coreAuthAbiVersion(); } catch (e) {
      throw new Error('authentication backend unavailable');
    }
    if (version !== 1) { throw new Error('authentication backend unavailable'); }
  }

  private requireLength(value: Uint8Array, expected: number): void {
    if (value.length !== expected) { throw new Error('invalid authentication input'); }
  }

  private requireOutput(value: Uint8Array, expected: number): Uint8Array {
    this.requireLength(value, expected);
    return value;
  }

  validatePeerId(peerId: string): void {
    this.ensureAbi();
    if (!sc.coreAuthValidatePeerId(peerId)) { throw new Error('invalid authentication input'); }
  }

  publicKey(privateScalar: Uint8Array): Uint8Array {
    this.ensureAbi();
    this.requireLength(privateScalar, 32);
    return this.requireOutput(sc.coreAuthPublicKey(privateScalar), 65);
  }

  createProof(secret: Uint8Array, direction: AuthProofDirection): Uint8Array {
    this.ensureAbi();
    this.requireLength(secret, 32);
    this.requireLength(direction.nonce, 32);
    this.validatePeerId(direction.proverId);
    this.validatePeerId(direction.verifierId);
    return this.requireOutput(sc.coreAuthCreateProof(
      secret, direction.proverId, direction.verifierId, direction.nonce), 32);
  }

  verifyProof(proof: Uint8Array, secret: Uint8Array,
              direction: AuthProofDirection): boolean {
    this.ensureAbi();
    this.requireLength(proof, 32);
    this.requireLength(secret, 32);
    this.requireLength(direction.nonce, 32);
    this.validatePeerId(direction.proverId);
    this.validatePeerId(direction.verifierId);
    return sc.coreAuthVerifyProof(
      proof, secret, direction.proverId, direction.verifierId, direction.nonce);
  }

  derivePairKey(privateScalar: Uint8Array, peerPublicKey: Uint8Array,
                salt: Uint8Array): Uint8Array {
    this.ensureAbi();
    this.requireLength(privateScalar, 32);
    this.requireLength(peerPublicKey, 65);
    this.requireLength(salt, 16);
    return this.requireOutput(sc.coreAuthDerivePairKey(privateScalar, peerPublicKey, salt), 32);
  }

  sealPairSecret(secret: Uint8Array, pairKey: Uint8Array, nonce: Uint8Array): Uint8Array {
    this.ensureAbi();
    this.requireLength(secret, 32);
    this.requireLength(pairKey, 32);
    this.requireLength(nonce, 12);
    return this.requireOutput(sc.coreAuthSealPairSecret(secret, pairKey, nonce), 48);
  }

  openPairSecret(sealedSecret: Uint8Array, pairKey: Uint8Array,
                 nonce: Uint8Array): Uint8Array {
    this.ensureAbi();
    this.requireLength(sealedSecret, 48);
    this.requireLength(pairKey, 32);
    this.requireLength(nonce, 12);
    return this.requireOutput(sc.coreAuthOpenPairSecret(sealedSecret, pairKey, nonce), 32);
  }
}

export const ACTIVE_SESSION_AUTH: SessionAuthCryptography = new RustSessionAuthCryptography();
