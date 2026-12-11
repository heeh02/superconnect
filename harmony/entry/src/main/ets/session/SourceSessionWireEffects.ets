import { deviceDisplayName, stablePeerId } from '../services/DeviceIdentity';
import { encodeVideoConfig } from './VideoConfigWireRuntime';
import type { CanonicalVideoConfig } from './VideoConfigWireRuntime';
import { encodeSessionHello, SessionHelloKind } from './SessionHelloWireRuntime';
import type { HelloAckCaps } from './SessionWireContract';
import type { SessionHelloCaps } from './SessionHelloWireRuntime';

/** Encodes source-only control facts; native Core worker seals metadata + SC-RECORD before send. */
export class SourceSessionWireEffects {
  static hello(caps: HelloAckCaps, publicKey: Uint8Array): Uint8Array {
    const helloCaps: SessionHelloCaps = {
      // A Hello advertises source role only; display dimensions belong to HelloAck caps.
      codecs: caps.codecs.reduce((bits: number, codec: string): number =>
        bits | (codec === 'h264' ? 1 : codec === 'hevc' ? 2 : 0), 0),
    };
    const encoded: Uint8Array | null = encodeSessionHello({
      kind: SessionHelloKind.Hello, legacyRole: 'host', peerId: stablePeerId(), protocolVersion: 2,
      authVersion: 1, recordVersion: 1, capabilityVersion: 1, capabilityIntentVersion: 2,
      frameMetaVersion: 2, platform: 'harmonyos', deviceName: deviceDisplayName(),
      appVersion: '1.0.0', supportedRoles: ['host'], desiredRole: 'host',
      projectionMode: 'mirror', caps: helloCaps, enrollmentKey: publicKey,
    });
    if (encoded === null) { throw new Error('canonical source hello encode failed'); }
    return encoded;
  }

  static videoConfig(width: number, height: number, refreshRate: number): Uint8Array {
    const value: CanonicalVideoConfig = {
      width: width, height: height, refreshRate: refreshRate, lowLatency: false,
    };
    const encoded: Uint8Array | null = encodeVideoConfig(value);
    if (encoded === null) { throw new Error('canonical source video_config encode failed'); }
    return encoded;
  }

  static async sendVideo(
    seal: (fields: Uint32Array, payload: Uint8Array) => Promise<Uint8Array>,
    send: (sealed: Uint8Array, keyframe: boolean) => Promise<void>, canSend: () => boolean,
    payload: Uint8Array, keyframe: boolean, ptsUs: number, sourceFrameID: number, accessUnitSeq: number,
    streamEpoch: number): Promise<void> {
    const fields: Uint32Array = new Uint32Array([
      2, 0, keyframe ? 1 : 0, sourceFrameID, captureTimeMs(ptsUs), accessUnitSeq,
      streamEpoch >>> 0, Math.floor(streamEpoch / 4294967296),
    ]);
    let sealed: Uint8Array | null = null;
    let transferred: boolean = false;
    try {
      sealed = await seal(fields, payload);
      if (!canSend()) { throw new Error('source session stopped during video seal'); }
      // The callback transfers sealed ownership synchronously to the ordered writer. Its
      // Promise only reports the native write completion; a rejected completion must not make
      // this function wipe bytes that the writer already owns.
      const completion: Promise<void> = send(sealed, keyframe);
      transferred = true;
      await completion;
    } finally {
      fields.fill(0); payload.fill(0);
      if (!transferred) sealed?.fill(0);
    }
  }
}

function captureTimeMs(ptsUs: number): number {
  if (!Number.isFinite(ptsUs) || ptsUs < 0) { return 0; }
  return Math.floor(ptsUs / 1000) >>> 0;
}
