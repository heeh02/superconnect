import type { CoreSessionEffect } from './CoreSessionContract';
import type { ControlEnvelopeEvent } from './ControlEnvelopeRuntime';

export enum CoreSecureConnectionEffectKind {
  Session = 1,
  PrepareRecordContext = 2,
  ActivateRecords = 3,
  DisposeRecords = 4,
}

export interface CoreSecureConnectionEffect {
  kind: CoreSecureConnectionEffectKind;
  generation: number;
  operation: number;
  session?: CoreSessionEffect;
}

export interface CoreSecureConnectionSnapshot {
  generation: number;
  sessionPhase: number;
  recordPhase: number;
  recordsActive: boolean;
  recordsRequired: boolean;
  invariantsHold: boolean;
  pendingEffectCount: number;
  pendingInboundCount: number;
  inboundViewOutstanding: boolean;
}

export interface CoreSecureInboundFrame {
  channel: number;
  flags: number;
  payload: Uint8Array;
  control: ControlEnvelopeEvent | null;
}

export interface OpenedRecord {
  flags: number;
  payload: Uint8Array;
}
