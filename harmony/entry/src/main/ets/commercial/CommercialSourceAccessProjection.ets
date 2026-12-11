import { HarmonyCommercialRuntimeGrant } from './CommercialGrantVerifier';

/** Composition-only projection; commercial grant facts never enter Session or capability codecs. */
export function allDeviceAuthorized(grant: HarmonyCommercialRuntimeGrant | null): boolean {
  return grant === HarmonyCommercialRuntimeGrant.AllDevice;
}
