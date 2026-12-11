import { AuthCrypto, EphemeralKeyPair } from '../services/wireless/AuthCrypto';
import type { SessionAuthCryptography } from '../services/wireless/SessionAuthCryptography';
import { AuthWireKind, encodeAuthWire } from './AuthWireRuntime';
import type { AuthWireMessage } from './AuthWireRuntime';
import {
  CoreSessionEventKind, CoreSessionOrigin, CoreSessionPhase,
} from './CoreSessionContract';
import type { CoreSessionEffect, CoreSessionEvent } from './CoreSessionContract';
import { CoreSecureConnectionRuntime } from './CoreSecureConnectionRuntime';
import type { CoreSecureConnectionEffect } from './CoreSecureConnectionContract';
import { SessionAuthenticationEffects } from './SessionAuthenticationEffects';
import type { ControlMsg } from './SessionWireContract';
import type { ArtifactRecord, DriverCallbacks, PendingEnrollment } from './SessionHandshakeTypes';
import { SessionArtifactOwner } from './SessionArtifactOwner';
import { SecureRecordMaterialOwner } from './SecureRecordMaterialOwner';
import { acceptsSourcePeer } from './SourcePeerCompatibility';

/** Host callbacks used by the initiator effects; no reducer or wire parsing is owned here. */
export interface SourceSessionHandshakeHost {
  runtime: () => CoreSecureConnectionRuntime;
  apply: (event: CoreSessionEvent) => Promise<void>;
  drain: (effects: CoreSecureConnectionEffect[]) => Promise<void>;
  allocate: (record: ArtifactRecord) => number;
  localPeerId: () => string;
  peerId: () => string;
  origin: () => CoreSessionOrigin;
  setPeer: (peerId: string, deviceName: string, message: ControlMsg) => void;
}

/** Initiator-only platform effects for canonical HelloAck/AuthAck/PairSecret sequencing. */
export class SourceSessionHandshakeEffects {
  private readonly callbacks: DriverCallbacks;
  private readonly crypto: SessionAuthCryptography;
  private readonly artifacts: SessionArtifactOwner;
  private readonly authentication: SessionAuthenticationEffects;
  private readonly recordMaterial: SecureRecordMaterialOwner;
  private readonly host: SourceSessionHandshakeHost;
  private pendingEnrollment: PendingEnrollment | null = null;

  constructor(callbacks: DriverCallbacks, crypto: SessionAuthCryptography,
              artifacts: SessionArtifactOwner, authentication: SessionAuthenticationEffects,
              recordMaterial: SecureRecordMaterialOwner, host: SourceSessionHandshakeHost) {
    this.callbacks = callbacks; this.crypto = crypto; this.artifacts = artifacts;
    this.authentication = authentication; this.recordMaterial = recordMaterial;
    this.host = host;
  }

  async receiveHelloAck(message: ControlMsg): Promise<void> {
    const runtime: CoreSecureConnectionRuntime = this.host.runtime();
    if (runtime.snapshot().sessionPhase !== CoreSessionPhase.Hello) { return; }
    if (!acceptsSourcePeer(message.acceptedRole, message.supportedRoles,
      message.frameMetaVersion, message.capabilityIntentNegotiationVersion)) {
      throw new Error('source peer is not a receiver with v2 media metadata');
    }
    await this.host.drain(runtime.observeRecordVersion(message.recordVersion));
    const peerId: string = message.peerId ?? '';
    if (this.host.origin() === CoreSessionOrigin.MutualAuthenticationRequired) {
      this.crypto.validatePeerId(peerId);
    }
    this.host.setPeer(peerId, message.deviceName ?? 'Mac', message);
    let peerKey: number | undefined = undefined;
    if (message.ephPub !== undefined) {
      const decoded: Uint8Array | null = AuthCrypto.tryFromBase64(message.ephPub);
      if (decoded !== null && decoded.length === 65) { peerKey = this.artifacts.allocate({ bytes: decoded }); }
    }
    let challenge: number | undefined = undefined;
    if (message.nonce !== undefined) {
      const decoded: Uint8Array | null = AuthCrypto.tryFromBase64(message.nonce);
      if (decoded !== null && decoded.length === 32) { challenge = this.artifacts.allocate({ bytes: decoded }); }
    }
    await this.host.apply({ kind: CoreSessionEventKind.PeerHelloAck, peerIdentity: peerId,
      authVersion: message.authVersion, challenge: challenge,
      enrollment: message.needsPairing === true, peerEnrollmentKey: peerKey });
  }

  async receiveAuthAck(message: AuthWireMessage): Promise<void> {
    const runtime: CoreSecureConnectionRuntime = this.host.runtime();
    if (runtime.snapshot().sessionPhase !== CoreSessionPhase.MutualAuth ||
        message.kind !== AuthWireKind.AuthAck || message.proof.length !== 32) {
      this.wipe(message); return;
    }
    let transferred: boolean = false;
    try {
      const proof: number = this.artifacts.allocate({ bytes: message.proof });
      transferred = true;
      await this.host.apply({ kind: CoreSessionEventKind.PeerAuthAck, proof: proof });
    } finally {
      message.challenge.fill(0); message.sealedSecret.fill(0);
      message.pairingSalt.fill(0); message.aeadNonce.fill(0);
      if (!transferred) message.proof.fill(0);
    }
  }

  async receivePairSecret(message: AuthWireMessage): Promise<void> {
    const pending: PendingEnrollment | null = this.pendingEnrollment;
    if (pending === null || message.kind !== AuthWireKind.PairSecret) {
      this.wipe(message); return;
    }
    this.pendingEnrollment = null;
    try {
      await this.host.apply(this.authentication.openSourcePairSecret(
        message, pending.operation, pending.localKey, pending.peerKey));
    } finally { this.wipe(message); }
  }

  rememberEnrollment(effect: CoreSessionEffect): void {
    this.pendingEnrollment = { operation: effect.operation,
      localKey: effect.localEnrollmentKey, peerKey: effect.peerEnrollmentKey };
  }

  async sendHello(effect: CoreSessionEffect): Promise<void> {
    let scalar: Uint8Array | null = null;
    let publicKey: Uint8Array | null = null;
    let transferred: boolean = false;
    try {
      scalar = await AuthCrypto.newEphemeralPrivateScalar();
      publicKey = this.crypto.publicKey(scalar);
      this.artifacts.set(effect.localEnrollmentKey, {
        keyPair: { scalar32: scalar, pubX963_65: publicKey },
      });
      transferred = true;
      if (this.callbacks.sendHelloCompleted !== undefined) {
        await this.callbacks.sendHelloCompleted(publicKey);
      } else if (this.callbacks.sendHello !== undefined) {
        this.callbacks.sendHello(publicKey);
      } else {
        throw new Error('source hello effect unavailable');
      }
    } finally { if (!transferred) { scalar?.fill(0); publicKey?.fill(0); } }
  }

  async sendAuth(effect: CoreSessionEffect): Promise<void> {
    let payload: Uint8Array | null = null;
    try {
      payload = encodeAuthWire({ kind: AuthWireKind.Auth,
        proof: this.bytes(effect.proof), challenge: this.bytes(effect.challenge),
        sealedSecret: new Uint8Array(), pairingSalt: new Uint8Array(), aeadNonce: new Uint8Array() });
      if (payload === null) throw new Error('source auth wire encode failed');
      if (this.callbacks.sendControlBytesCompleted !== undefined) {
        await this.callbacks.sendControlBytesCompleted(payload);
      } else {
        this.callbacks.sendControlBytes(payload);
      }
    } finally {
      payload?.fill(0);
      this.artifacts.remove(effect.proof); this.artifacts.remove(effect.challenge);
    }
  }

  createAuthProof(effect: CoreSessionEffect): CoreSessionEvent {
    return this.authentication.createSourceAuthProof(
      effect, this.host.localPeerId(), this.host.peerId(),
      (secret: Uint8Array, responder: Uint8Array, initiator: Uint8Array): void => {
        this.recordMaterial.captureResponder(responder);
        this.recordMaterial.captureMutual(secret, initiator);
      });
  }

  verifyMutualProof(effect: CoreSessionEffect): CoreSessionEvent {
    return this.authentication.verifySourceMutualProof(
      effect, this.host.localPeerId(), this.host.peerId());
  }

  dispose(): void { this.pendingEnrollment = null; }

  private bytes(id: number): Uint8Array {
    const value: Uint8Array | undefined = this.artifacts.get(id).bytes;
    if (value === undefined) throw new Error('source session artifact is not bytes');
    return value;
  }

  private wipe(message: AuthWireMessage): void {
    message.proof.fill(0); message.challenge.fill(0); message.sealedSecret.fill(0);
    message.pairingSalt.fill(0); message.aeadNonce.fill(0);
  }
}
