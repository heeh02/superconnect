/** Active Harmony INPUT encoder. The 44-byte record is produced by the Rust v1 C ABI. */
import { coreEncodeInput } from './CoreWireRuntime';

export enum InputType {
  TouchDown = 0,
  TouchMove = 1,
  TouchUp = 2,
  Hover = 3,
  KeyDown = 4,
  KeyUp = 5,
  Scroll = 6,
  Zoom = 7,
}

export enum InputTool {
  Finger = 0,
  Pen = 1,
  Eraser = 2,
  Mouse = 3,
}

export interface InputEvent {
  type: number;
  tool: number;
  buttons: number;
  flags: number;
  timestampMs: number;
  x: number;
  y: number;
  pressure: number;
  tiltX: number;
  tiltY: number;
  scrollX: number;
  scrollY: number;
  keyCode: number;
  pointerId: number;
  historical?: boolean;
}

export const INPUT_RECORD_SIZE: number = 44;

export function encodeInput(event: InputEvent): Uint8Array {
  const integers: Uint32Array = new Uint32Array(8);
  integers[0] = event.type;
  integers[1] = event.tool;
  integers[2] = event.buttons;
  integers[3] = event.flags;
  integers[4] = event.timestampMs >>> 0;
  integers[5] = Math.floor(event.timestampMs / 0x100000000) >>> 0;
  integers[6] = event.keyCode;
  integers[7] = event.pointerId;
  const floats: Float32Array = new Float32Array([
    event.x,
    event.y,
    event.pressure,
    event.tiltX,
    event.tiltY,
    event.scrollX,
    event.scrollY,
  ]);
  return coreEncodeInput(integers, floats);
}
