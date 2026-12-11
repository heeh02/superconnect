/** Frozen numeric contract from superconnect_capability_intent_v2.h. */
export const CAPABILITY_INTENT_V2_VERSION: number = 2;
export const INTENT_ROLE_SOURCE_BIT: number = 2 ** 0;
export const INTENT_ROLE_SINK_BIT: number = 2 ** 1;
export const INTENT_ROLE_RELAY_BIT: number = 2 ** 2;
export const INTENT_SOURCE_EXTEND_BIT: number = 2 ** 8;
export const INTENT_SOURCE_MIRROR_BIT: number = 2 ** 9;
export const INTENT_SOURCE_PRIMARY_BIT: number = 2 ** 10;
export const INTENT_SOURCE_APPLICATION_BIT: number = 2 ** 11;
export const INTENT_SINK_WINDOWED_BIT: number = 2 ** 16;
export const INTENT_SINK_FULLSCREEN_BIT: number = 2 ** 17;
export const INTENT_SINK_PIP_BIT: number = 2 ** 18;
export const INTENT_INPUT_VIEW_ONLY_BIT: number = 2 ** 24;
export const INTENT_INPUT_REMOTE_CONTROL_BIT: number = 2 ** 25;
export const INTENT_INPUT_REQUEST_CONTROL_BIT: number = 2 ** 26;
export const INTENT_TRANSPORT_RELIABLE_BIT: number = 2 ** 32;
export const INTENT_TRANSPORT_LOWEST_LATENCY_BIT: number = 2 ** 33;
export const INTENT_TRANSPORT_AUTOMATIC_BIT: number = 2 ** 34;
export const INTENT_TOPOLOGY_DIRECT_BIT: number = 2 ** 40;
export const INTENT_TOPOLOGY_LOCAL_MULTI_PEER_BIT: number = 2 ** 41;
export const INTENT_TOPOLOGY_RELAYED_BIT: number = 2 ** 42;

// Addition is intentional: ArkTS/JavaScript bitwise operators truncate Numbers to 32 bits.
export const INTENT_ROLE_MASK: number = INTENT_ROLE_SOURCE_BIT + INTENT_ROLE_SINK_BIT +
  INTENT_ROLE_RELAY_BIT;
export const INTENT_SOURCE_MASK: number = INTENT_SOURCE_EXTEND_BIT + INTENT_SOURCE_MIRROR_BIT +
  INTENT_SOURCE_PRIMARY_BIT + INTENT_SOURCE_APPLICATION_BIT;
export const INTENT_SINK_MASK: number = INTENT_SINK_WINDOWED_BIT + INTENT_SINK_FULLSCREEN_BIT +
  INTENT_SINK_PIP_BIT;
export const INTENT_INPUT_MASK: number = INTENT_INPUT_VIEW_ONLY_BIT +
  INTENT_INPUT_REMOTE_CONTROL_BIT + INTENT_INPUT_REQUEST_CONTROL_BIT;
export const INTENT_TRANSPORT_MASK: number = INTENT_TRANSPORT_RELIABLE_BIT +
  INTENT_TRANSPORT_LOWEST_LATENCY_BIT + INTENT_TRANSPORT_AUTOMATIC_BIT;
export const INTENT_TOPOLOGY_MASK: number = INTENT_TOPOLOGY_DIRECT_BIT +
  INTENT_TOPOLOGY_LOCAL_MULTI_PEER_BIT + INTENT_TOPOLOGY_RELAYED_BIT;
export const INTENT_KNOWN_MASK: number = INTENT_ROLE_MASK + INTENT_SOURCE_MASK +
  INTENT_SINK_MASK + INTENT_INPUT_MASK + INTENT_TRANSPORT_MASK + INTENT_TOPOLOGY_MASK;

export enum CoreIntentV2Side { Offerer = 1, Selector = 2 }
export enum CoreIntentV2Role { Source = 1, Sink = 2, Relay = 3 }
export enum CoreIntentV2Source { Extend = 1, Mirror = 2, Primary = 3, Application = 4 }
export enum CoreIntentV2Sink { Windowed = 1, Fullscreen = 2, PictureInPicture = 3 }
export enum CoreIntentV2Input { ViewOnly = 1, RemoteControl = 2, RequestControl = 3 }
export enum CoreIntentV2Transport { Reliable = 1, LowestLatency = 2, Automatic = 3 }
export enum CoreIntentV2Topology { Direct = 1, LocalMultiPeer = 2, Relayed = 3 }
export enum CoreIntentV2MessageKind { Offer = 1, Selection = 2, Commit = 3 }
export enum CoreIntentV2EventKind { PeerHello = 1, Offer = 2, Selection = 3, Commit = 4 }
export enum CoreIntentV2EffectKind {
  SendOffer = 1, SendSelection = 2, SendCommit = 3, Committed = 4,
  Connected = 5, Rejected = 6, Fatal = 7,
}
export enum CoreIntentV2Reason {
  None = 0, OutOfOrder = 1, StaleGeneration = 2, UnsupportedVersion = 3,
  RoleMismatch = 4, ProjectionMismatch = 5, TransportMismatch = 6,
  IntentMismatch = 7, CommitMismatch = 8, LegacyIntentMismatch = 9,
}

export interface CoreIntentV2Resolved {
  localRole: CoreIntentV2Role;
  sourceTopology: CoreIntentV2Source;
  sinkPresentation: CoreIntentV2Sink;
  inputPolicy: CoreIntentV2Input;
  transportPreference: CoreIntentV2Transport;
  topology: CoreIntentV2Topology;
}

export interface CoreIntentV2Config extends CoreIntentV2Resolved {
  generation: number;
  productCapabilities: number;
  peerCapabilities: number;
  side: CoreIntentV2Side;
  desiredPeerRole: CoreIntentV2Role;
}

export interface CoreIntentV2Message extends CoreIntentV2Resolved {
  kind: CoreIntentV2MessageKind;
  generation: number;
  version: number;
  offererRole: CoreIntentV2Role;
  selectorRole: CoreIntentV2Role;
  projection: CoreIntentV2Source;
  transport: CoreIntentV2Transport;
}

export interface CoreIntentV2Event {
  kind: CoreIntentV2EventKind;
  peerVersion?: number;
  message?: CoreIntentV2Message;
}

export interface CoreIntentV2Binding extends CoreIntentV2Resolved {
  peerRole: CoreIntentV2Role;
  negotiated: boolean;
}

export interface CoreIntentV2Effect {
  kind: CoreIntentV2EffectKind;
  reason: CoreIntentV2Reason;
  message?: CoreIntentV2Message;
  binding?: CoreIntentV2Binding;
}

export interface CoreIntentV2Snapshot extends CoreIntentV2Resolved {
  generation: number;
  productCapabilities: number;
  peerCapabilities: number;
  side: CoreIntentV2Side;
  desiredPeerRole: CoreIntentV2Role;
  hasBinding: boolean;
  binding?: CoreIntentV2Binding;
}
