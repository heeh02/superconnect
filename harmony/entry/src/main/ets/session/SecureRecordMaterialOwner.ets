import { CoreSecureConnectionRuntime } from './CoreSecureConnectionRuntime';
import type { CoreSecureConnectionEffect } from './CoreSecureConnectionContract';

/** Owns the only ArkTS copies that cross from SC-AUTH effects into Record preparation. */
export class SecureRecordMaterialOwner {
  private pairSecret: Uint8Array | null = null;
  private responderChallenge: Uint8Array | null = null;
  private initiatorChallenge: Uint8Array | null = null;

  captureResponder(challenge: Uint8Array | null): void {
    this.responderChallenge?.fill(0);
    this.responderChallenge = challenge?.slice() ?? null;
  }

  captureMutual(pairSecret: Uint8Array, initiatorChallenge: Uint8Array): void {
    this.pairSecret?.fill(0);
    this.initiatorChallenge?.fill(0);
    this.pairSecret = pairSecret.slice();
    this.initiatorChallenge = initiatorChallenge.slice();
  }

  prepare(runtime: CoreSecureConnectionRuntime, operation: number): CoreSecureConnectionEffect[] {
    const secret: Uint8Array | null = this.pairSecret;
    const responder: Uint8Array | null = this.responderChallenge;
    const initiator: Uint8Array | null = this.initiatorChallenge;
    this.pairSecret = null;
    this.responderChallenge = null;
    this.initiatorChallenge = null;
    try {
      return runtime.recordMaterialPrepared(operation, secret, responder, initiator);
    } finally {
      secret?.fill(0); responder?.fill(0); initiator?.fill(0);
    }
  }

  close(): void {
    this.pairSecret?.fill(0);
    this.responderChallenge?.fill(0);
    this.initiatorChallenge?.fill(0);
    this.pairSecret = null;
    this.responderChallenge = null;
    this.initiatorChallenge = null;
  }
}
