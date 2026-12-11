import { VIDEO_META_LATEST_VERSION } from '../protocol/VideoFrameMeta';
import { deviceDisplayName, stablePeerId } from '../services/DeviceIdentity';
import type { HelloAckCaps } from './SessionWireContract';
import {
  encodeSessionHello, SessionHelloKind,
} from './SessionHelloWireRuntime';
import type { SessionHelloCaps, SessionHelloMessage } from './SessionHelloWireRuntime';

export interface ReceiverHelloAckInput {
  caps: HelloAckCaps;
  udpVideoVersion: number;
  udpVideoPort: number;
  peerUdpVideoVersion: number;
  peerFrameMetaVersion: number;
  challenge: Uint8Array | null;
  needsPairing: boolean;
  enrollmentKey: Uint8Array | null;
}

/** Build the canonical responder hello_ack without owning session or transport completion state. */
export function encodeReceiverHelloAck(input: ReceiverHelloAckInput): Uint8Array {
  let codecBits: number = 0;
  for (const codec of input.caps.codecs) {
    if (codec === 'h264') codecBits |= 1;
    if (codec === 'hevc') codecBits |= 2;
  }
  const helloCaps: SessionHelloCaps = {
    codecs: codecBits, pen: input.caps.pen,
    screenWidth: input.caps.screenWidth, screenHeight: input.caps.screenHeight,
    scale: input.caps.scale, refreshRate: input.caps.refreshRate,
    refreshRateMax: input.caps.refreshRateMax,
    hdrHlg: input.caps.hdr?.hlg, hdrPq: input.caps.hdr?.pq,
  };
  const message: SessionHelloMessage = {
    kind: SessionHelloKind.HelloAck,
    legacyRole: 'pad', protocolVersion: 2,
    capabilityVersion: 1, capabilityIntentVersion: 2,
    peerId: stablePeerId(), platform: 'harmonyos', deviceName: deviceDisplayName(),
    supportedRoles: ['receiver'], acceptedRole: 'receiver',
    udpVideoPort: input.udpVideoVersion > 0 && input.udpVideoPort > 0 &&
      input.peerUdpVideoVersion === input.udpVideoVersion ? input.udpVideoPort : undefined,
    udpVideoVersion: input.udpVideoVersion > 0 ? input.udpVideoVersion : undefined,
    frameMetaVersion: input.peerFrameMetaVersion >= VIDEO_META_LATEST_VERSION
      ? VIDEO_META_LATEST_VERSION : 1,
    mediaRecoveryVersion: 1, caps: helloCaps, authVersion: 1, recordVersion: 1,
    challenge: input.challenge === null ? undefined : input.challenge,
    needsPairing: input.challenge === null ? undefined : input.needsPairing,
    enrollmentKey: input.enrollmentKey === null ? undefined : input.enrollmentKey,
  };
  const payload: Uint8Array | null = encodeSessionHello(message);
  if (payload === null) throw new Error('canonical hello_ack encode failed');
  return payload;
}
