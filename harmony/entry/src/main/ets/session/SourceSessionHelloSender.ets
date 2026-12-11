import { SourceSessionWireEffects } from './SourceSessionWireEffects';
import type { HelloAckCaps } from './SessionWireContract';

export function sendSourceHello(
  caps: HelloAckCaps, publicKey: Uint8Array, send: (payload: Uint8Array) => void,
): void {
  const encoded: Uint8Array = SourceSessionWireEffects.hello(caps, publicKey);
  try { send(encoded); } finally { encoded.fill(0); }
}

export async function sendSourceHelloCompleted(
  caps: HelloAckCaps, publicKey: Uint8Array,
  send: (payload: Uint8Array) => Promise<void>,
): Promise<void> {
  const encoded: Uint8Array = SourceSessionWireEffects.hello(caps, publicKey);
  try { await send(encoded); } finally { encoded.fill(0); }
}
