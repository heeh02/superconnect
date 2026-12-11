# macOS build inputs

`build-app.sh` assembles the Standard app from prebuilt inputs. It does not build the Rust Core,
commercial verifier, or Direct Runtime SDK on the Mac.

Build the arm64 and x86_64 Rust archive slices on the designated server. They may be combined with
Apple's `lipo -create` during native Mac packaging; this does not compile Rust on the Mac. Provide
the resulting universal archive directories:

```sh
lipo -create /path/to/server/core-arm64/libsuperconnect_core.a \
  /path/to/server/core-x86_64/libsuperconnect_core.a \
  -output /path/to/server/core-ffi/apple-universal/ffi-release/libsuperconnect_core.a
lipo -create /path/to/server/commercial-arm64/libsuperconnect_commercial.a \
  /path/to/server/commercial-x86_64/libsuperconnect_commercial.a \
  -output /path/to/server/commercial-ffi/apple-universal/ffi-release/libsuperconnect_commercial.a
export SC_MAC_CORE_FFI_LIBRARY_PATH=/path/to/server/core-ffi/apple-universal/ffi-release
export SC_MAC_COMMERCIAL_FFI_LIBRARY_PATH=/path/to/server/commercial-ffi/apple-universal/ffi-release
```

Create the output directories first and retain each server slice's source/ABI receipt and hash.

The directories must contain regular `libsuperconnect_core.a` and
`libsuperconnect_commercial.a` files. If the variables are unset, the app builder checks its existing
universal defaults under `.build/core-ffi/apple-universal/ffi-release` and
`.build/commercial-ffi/apple-universal/ffi-release`; it reports the missing input instead of
starting a Rust build.

For the optional Direct Runtime SDK, provide its prebuilt `lib` and `include` directories (and the
adjacent `build.json`) with `SC_MAC_COMMERCIAL_RUNTIME_SDK_LIBRARY_PATH` and
`SC_MAC_COMMERCIAL_RUNTIME_SDK_INCLUDE_PATH`. `SC_MAC_COMMERCIAL_RUNTIME_SDK_SOURCE` is rejected
because selecting a source would invoke a local Rust build. Standard identity, signing, permissions,
and commercial composition rules remain unchanged.

Linking the Direct Runtime SDK requires an Apple-authorized product identity, even when its operator
file will be selected later from Application Support. Supply the matching product-isolated
entitlement plist through `SC_CODESIGN_ENTITLEMENTS` and its regular provisioning profile through
`SC_MAC_PROVISIONING_PROFILE_PATH`. The entitlement plist must claim the profile's exact
`<TeamIdentifier>.com.superconnect.mac` application identifier and matching team identifier, without
adding a shared Keychain group. The builder embeds the profile and rejects an expired, non-macOS,
mismatched, or wrong-signer profile before accepting the artifact. Ad-hoc and self-signed Runtime
configuration builds fail closed; they cannot persist the Data Protection Keychain device identity.

The build-script regression fixture is `tools/tests/check-mac-server-archive-inputs-fixture.sh`; run
it on a Linux/WSL host. It uses a private stub repository and never invokes codesign or
packages an app.
