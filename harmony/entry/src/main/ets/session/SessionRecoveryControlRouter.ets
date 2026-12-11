import { decodeKeyframeRequest, decodeRecoveryControl } from '../services/connection/RecoveryAnchorTransaction';
import type { KeyframeRequestReason, RecoveryAnchorIdentity } from '../services/connection/RecoveryAnchorTransaction';
import { CoreSessionSide } from './CoreSessionContract';
import type { ControlEnvelopeEvent } from './ControlEnvelopeRuntime';
import { ControlEnvelopeKind } from './ControlEnvelopeRuntime';

export interface SessionRecoveryControlHooks {
  side: CoreSessionSide;
  transportFailed: () => Promise<void>;
  keyframeRequested: (reason: KeyframeRequestReason) => void;
  anchorAccepted: (identity: RecoveryAnchorIdentity) => void;
  anchorOutput: (identity: RecoveryAnchorIdentity) => void;
}

/** Handles source-only recovery replies without adding another session state machine. */
export async function handleSessionRecoveryControl(
  payload: Uint8Array, envelope: ControlEnvelopeEvent,
  hooks: SessionRecoveryControlHooks,
): Promise<boolean> {
  if (envelope.kind === ControlEnvelopeKind.RequestKeyframe) {
    if (hooks.side !== CoreSessionSide.Initiator) { await hooks.transportFailed(); return true; }
    const reason: KeyframeRequestReason | null = decodeKeyframeRequest(payload);
    if (reason === null) { await hooks.transportFailed(); return true; }
    hooks.keyframeRequested(reason);
    return true;
  }
  if (envelope.kind !== ControlEnvelopeKind.AnchorAccepted &&
      envelope.kind !== ControlEnvelopeKind.AnchorOutput) return false;
  if (hooks.side !== CoreSessionSide.Initiator) { await hooks.transportFailed(); return true; }
  const expected = envelope.kind === ControlEnvelopeKind.AnchorAccepted
    ? 2 : 3;
  const identity: RecoveryAnchorIdentity | null = decodeRecoveryControl(payload, expected);
  if (identity === null) { await hooks.transportFailed(); return true; }
  if (expected === 2) hooks.anchorAccepted(identity); else hooks.anchorOutput(identity);
  return true;
}
