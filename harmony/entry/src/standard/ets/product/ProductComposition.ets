import type { OptionalMediaAuxiliaryFactory } from 'entry/ets/services/connection/OptionalMediaAuxiliary';
import { UdpMediaAuxiliaryFactory } from './UdpMediaAuxiliary';
import {
  CAPABILITY_MEDIA_RECEIVER, CAPABILITY_PROJECTION_EXTEND, CAPABILITY_PROJECTION_MIRROR,
  CAPABILITY_PROJECTION_PRIMARY, CAPABILITY_TRANSPORT_TCP,
} from 'entry/ets/session/CoreCapabilityContract';
import {
  INTENT_INPUT_REMOTE_CONTROL_BIT, INTENT_INPUT_VIEW_ONLY_BIT, INTENT_ROLE_SINK_BIT,
  INTENT_SINK_WINDOWED_BIT, INTENT_SOURCE_EXTEND_BIT, INTENT_SOURCE_MIRROR_BIT,
  INTENT_SOURCE_PRIMARY_BIT, INTENT_TOPOLOGY_DIRECT_BIT,
  INTENT_TRANSPORT_LOWEST_LATENCY_BIT, INTENT_TRANSPORT_RELIABLE_BIT,
} from 'entry/ets/session/CoreCapabilityIntentV2Contract';
import { ProductCapabilityProfileV2 } from 'entry/ets/session/CapabilityIntentProfileV2WireCodec';

export const HARMONY_PRODUCT_MARKER: string = 'sc_harmony_standard_composition_v1';
export const HARMONY_AUTHENTICATED_RECORD_MARKER: string = 'sc_harmony_authenticated_records_v1';

export function optionalMediaAuxiliaryFactory(): OptionalMediaAuxiliaryFactory | null {
  return new UdpMediaAuxiliaryFactory();
}

export function privateUdpVideoVersion(): number {
  return 2;
}

export function sessionCapabilityAuthorization(): number {
  return CAPABILITY_MEDIA_RECEIVER | CAPABILITY_PROJECTION_EXTEND |
    CAPABILITY_PROJECTION_MIRROR | CAPABILITY_PROJECTION_PRIMARY | CAPABILITY_TRANSPORT_TCP;
}

export function sessionCapabilityIntentProfile(): ProductCapabilityProfileV2 {
  const profile: ProductCapabilityProfileV2 | null = ProductCapabilityProfileV2.create({
    localRoleBits: INTENT_ROLE_SINK_BIT,
    sourceTopologyBits: INTENT_SOURCE_EXTEND_BIT + INTENT_SOURCE_MIRROR_BIT +
      INTENT_SOURCE_PRIMARY_BIT,
    sinkPresentationBits: INTENT_SINK_WINDOWED_BIT,
    inputPolicyBits: INTENT_INPUT_VIEW_ONLY_BIT + INTENT_INPUT_REMOTE_CONTROL_BIT,
    transportPreferenceBits: INTENT_TRANSPORT_RELIABLE_BIT +
      INTENT_TRANSPORT_LOWEST_LATENCY_BIT,
    topologyBits: INTENT_TOPOLOGY_DIRECT_BIT,
  });
  if (profile === null) { throw new Error('invalid standard capability intent product profile'); }
  return profile;
}
