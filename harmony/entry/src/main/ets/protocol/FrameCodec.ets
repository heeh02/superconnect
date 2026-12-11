/** Active Harmony wire framing. All production encode/decode calls cross the Rust v1 C ABI. */
import { CoreFrameDecoderRuntime, coreEncodeFrame } from './CoreWireRuntime';

export enum Channel {
  CONTROL = 0,
  VIDEO = 1,
  INPUT = 2,
  AUDIO = 3,
  STATS = 4,
}

export interface Frame {
  channel: number;
  flags: number;
  payload: Uint8Array;
}

export const FRAME_HEADER_SIZE: number = 6;
export const MAX_FRAME_PAYLOAD: number = 16 * 1024 * 1024;

export function encodeFrame(channel: number, flags: number, payload: Uint8Array): Uint8Array {
  return coreEncodeFrame(channel, flags, payload);
}

/** Single-owner Rust pull decoder. Returned payloads are owned ArkTS copies. */
export class FrameDecoder {
  private runtime: CoreFrameDecoderRuntime = new CoreFrameDecoderRuntime();

  push(data: Uint8Array): Frame[] {
    return this.runtime.push(data);
  }

  reset(): void {
    this.runtime.reset();
  }

  close(): void {
    this.runtime.close();
  }
}
