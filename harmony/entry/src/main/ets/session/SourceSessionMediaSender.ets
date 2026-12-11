import {
  encodeRecoveryControl,
  RecoveryAnchorWireKind,
} from '../services/connection/RecoveryAnchorTransaction';
import type { RecoveryAnchorIdentity } from '../services/connection/RecoveryAnchorTransaction';
import { SourceSessionWireEffects } from './SourceSessionWireEffects';

export interface SourceSessionMediaSenderHooks {
  ready: () => boolean;
  ownerGeneration: () => number;
  sealVideo: (fields: Uint32Array, payload: Uint8Array) => Promise<Uint8Array>;
  sendMedia: (frame: Uint8Array, keyframe: boolean) => Promise<void>;
  sendControlCompleted: (payload: Uint8Array) => Promise<void>;
  transportFailed: () => void;
}

export function createSourceSessionMediaSenderHooks(
  ready: () => boolean,
  ownerGeneration: () => number,
  sealVideo: (fields: Uint32Array, payload: Uint8Array) => Promise<Uint8Array>,
  sendMedia: (frame: Uint8Array, keyframe: boolean) => Promise<void>,
  sendControlCompleted: (payload: Uint8Array) => Promise<void>,
  transportFailed: () => void,
): SourceSessionMediaSenderHooks {
  return {
    ready: ready, ownerGeneration: ownerGeneration, sealVideo: sealVideo,
    sendMedia: sendMedia, sendControlCompleted: sendControlCompleted,
    transportFailed: transportFailed,
  };
}

export async function sendSourceVideoConfig(
  hooks: SourceSessionMediaSenderHooks, width: number, height: number, refreshRate: number,
): Promise<boolean> {
  if (!hooks.ready() || width <= 0 || height <= 0 || refreshRate <= 0) { return false; }
  const payload: Uint8Array = SourceSessionWireEffects.videoConfig(width, height, refreshRate);
  try { await hooks.sendControlCompleted(payload); return true; }
  catch (error) { hooks.transportFailed(); return false; }
  finally { payload.fill(0); }
}

export async function sendSourceVideo(
  hooks: SourceSessionMediaSenderHooks,
  payload: Uint8Array,
  keyframe: boolean,
  ptsUs: number,
  sourceFrameID: number,
  accessUnitSeq: number,
  streamEpoch: number,
): Promise<boolean> {
  if (!hooks.ready()) { payload.fill(0); return false; }
  try {
    const ownerGeneration: number = hooks.ownerGeneration();
    await SourceSessionWireEffects.sendVideo(
      hooks.sealVideo,
      hooks.sendMedia,
      (): boolean => hooks.ready() && hooks.ownerGeneration() === ownerGeneration,
      payload, keyframe, ptsUs, sourceFrameID, accessUnitSeq, streamEpoch);
    return true;
  } catch (error) {
    hooks.transportFailed();
    return false;
  }
}

/** Queue the recovery control and IDR consecutively, then await both native writes. */
export async function sendSourceRecoveryAnchorAndVideo(
  hooks: SourceSessionMediaSenderHooks,
  identity: RecoveryAnchorIdentity,
  payload: Uint8Array,
  keyframe: boolean,
  ptsUs: number,
  sourceFrameID: number,
  accessUnitSeq: number,
  streamEpoch: number,
): Promise<boolean> {
  if (!hooks.ready()) { payload.fill(0); return false; }
  let anchorPayload: Uint8Array | null = encodeRecoveryControl(
    RecoveryAnchorWireKind.Anchor, identity);
  if (anchorPayload === null) { payload.fill(0); return false; }
  try {
    const ownerGeneration: number = hooks.ownerGeneration();
    await SourceSessionWireEffects.sendVideo(
      hooks.sealVideo,
      (frame: Uint8Array, mediaKeyframe: boolean): Promise<void> => {
        // Both calls are synchronous queue admissions on the same writer. No await may be
        // inserted between them or another CONTROL frame could split the recovery transaction.
        const control: Uint8Array = anchorPayload as Uint8Array;
        anchorPayload = null;
        const controlCompletion: Promise<void> = hooks.sendControlCompleted(control);
        const mediaCompletion: Promise<void> = hooks.sendMedia(frame, mediaKeyframe);
        return Promise.all([controlCompletion, mediaCompletion]).then((): void => {});
      },
      (): boolean => hooks.ready() && hooks.ownerGeneration() === ownerGeneration,
      payload, keyframe, ptsUs, sourceFrameID, accessUnitSeq, streamEpoch);
    return true;
  } catch (error) {
    hooks.transportFailed();
    return false;
  } finally { anchorPayload?.fill(0); }
}
