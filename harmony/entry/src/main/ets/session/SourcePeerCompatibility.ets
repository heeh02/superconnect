/** Minimum peer contract required before an initiator authenticates or emits media. */
export function acceptsSourcePeer(acceptedRole: string | undefined,
                                  supportedRoles: string[] | undefined,
                                  frameMetaVersion: number | undefined,
                                  capabilityIntentVersion: number | undefined): boolean {
  return acceptedRole === 'receiver' && supportedRoles !== undefined &&
    supportedRoles.indexOf('receiver') >= 0 && frameMetaVersion !== undefined &&
    frameMetaVersion >= 2 && capabilityIntentVersion === 2;
}
