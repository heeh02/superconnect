# Superconnect for macOS

The standard target includes source and receiver, mirror, extend, primary display and low-latency video.
All features are free. Screen capture needs macOS Screen Recording permission. A new installation
defaults to view only. Returning input requires an explicit choice, Accessibility permission and a
compatible peer. Bluetooth discovery remains opt-in. The standard receiver requires mutual
authentication and uses the windowed, view-only mirror profile. The isolated device lab has
its own identity and test input policy.

## Wired pairing

ADB and HDC are routing mechanisms. TCP traffic, including localhost, uses the same device pairing,
mutual authentication and encrypted records as LAN sessions. Update both peers before using USB.
A peer that omits the authentication challenge cannot connect. On the first connection, confirm
the device on the receiver. The Mac waits up to 85 seconds including TCP setup and the 75-second
confirmation window. The challenge starts a separate 10-second proof budget.

The CLI sender uses H.264 SDR to match video_config v1. `--produce` defaults to view only.
`--allow-control` additionally requires Accessibility and an authenticated, committed intent-v2
remote-control binding. The GUI retains the user's explicit saved input preference.

## Build

Use the pinned Rust toolchain and Xcode on macOS. Create the universal Core archive first, then
assemble the application from the repository root.

```sh
rustup target add --toolchain 1.97.1 aarch64-apple-darwin x86_64-apple-darwin
bash tools/build-mac-core-ffi.sh --universal
zsh mac/build-standard-app.sh
```

The default local output is `~/Desktop/Superconnect.app`. Set `SC_APP_PATH` to a new path ending in
`Superconnect.app` to keep other builds. To reuse a prebuilt universal archive, supply the directory
containing `libsuperconnect_core.a` through `SC_MAC_CORE_FFI_LIBRARY_PATH`. Keep both architecture
slices and their ABI receipts together. For wired HDC support, see [third-party notices](vendor/hdc/README.md).

## Verification

```sh
export SC_MAC_CORE_FFI_LIBRARY_PATH="$(bash tools/build-mac-core-ffi.sh --host)"
bash mac/test-core-active.sh
bash tools/check-mac-product-compositions.sh
```

The native gate checks one GUI product, Rust ABI and authenticated media paths. Local signing is
for development. Distribution still requires an Apple Developer ID signature, a matching signer
fingerprint, profile, entitlements, hardened runtime, secure timestamp and notarization. Keep
the profile, keys and notary credentials outside the repository.
