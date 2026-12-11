import { stablePeerId } from '../services/DeviceIdentity';
import { AuthCrypto } from '../services/wireless/AuthCrypto';
import type { EphemeralKeyPair } from '../services/wireless/AuthCrypto';
import { AuthProofDirections } from '../services/wireless/SessionAuthCryptography';
import type { SessionAuthCryptography } from '../services/wireless/SessionAuthCryptography';
import { AuthWireKind, encodeAuthWire } from './AuthWireRuntime';
import type { AuthWireMessage } from './AuthWireRuntime';
import { CoreSessionEventKind } from './CoreSessionContract';
import type { CoreSessionEffect, CoreSessionEvent } from './CoreSessionContract';
import { SessionArtifactOwner } from './SessionArtifactOwner';
import type { EnrollmentEnvelope } from './SessionHandshakeTypes';
import type { AuthGate } from './SessionWireContract';

/** Executes responder crypto effects while keeping every platform byte buffer single-owned. */
export class SessionAuthenticationEffects {
  private artifacts: SessionArtifactOwner;
  private crypto: SessionAuthCryptography;

  constructor(artifacts: SessionArtifactOwner, crypto: SessionAuthCryptography) {
    this.artifacts = artifacts;
    this.crypto = crypto;
  }

  async prepareEnrollment(
    effect: CoreSessionEffect,
    gate: AuthGate | null,
    peerId: string,
    isActive: () => boolean,
  ): Promise<CoreSessionEvent> {
    const peerPublic: Uint8Array = this.bytes(effect.peerEnrollmentKey);
    const secret: Uint8Array | null = gate === null ? null : await gate.secretFor(peerId);
    if (!isActive()) { secret?.fill(0); throw new Error('session owner terminal'); }
    if (secret === null || secret.length !== 32 || peerPublic.length !== 65) {
      secret?.fill(0); throw new Error('missing enrollment artifacts');
    }
    const candidateCredential: number = this.artifacts.allocate({ bytes: secret });
    let scalar: Uint8Array = new Uint8Array();
    let publicKey: Uint8Array = new Uint8Array();
    let keyPairTransferred: boolean = false;
    let salt: Uint8Array = new Uint8Array();
    let nonce: Uint8Array = new Uint8Array();
    let pairKey: Uint8Array = new Uint8Array();
    let envelope: EnrollmentEnvelope | null = null;
    let envelopeTransferred: boolean = false;
    try {
      scalar = await AuthCrypto.newEphemeralPrivateScalar();
      if (!isActive()) throw new Error('session owner terminal');
      publicKey = this.crypto.publicKey(scalar);
      const pair: EphemeralKeyPair = { scalar32: scalar, pubX963_65: publicKey };
      this.artifacts.set(effect.localEnrollmentKey, { keyPair: pair });
      keyPairTransferred = true;
      salt = AuthCrypto.randomBytes(16);
      nonce = AuthCrypto.randomBytes(12);
      pairKey = this.crypto.derivePairKey(scalar, peerPublic, salt);
      envelope = {
        encryptedSecret: this.crypto.sealPairSecret(
          this.bytes(candidateCredential), pairKey, nonce),
        salt: salt, nonce: nonce,
      };
      const envelopeId: number = this.artifacts.allocate({ envelope: envelope });
      envelopeTransferred = true;
      return {
        kind: CoreSessionEventKind.EnrollmentPrepared, operation: effect.operation,
        candidateCredential: candidateCredential,
        challenge: this.artifacts.allocate({ bytes: AuthCrypto.randomBytes(32) }),
        envelope: envelopeId,
      };
    } finally {
      pairKey.fill(0);
      this.artifacts.remove(effect.peerEnrollmentKey);
      if (!keyPairTransferred) { scalar.fill(0); publicKey.fill(0); }
      if (!envelopeTransferred && envelope !== null) envelope.encryptedSecret.fill(0);
      if (!envelopeTransferred) { salt.fill(0); nonce.fill(0); }
    }
  }

  verifyPeerProof(
    effect: CoreSessionEffect,
    peerId: string,
  ): CoreSessionEvent {
    const proofInvalid: boolean = this.artifacts.get(effect.proof).invalid === true;
    const challengeInvalid: boolean = this.artifacts.get(effect.challenge).invalid === true;
    let valid: boolean = !proofInvalid && !challengeInvalid;
    try {
      valid = valid && this.crypto.verifyProof(
        this.bytes(effect.proof), this.bytes(effect.credential),
        AuthProofDirections.macToTablet(peerId, stablePeerId(), this.bytes(effect.challenge)));
    } catch (e) { valid = false; }
    finally {
      this.artifacts.remove(effect.proof);
      this.artifacts.remove(effect.challenge);
    }
    return { kind: CoreSessionEventKind.PeerProofVerified,
      operation: effect.operation, valid: valid };
  }

  async confirmCredentialWrite(
    effect: CoreSessionEffect,
    gate: AuthGate | null,
    peerId: string,
    isActive: () => boolean,
  ): Promise<CoreSessionEvent> {
    const stored: Uint8Array | null = gate === null ? null : await gate.secretFor(peerId);
    if (!isActive()) { stored?.fill(0); throw new Error('session owner terminal'); }
    const candidate: Uint8Array = this.bytes(effect.credential);
    try {
      return { kind: CoreSessionEventKind.CredentialWriteCompleted,
        operation: effect.operation,
        success: stored !== null && this.equalBytes(stored, candidate) };
    } finally {
      if (stored !== null && stored !== candidate) stored.fill(0);
    }
  }

  createMutualProof(
    effect: CoreSessionEffect,
    peerId: string,
    prepareRecords: (secret: Uint8Array, peerChallenge: Uint8Array) => void,
  ): CoreSessionEvent {
    try {
      const proof: Uint8Array = this.crypto.createProof(
        this.bytes(effect.credential),
        AuthProofDirections.tabletToMac(peerId, stablePeerId(), this.bytes(effect.challenge)));
      const proofId: number = this.artifacts.allocate({ bytes: proof });
      prepareRecords(this.bytes(effect.credential), this.bytes(effect.challenge));
      return { kind: CoreSessionEventKind.MutualProofCreated,
        operation: effect.operation, proof: proofId };
    } finally {
      this.artifacts.remove(effect.credential);
      this.artifacts.remove(effect.challenge);
    }
  }

  createSourceAuthProof(
    effect: CoreSessionEffect,
    localPeerId: string,
    peerId: string,
    prepareRecords: (secret: Uint8Array, responderChallenge: Uint8Array,
                     initiatorChallenge: Uint8Array) => void,
  ): CoreSessionEvent {
    let transferred: boolean = false;
    let localChallenge: Uint8Array | null = null;
    try {
      const secret: Uint8Array = this.bytes(effect.credential);
      const responderChallenge: Uint8Array = this.bytes(effect.challenge);
      const proof: Uint8Array = this.crypto.createProof(
        secret, AuthProofDirections.macToTablet(localPeerId, peerId, responderChallenge));
      localChallenge = AuthCrypto.randomBytes(32);
      prepareRecords(secret, responderChallenge, localChallenge);
      const proofId: number = this.artifacts.allocate({ bytes: proof });
      const challengeId: number = this.artifacts.allocate({ bytes: localChallenge });
      transferred = true;
      return { kind: CoreSessionEventKind.AuthProofCreated, operation: effect.operation,
        proof: proofId, localChallenge: challengeId };
    } finally {
      if (!transferred) localChallenge?.fill(0);
      this.artifacts.remove(effect.credential);
      this.artifacts.remove(effect.challenge);
    }
  }

  verifySourceMutualProof(
    effect: CoreSessionEffect,
    localPeerId: string,
    peerId: string,
  ): CoreSessionEvent {
    let valid: boolean = false;
    try {
      valid = this.crypto.verifyProof(this.bytes(effect.proof), this.bytes(effect.credential),
        AuthProofDirections.tabletToMac(localPeerId, peerId, this.bytes(effect.challenge)));
    } catch (e) { valid = false; }
    finally {
      this.artifacts.remove(effect.proof);
      this.artifacts.remove(effect.challenge);
      this.artifacts.remove(effect.credential);
    }
    return { kind: CoreSessionEventKind.MutualProofVerified,
      operation: effect.operation, valid: valid };
  }

  openSourcePairSecret(
    message: AuthWireMessage,
    operation: number,
    localEnrollmentKey: number,
    peerEnrollmentKey: number,
  ): CoreSessionEvent {
    const local: EphemeralKeyPair | undefined = this.artifacts.get(localEnrollmentKey).keyPair;
    let secret: Uint8Array | null = null;
    let transferred: boolean = false;
    let pairKey: Uint8Array | null = null;
    try {
      if (local === undefined || message.sealedSecret.length !== 48 ||
          message.pairingSalt.length !== 16 || message.aeadNonce.length !== 12) {
        throw new Error('invalid source enrollment artifacts');
      }
      pairKey = this.crypto.derivePairKey(local.scalar32,
        this.bytes(peerEnrollmentKey), message.pairingSalt);
      secret = this.crypto.openPairSecret(message.sealedSecret, pairKey, message.aeadNonce);
      const candidateCredential: number = this.artifacts.allocate({ bytes: secret });
      transferred = true;
      this.artifacts.remove(localEnrollmentKey);
      this.artifacts.remove(peerEnrollmentKey);
      return { kind: CoreSessionEventKind.EnrollmentOpened,
        operation: operation, candidateCredential: candidateCredential };
    } finally {
      pairKey?.fill(0);
      if (!transferred) secret?.fill(0);
    }
  }

  sendEnrollment(id: number, send: (payload: Uint8Array) => void): void {
    const envelope: EnrollmentEnvelope | undefined = this.artifacts.get(id).envelope;
    if (envelope === undefined) throw new Error('missing enrollment envelope');
    let payload: Uint8Array = new Uint8Array();
    try {
      payload = this.authWirePayload({ kind: AuthWireKind.PairSecret,
        proof: new Uint8Array(), challenge: new Uint8Array(),
        sealedSecret: envelope.encryptedSecret,
        pairingSalt: envelope.salt, aeadNonce: envelope.nonce });
      send(payload);
    } finally {
      this.artifacts.remove(id);
      payload.fill(0);
    }
  }

  finalAuthAckPayload(proofId: number): Uint8Array {
    try {
      return this.authWirePayload({ kind: AuthWireKind.AuthAck, proof: this.bytes(proofId),
        challenge: new Uint8Array(), sealedSecret: new Uint8Array(),
        pairingSalt: new Uint8Array(), aeadNonce: new Uint8Array() });
    } finally {
      this.artifacts.remove(proofId);
    }
  }

  private authWirePayload(message: AuthWireMessage): Uint8Array {
    const payload: Uint8Array | null = encodeAuthWire(message);
    if (payload === null) throw new Error('auth wire encode failed');
    return payload;
  }

  private bytes(id: number): Uint8Array {
    const value: Uint8Array | undefined = this.artifacts.get(id).bytes;
    if (value === undefined) throw new Error('session artifact is not bytes');
    return value;
  }

  private equalBytes(left: Uint8Array, right: Uint8Array): boolean {
    if (left.length !== right.length) return false;
    let delta: number = 0;
    for (let index: number = 0; index < left.length; index++) delta |= left[index] ^ right[index];
    return delta === 0;
  }
}
