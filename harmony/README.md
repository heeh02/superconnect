# superconnect — HarmonyOS (Pad) app

Standard receiver and consented screen source. The receiver accepts a supported source over USB
(`hdc fport`) or Wi-Fi LAN,
negotiates caps (`hello_ack`), decodes the active H.264/SDR stream on the hardware
`OH_VideoDecoder` and renders it onto an `XComponent` surface, and sends touch / pen /
keyboard / trackpad input back over the INPUT channel. Launches in a small windowed
preview with an explicit fullscreen action and edge/notification exit. The Source
uses system capture consent, native H.264 and canonical encrypted TCP. Host compilation does not
prove release signing or physical-device behavior.

## Layout (mirrors the Mac app's layering)

```
harmony/                       # a complete, buildable DevEco Studio project
├── build-profile.json5        # one standard bundle identity; signingConfigs:[] (no certs committed)
├── hvigorfile.ts · oh-package.json5 · hvigor/   # build scaffolding
├── AppScope/                  # standard app identity and shared resources
└── entry/src/main/
    ├── module.json5
    ├── ets/
    │   ├── app/AppEnvironment.ets            # real receiver composition root
    │   ├── models/                           # ConnectionStatus · StreamInfo · DisplayMode
    │   ├── services/                         # ConnectionManager · ReceiverConnection · WindowMode · FullscreenNotification
    │   ├── input/                            # InputRouter · KeyboardHandler · GestureController · FrameInputSender
    │   ├── ui/                               # IdleView · WindowedView · ControlPanel · PausedBanner · Theme
    │   ├── protocol/  session/  transport/   # FrameCodec · InputCodec · Session (handshake) · TcpServerTransport
    │   └── pages/Index.ets                   # thin @Entry: XComponent + overlays + state
    ├── cpp/                                  # OH_VideoDecoder (surface mode) + napi bridge (video_decoder.* , napi_init.cpp)
    └── resources/
```

## Build & run (DevEco Studio)

This native **HarmonyOS NEXT** app uses ArkTS, NAPI and the Rust Core. The
[product profile](build-profile.json5) targets **HarmonyOS 6.1.1 (API 24)** and requires
**6.1.0 (API 23)** or later. The [entry profile](entry/build-profile.json5) builds
`arm64-v8a`. Install the HAP with a matching HarmonyOS developer signature and device profile.
Running the Android APK in a compatibility environment does not exercise this app or its
native capture, decoding and display paths.

1. Install **DevEco Studio** + the HarmonyOS SDK (and the **Command Line Tools** for `hdc`).
2. Open this `harmony/` folder in DevEco; run **`ohpm install`** to fetch dependencies.
3. **Signing**: `build-profile.json5` ships with `signingConfigs: []` (no certs committed). In
   **File → Project Structure → Signing Configs**, enable **"Automatically generate signature"**
   to sign with your own Huawei developer identity.
4. Enable **Developer Mode + USB debugging** on the tablet; connect USB; trust the host.
5. **Run** ▶ to install + launch. On the Mac, start the host (the `superconnect.app` menu/window,
   or `tools/sc-loop.sh`); the tablet shows the Mac screen.

CLI build: `hvigorw assembleHap -p product=default -p buildMode=debug`. Hvigor requires the sole
internal product name `default`; the source root, artifact and inspected marker identify the formal
edition as `standard`.
The native CMake target builds the portable Rust core with the `ffi-release` profile for
`aarch64-unknown-linux-ohos` and fails the HAP build if that archive cannot be produced or linked.
The current SC-VIDEO-CONFIG-v1 product wire advertises H.264/SDR only; native HEVC/HDR entry
points remain reserved for a separately evidenced future wire revision.

## Using the app

Open the devices page, select a direction and start receiving or enter the receiver address.
The listener starts only after an explicit request. Confirm new peers, allow screen capture
through the system picker and enable input only for devices you trust. The normal build
includes low-latency rendering where the negotiated transport supports it.

## Formal AppGallery App Pack

The checked-in `harmony/build-profile.json5` is the only base and deliberately has
`signingConfigs: []`. Do not export or hand-edit a second DevEco project profile. Keep the
AppGallery release `.p12`, `.cer` and `.p7b` outside the repository in a current-user `0700`
directory; the `.p12` and `.p7b` must be `0600` or `0400`. Use canonical absolute paths without
symlink ancestors.

Passwords are never accepted in argv or environment variables. The builder reads exactly two
framed printable-ASCII values from stdin: a 4-byte big-endian store-password length and bytes,
followed by a 4-byte big-endian key-password length and bytes, with no trailing data. Feed that
stream directly from a local credential broker or password-manager process; do not save it to a
file or paste it into chat. The non-secret invocation is:

```sh
export SC_HARMONY_RELEASE_SOURCE_SHA=$(git rev-parse HEAD)
export SC_HARMONY_RELEASE_CERTIFICATE=/private/superconnect/release.cer
export SC_HARMONY_RELEASE_PROVISION=/private/superconnect/release.p7b
export SC_HARMONY_RELEASE_STORE=/private/superconnect/release.p12
export SC_HARMONY_RELEASE_KEY_ALIAS=superconnect-release
export SC_HARMONY_RELEASE_EXPECTED_CERT_SHA256=<64-lowercase-hex>
export SC_HARMONY_RELEASE_OUTPUT_DIR=/private/release/superconnect-standard-1.0.0-local-bound
/usr/bin/python3 tools/frame-harmony-release-secrets.py --store-fd 3 --key-fd 4 \
  3< <(/usr/bin/security find-generic-password -w -s superconnect-harmony-store) \
  4< <(/usr/bin/security find-generic-password -w -s superconnect-harmony-key) \
  | ./harmony/build-app-store.sh
```

The example uses two pre-created macOS Keychain generic-password items; only their service names
appear in argv. The adapter owns mutable buffers, strips the Keychain newline, writes the binary
frames to the build pipe, and zeroizes its buffers on every exit.

The builder rejects a dirty tree and requires the requested SHA to be exact `HEAD`. It extracts a
full `git archive` into a private source tree; tracked `build`, `.cxx`, `.hvigor` and `oh_modules`
inputs are forbidden. Root and entry dependencies are explicitly staged from lock-reconciled local
caches with symlinks dereferenced, and their source/staged tree receipts are checked again after the
build. The Rust Core is separately built from clean HEAD and admitted only with its fixed-SHA
`ffi-release` receipt.

The signing materials are opened through retained no-follow directory descriptors and streamed
into a private snapshot. Preflight and Hvigor use only that snapshot. The official profile verifier
requires a currently valid `release`/`app_gallery` profile issued by `app_gallery` for
`com.superconnect.pad`; the external certificate, embedded profile leaf, pinned leaf and PKCS12
private-key entry must match. The PKCS12 helper receives mutable framed secrets only through stdin.
The signing overlay exists only in the private workspace, is never hashed or reported, and is
overwritten and unlinked on every terminal path. Raw Hvigor output is captured to private files,
exact-secret redacted before decoding, then zeroized.

After building, `verify-app` must extract an embedded profile whose raw SHA-256 and official semantic
digest exactly match the snapshot. Only then is one no-replace dossier directory published,
containing the App Pack, sanitized log and `release-build-receipt-v1.json`. The receipt binds clean
source SHA/tree/archive, dependency trees and locks, selected local tool hashes, Core receipt,
public material identities, final artifact/signer and embedded profile. It never contains passwords,
PKCS12 bytes, or an overlay hash.

`harmony/build-app-store.sh` immediately runs the independent verifier after publication. Re-run it
at any later review boundary without signing credentials:

```sh
/usr/bin/python3 tools/verify-harmony-release-dossier.py \
  --dossier /private/release/superconnect-standard-1.0.0-local-bound
```

The verifier requires exactly the App Pack, sanitized log and canonical receipt, recomputes artifact
and log hashes/sizes through no-follow directory descriptors, and rejects extra files, hardlinks,
path escape, schema drift and cross-field identity mismatches.

Without a digest obtained independently from the dossier, its result is
`assurance=INTERNAL_CONSISTENCY`: it does not rerun Huawei signature/profile tools and cannot detect
an attacker who canonically rewrites both bytes and receipt. Preserve the printed `receiptSha256`
through an independent review channel, then bind later review to it:

```sh
/usr/bin/python3 tools/verify-harmony-release-dossier.py \
  --dossier /private/release/superconnect-standard-1.0.0-local-bound \
  --expected-receipt-sha256 <independently-recorded-64-hex-digest>
```

Only that invocation reports `assurance=EXTERNAL_RECEIPT_SHA256_BOUND`; neither assurance is Store
signature, device or submission evidence. Use the verifier from the dossier's exact source
SHA so its exact authority-file schema matches the producing builder.

The dossier is explicitly `LOCAL_BOUND`, `NOT_CLEAN_ROOM` and `NOT_STORE_EVIDENCE` because
DevEco/JBR/SDK families and the host remain externally provisioned. The App Pack is still **not
Store evidence**. AppGallery
must accept that exact App Pack, with physical installation and upgrade evidence.

USB debugging is required only for the HDC wired path. Wireless mode does not use HDC or USB
debugging. The receiver keeps `127.0.0.1:8888` for wired forwarding and, when wireless is enabled,
adds a separate listener on the concrete Wi-Fi IPv4 using the first free port in `8888...8895`.
Wi-Fi toggles, roaming, and DHCP address changes replace only the LAN listener. Both listeners share
one Rust `ScAdmission` owner and one active stream slot. The Rust `ScListenerLifecycle` reducer owns
route start/stop, endpoint generations and retry timing; ArkTS retains only addresses, sockets,
exact-token platform timers, mDNS/BLE/UI effects, pairing UI and owner maps. A same-IP Wi-Fi
replacement is still a new observation generation, while stale bind/timer callbacks are no-ops.

## Cross-language wire format

`protocol/FrameCodec.ets`, `InputCodec.ets`, and `VideoFrameMeta.ets` retain their ArkTS business
API, while their active encode/decode work crosses the thin NAPI bridge into the shared Rust v1 C
ABI. Wire, admission and listener policy are Rust-only; their old ArkTS implementations have been
deleted. Headless platform fixtures use non-protocol shims where they only need to exercise local
scheduling. The product HAP gate rejects all legacy oracle markers.

`services/wireless/AuthCrypto.ets` owns only Harmony platform entropy, ephemeral private-scalar and
Base64 helpers. Proofs, public-key derivation, ECDH/HKDF and AES-GCM cross the active Rust auth_v1
NAPI seam. The unused cryptoFramework compatibility oracle has been deleted; the standard HAP gate
continues to reject its former class and algorithm markers so that it cannot re-enter a product.

Capability intent v2 is active on the receiver path when both peers advertise version 2. ArkTS
strictly handles the product-to-peer profile and CONTROL envelopes; the Rust v2 reducer owns
offer/selection/commit and must produce the connected binding before Session can become Ready.
Missing or non-2 peers use v1, while malformed, duplicate, mixed, stale or inconsistent selected-v2
input fails closed. The former production shadow bridge is removed and both HAPs reject its symbols.

Receiver lifecycle conformance is checked from the repository root with `./tools/check-lifecycle.sh`.
It replays shared admission traces through the Rust ABI, checks the active listener ABI records,
stale timer replacement and missing-NAPI fail-closed behavior; it
does not replace the real-device matrix in `docs/CONNECTION-RELIABILITY.md`.

The Standard Source product now uses `SourceConnectionOwner.ets`, `SourceCaptureNapi.cpp` and
the native H.264 encoder, exposed through an authorized explicit Source entry. Artifact gates
reject the retired always-failing placeholder. Source recovery work remains partial until its
real consumers, native build and tests are integrated; a new bridge alone does not prove recovery.
