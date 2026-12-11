/// Unstrippable proof that the product uses the macOS-owned identity and secure credential drivers.
/// The protocol/session core consumes only their value and storage interfaces.
@_cdecl("sc_mac_pairing_platform_marker")
@inline(never)
public func macPairingPlatformCompositionMarker() -> UInt32 {
    [
        String(reflecting: MacPairingRuntimeFactory.self),
        String(reflecting: MacPairingIdentityResolver.self),
        String(reflecting: KeychainPairSecretStore.self),
    ].reduce(0x5041_4952) { seed, name in
        name.utf8.reduce(seed) { ($0 &* 16_777_619) ^ UInt32($1) }
    }
}
