# Direct commercial runtime SDK dependency

The independent CommercialPlatform project owns `CommercialClient`, Hosted Portal state and the
HTTPS `/v1/runtime/sessions` client. Superconnect consumes its versioned C ABI; it does not copy the
provider, account or payment implementation into an OS adapter or the casting Core.

`source-v2.json` pins the reviewed C1-L2 package source commit/tree, lockfile, public header, ABI
and negotiated Runtime contracts. It separately records the later evidence-only producer
authority commit/tree, direction contract, package evidence and inspection receipt so a rebuilt
binary is never inferred from a documentation update.
`package-set-v2.json` freezes only the two delivered SDK 1.3 packages for the current macOS and
Android Direct slice. `config-successor-v2.json` freezes their exact Production and Sandbox public
trust inputs without a device identity. The adapter injects its own persisted installation ID and
P-256 public-key thumbprint.

The v2 configuration is source-adoption input. Its parse-tested key window is explicitly not an
approved deployment rotation schedule, Production release availability is empty, and no direction
can be unlocked from this configuration alone. The older `*-v1.json` files remain historical inputs
for the already reviewed SDK 1.1/1.2 work; the active package checker selects v2.

Obtain the exact source checkout and package root from the commercial owner. The build does not
fetch a moving branch or publish either repository. The root `rust-toolchain.toml` selects the
compiler. Before a native builder copies or links a delivered package, validate its `build.json`,
actual bytes and required exported symbols with a platform-capable `llvm-nm`:

```sh
bash tools/check-commercial-runtime-sdk-package.sh /path/to/sdk/86b7705 \
  --symbol-tool /path/to/llvm-nm \
  --receipt /path/to/private/inspection.json
```

Use the producer-compatible LLVM 22 `llvm-nm`. The Apple Command Line Tools reader can return a
nonzero result on LLVM 22 Rust bitcode and is therefore rejected rather than treated as partial
symbol evidence.

The frozen package decisions are macOS `apple-universal` and Android `android-arm64` as
`IMPLEMENT`. Windows Direct, HarmonyOS Store, iPadOS and Linux client adoption are `DEFERRED` and
have no SDK 1.3 package in this set. WSL remains a build/test host; it is not Linux client evidence.

```sh
bash tools/build-commercial-runtime-sdk.sh \
  --source /path/to/commercial-platform \
  --target aarch64-apple-darwin \
  --output .build/commercial-runtime-sdk/aarch64-apple-darwin
```

The output contains `include/commercial_sdk.h`, `lib/libcommercial_sdk_ffi.a` and `build.json`
(source, target, compiler and byte hashes). Generated packages and Cargo caches remain ignored.
`SC_COMMERCIAL_RUNTIME_SDK_CARGO_TARGET_DIR` can select an existing owner-approved Cargo cache.
For Android arm64, also pass `--ndk` pointing to the installed NDK version in
`release/TOOLCHAINS.lock.json`; the builder does not download SDKs or toolchains.
Mac C dependencies use `mac/app/Info.plist`'s minimum macOS version, not the build host SDK's
default deployment target. The selected minimum is recorded in `build.json`.
Android uses the native Gradle module's declared `minSdk`, rather than silently requiring a newer
Android release for the SDK's C dependencies.

For the universal Mac application, select `--target apple-universal` and an output such as
`.build/commercial-runtime-sdk/apple-universal`. This builds both pinned target archives, combines
them with the system `lipo`, checks both architectures and records each input archive in
`build.json`. Supply the resulting `lib` and `include` directories to the Mac package through
`SC_MAC_COMMERCIAL_RUNTIME_SDK_LIBRARY_PATH` and `SC_MAC_COMMERCIAL_RUNTIME_SDK_INCLUDE_PATH`.

The numeric C ABI remains v1. SDK 1.3 negotiates Runtime v3 and verifies SC-LICENSE-v2 direction
claims. It adds `sc_commercial_client_verify_cached_license_v2` while retaining all existing
functions and the SDK-owned HTTPS `POST /v1/runtime/sessions` transport. Only the signed effective
`cap` set may authorize a direction; the generic `screen_cast` capability is insufficient.

The synchronous ABI belongs on one native worker, with one handle owner. Native code opens the SDK's
Hosted URL and polls on returning to the foreground. A challenge's `payloadBase64url` is opaque,
not directly signable: pass it, the trusted licence audience and the native SEC1 public key to
`sc_commercial_device_proof_signing_message_v1`, then sign the returned bytes with the existing
P-256 device key. Native code must not reconstruct the proof protocol. Only a locally verified
SC-LICENSE envelope can authorize composition. An access
status, callback or successful email login cannot unlock casting.

Runtime configuration is a separate explicit operator input. Missing or invalid Direct input fails
locked and cannot fall back to the retired service. The static JSON includes exact
`licenseV2Trust` and omits `device`; the adapter injects its persisted installation identity and
P-256 public-key thumbprint before creating the client. New SDK networking uses only
`/v1/runtime/sessions`.

The native operator file uses the SDK C contract's static fields (`contract`, `serviceOrigin`,
`applicationId`, `clientTargetId`, `environment`, `sdk`, `trustedHostedFlowOrigins` and
`licenseV2Trust`), without `device`. Production and Sandbox origins, issuer keys and audiences
are distinct and exact.
Mac selects the explicit `SC_MAC_COMMERCIAL_RUNTIME_CONFIG` path, then Application
Support/Superconnect, then its bundled `Resources/commercial-runtime-config.json`. Package an
operator-supplied file with `SC_MAC_COMMERCIAL_RUNTIME_CONFIG_PATH`; the build never copies a
developer's Application Support configuration implicitly. A configured package requires the SDK.
Android Direct packages the same external file with `-PscCommercialRuntimeConfig=/path/config.json`
and `-PscCommercialRuntimeSdkRoot=/path/sdk-package`. The debug build helper forwards
`SC_COMMERCIAL_RUNTIME_CONFIG_PATH` and `SC_COMMERCIAL_RUNTIME_SDK_ROOT`. Generated assets are
cleared when switching to unconfigured Direct or Store; Store builds reject the Direct input.
Trusted licence issuer/key configuration remains separate.
Mac exposes login/activation, purchase restoration and account management. Android exposes the
same intents; returning from the browser continues the active SDK command rather than creating a
different payment flow.

HarmonyOS AppGallery exposes no Paddle checkout. Its official Store payment work remains deferred,
as do Windows, iPadOS and Linux client adoption.

A package build is local compilation evidence, not payment, signing, deployment or device evidence.
