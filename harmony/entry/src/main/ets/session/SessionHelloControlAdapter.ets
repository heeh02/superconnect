import { AuthCrypto } from '../services/wireless/AuthCrypto';
import type { ControlMsg } from './SessionWireContract';
import { SessionHelloKind } from './SessionHelloWireRuntime';
import type { SessionHelloMessage } from './SessionHelloWireRuntime';

/** Translate the canonical Rust-classified hello into the reducer's typed platform input. */
export function sessionHelloControl(message: SessionHelloMessage): ControlMsg {
  return {
    type: message.kind === SessionHelloKind.Hello ? 'hello' : 'hello_ack',
    role: message.legacyRole, protocolVersion: message.protocolVersion,
    peerId: message.peerId, platform: message.platform, deviceName: message.deviceName,
    appVersion: message.appVersion, supportedRoles: message.supportedRoles,
    desiredRole: message.desiredRole, acceptedRole: message.acceptedRole,
    projectionMode: message.projectionMode, authVersion: message.authVersion,
    recordVersion: message.recordVersion,
    capabilityNegotiationVersion: message.capabilityVersion,
    capabilityIntentNegotiationVersion: message.capabilityIntentVersion,
    frameMetaVersion: message.frameMetaVersion,
    mediaRecoveryVersion: message.mediaRecoveryVersion,
    udpVideoVersion: message.udpVideoVersion, udpVideoPort: message.udpVideoPort,
    pairingToken: message.pairingToken,
    ephPub: message.enrollmentKey === undefined
      ? undefined : AuthCrypto.toBase64(message.enrollmentKey),
    nonce: message.challenge === undefined
      ? undefined : AuthCrypto.toBase64(message.challenge),
    needsPairing: message.needsPairing,
  };
}
