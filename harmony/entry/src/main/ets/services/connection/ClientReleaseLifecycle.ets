import type { AdmissionAction } from './AdmissionContract';
import { AdmissionActionKind } from './AdmissionContract';

/** Matches the portable ScAdmission release effects; callers never infer ownership after disposal. */
export enum ClientReleaseKind {
  PendingReleased,
  ActiveReleased,
}

export interface ClientReleaseEvent {
  kind: ClientReleaseKind;
  ownerId: number;
}

export enum ClientReleaseActionKind {
  CancelPairing,
  ResetMedia,
  PublishListening,
}

export interface ClientReleaseAction {
  kind: ClientReleaseActionKind;
  ownerId: number;
}

/**
 * Translate an admission terminal effect into the explicit transport disposal event.
 * RejectBusy is a pending release only when this is called for an already-admitted auth-race loser;
 * initial accept/capacity rejections never create an owned Session and never pass through this seam.
 */
export function releaseEventForAdmissionAction(action: AdmissionAction): ClientReleaseEvent | null {
  if (action.kind === AdmissionActionKind.PendingReleased ||
      action.kind === AdmissionActionKind.RejectBusy) {
    return { kind: ClientReleaseKind.PendingReleased, ownerId: action.id };
  }
  if (action.kind === AdmissionActionKind.ActiveReleased) {
    return { kind: ClientReleaseKind.ActiveReleased, ownerId: action.id };
  }
  return null;
}

/** Pure receiver-side routing: pairing cleanup is universal; media teardown is active-only. */
export class ClientReleaseLifecycle {
  apply(event: ClientReleaseEvent): ClientReleaseAction[] {
    const actions: ClientReleaseAction[] = [
      { kind: ClientReleaseActionKind.CancelPairing, ownerId: event.ownerId },
    ];
    if (event.kind === ClientReleaseKind.ActiveReleased) {
      actions.push({ kind: ClientReleaseActionKind.ResetMedia, ownerId: event.ownerId });
      actions.push({ kind: ClientReleaseActionKind.PublishListening, ownerId: event.ownerId });
    }
    return actions;
  }
}
