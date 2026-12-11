/** Numeric values and bit positions are frozen by superconnect_capability.h v1. */
export const CORE_CAPABILITY_NEGOTIATION_VERSION: number = 1;
export const CAPABILITY_MEDIA_HOST: number = 1 << 0;
export const CAPABILITY_MEDIA_RECEIVER: number = 1 << 1;
export const CAPABILITY_PROJECTION_EXTEND: number = 1 << 8;
export const CAPABILITY_PROJECTION_MIRROR: number = 1 << 9;
export const CAPABILITY_PROJECTION_PRIMARY: number = 1 << 10;
export const CAPABILITY_TRANSPORT_TCP: number = 1 << 16;
export const CAPABILITY_KNOWN_MASK: number = CAPABILITY_MEDIA_HOST | CAPABILITY_MEDIA_RECEIVER |
  CAPABILITY_PROJECTION_EXTEND | CAPABILITY_PROJECTION_MIRROR |
  CAPABILITY_PROJECTION_PRIMARY | CAPABILITY_TRANSPORT_TCP;

export enum CoreCapabilitySide { Offerer = 1, Selector = 2 }
export enum CoreCapabilityRole { Host = 1, Receiver = 2 }
export enum CoreCapabilityProjection { Extend = 1, Mirror = 2, Primary = 3 }
export enum CoreCapabilityTransport { Tcp = 1 }
export enum CoreCapabilityMessageKind { Offer = 1, Selection = 2, Commit = 3 }
export enum CoreCapabilityEventKind { PeerHello = 1, Offer = 2, Selection = 3, Commit = 4 }
export enum CoreCapabilityEffectKind {
  SendOffer = 1, SendSelection = 2, SendCommit = 3, Committed = 4,
  Connected = 5, Rejected = 6, Fatal = 7,
}
export enum CoreCapabilityReason {
  None = 0, OutOfOrder = 1, StaleGeneration = 2, UnsupportedVersion = 3,
  UnsupportedCapability = 4, RoleMismatch = 5, ProjectionMismatch = 6,
  CommitMismatch = 7,
}

export interface CoreCapabilityConfig {
  generation: number;
  authorizedCapabilities: number;
  side: CoreCapabilitySide;
  localRole: CoreCapabilityRole;
  desiredPeerRole: CoreCapabilityRole;
  projection: CoreCapabilityProjection;
  transport: CoreCapabilityTransport;
}

export interface CoreCapabilityMessage {
  kind: CoreCapabilityMessageKind;
  generation: number;
  version: number;
  capabilities: number;
  offererRole: CoreCapabilityRole;
  selectorRole: CoreCapabilityRole;
  projection: CoreCapabilityProjection;
  transport: CoreCapabilityTransport;
}

export interface CoreCapabilityEvent {
  kind: CoreCapabilityEventKind;
  peerVersion?: number;
  message?: CoreCapabilityMessage;
}

export interface CoreCapabilityBinding {
  localRole: CoreCapabilityRole;
  peerRole: CoreCapabilityRole;
  projection: CoreCapabilityProjection;
  transport: CoreCapabilityTransport;
  negotiated: boolean;
}

export interface CoreCapabilityEffect {
  kind: CoreCapabilityEffectKind;
  reason: CoreCapabilityReason;
  message?: CoreCapabilityMessage;
  binding?: CoreCapabilityBinding;
}

export interface CoreCapabilitySnapshot {
  generation: number;
  authorizedCapabilities: number;
  hasBinding: boolean;
  binding?: CoreCapabilityBinding;
}

export function projectionCapability(projection: CoreCapabilityProjection): number {
  if (projection === CoreCapabilityProjection.Extend) { return CAPABILITY_PROJECTION_EXTEND; }
  if (projection === CoreCapabilityProjection.Mirror) { return CAPABILITY_PROJECTION_MIRROR; }
  return CAPABILITY_PROJECTION_PRIMARY;
}
