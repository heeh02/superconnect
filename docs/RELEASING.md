# Releasing the one Superconnect Standard product family

This procedure governs Standard paid releases. The 2026-09-23 FOSS-P1 exception in PROPOSAL governs
one free open-source compatibility preview; its source/export, security, signing and device checks
remain mandatory, while paid-provider/Store admission is not its prerequisite. No internal-root
binary or relabelled old release is permitted. Every paid Store artifact belongs to
the same `standard` family and starts with no casting access. CNY 28.00 purchases issue the
`supporter` grant; CNY 68.00 purchases issue the inheriting `all-device` grant. CNY 666.00 is a
separate requirement-review service and never a release entitlement. The matching Mac sender is a
signed companion, not another paid or free edition.

Pricing amendment 2026-09-10: Paddle is the selected direct-payment provider, with new CNY 28/68
offers and the unchanged separate CNY 666 service. Alipay/WeChat are deferred. Machine contracts,
Store/provider price IDs and validators must be migrated by the payment owner before new-price
release admission. This procedure states the new target, not that those changes have executed;
old real receipts/price observations and valid purchase restoration must remain intact.
Direction amendment 2026-09-14: release claims and actual grant projection must also match
[MONETIZATION section 2](MONETIZATION.md#2-三个档位的真实边界). A correct 28/68 price or signed
token alone does not prove the desktop-to-mobile restriction or four-platform interoperability.

The checked-in release-manifest v2 fixtures still encode the retired single-CNY-6 paid-download
model. They remain useful negative migration fixtures but **cannot create a current signed
candidate**. Production binders use v3: the fail-closed validator binds the commercial contract,
exact one-time Store product, platform inspection receipt, target Core ABI identities and
SC-SECURE-CONNECTION-v1. Release remains blocked until the exact Store price point is verified; the
validator deliberately refuses a real manifest while the machine authority says
`pricePointStatus=UNVERIFIED`. A `VERIFIED` status is also insufficient by itself: the authority
must carry separate nonzero ¥28 and ¥68 observation SHA-256 values, and each v3 release manifest
binds the digest for its exact grant.

## Local-only gate execution

GitHub Actions and GitHub-hosted runners are not release entrypoints for this repository. Run every
gate on an owned machine through `tools/gates/run`. On macOS the runner fills only missing local
toolchain variables from the supported Android Studio, Android SDK and DevEco layouts. Explicit
values always win. The discovered Android SDK must contain the exact SDK 35, build-tools 35.0.0,
NDK 27.2.12479018 and CMake 3.22.1 paths; the host `org.json:json:20240303` jar is accepted only when
its SHA-256 equals the checked-in Gradle verification metadata. Discovery performs no download,
network request, subprocess launch or GitHub dispatch.

The required `local-governance-contracts` integration gate executes every governance, release,
submission and portable artifact fixture retained in the inert workflow reference. A source test
may not keep `ci:script-run` as its only execution edge; the local script and workflow fixture fail
closed when their command sets drift.

The private-review push scripts under tools/git apply only to the separate operator checkout.
Public contributors use the workflow in CONTRIBUTING.md. The release checks below need
operator-supplied provenance, signing and device records.

Create the external output parent and run the exact clean SHA locally:

```bash
mkdir -p /private/superconnect-evidence/integration
tools/gates/run diagnostic \
  --source-sha "$(git rev-parse HEAD)" \
  --output /private/superconnect-evidence/integration/result \
  --stage integration
```

An automatically discovered external Kotlin/JDK/SDK remains an external toolchain input, not a
byte-pinned release dependency. Formal artifact evidence must still record the exact toolchain
identity emitted by the platform builder. `LOCAL_EXECUTED` or `SELF_REPORTED` gate receipts do not
become CI, signed-artifact, device or Store evidence.

## What counts as a release

A complete source revision may produce the following immutable Standard release objects:

- one notarized Developer-ID Mac `Superconnect.app`, bundle `com.superconnect.mac`, role `sender`;
- one release-profile-signed HarmonyOS Standard HAP/App Pack, bundle `com.superconnect.pad`, role
  `receiver`;
- one release-signed Android APK, package `com.superconnect.receiver`;
- one App Store Connect iPadOS IPA, bundle `com.superconnect.ipad`;
- one signed Windows MSIX containing the inspected Standard `superconnect.exe`;
- `edition=standard`, commercial contract identity, exact Store product ID and either the verified
  `supporter` or `all-device` grant in every storefront release object;
- the exact signer fingerprints, content hashes, source commit, product version, platform-native
  build and release-set `releaseBuild`, product markers,
  capabilities, Core ABI and `SC-AUTH-v1` / `SC-RECORD-v1` compatibility.

The `superconnect.release-manifest` v3 contract is the immutable compatibility receipt for
one storefront artifact, its exact purchased grant and the exact Mac companion. `appgallery`
accepts Android or HarmonyOS, `app-store` accepts iPadOS and `microsoft-store` accepts Windows; a
manifest cannot relabel platforms, Stores or a ¥28 receipt as ¥68. Each Store flight ID,
Store-returned artifact identity, product ID, signer and device evidence must be archived before the
storefront can be marked ready.

An unsigned/debug HAP, ad-hoc/self-signed Mac app, dirty build, host test, locally edited manifest,
or source-only composition check is not a release artifact.

## 1. Prepare a clean source revision

All release binders require a clean worktree, including untracked files. Commit the reviewed source
and tag the intended revision only after all gates pass. The following shows the required v3
commercial identity; remaining v2 binders must reject it until their migration is complete:

```json
{
  "artifacts": [],
  "commercial": {
    "currency": "CNY",
    "edition": "standard",
    "contractId": "SC-COMMERCIAL-OFFERINGS-v1",
    "grant": "supporter",
    "listingId": "STOREFRONT_LISTING_ID",
    "offerId": "CURRENT_SUPPORTER_OFFER_ID",
    "platform": "harmonyos",
    "priceMinor": 2800,
    "priceObservationSha256": "STORE_PRICE_OBSERVATION_SHA256",
    "productId": "PROVIDER_CONFIRMED_SUPPORTER_PRODUCT_ID",
    "salesModel": "one-time-digital-grant",
    "storefront": "appgallery"
  },
  "compatibility": {
    "companionCompatibilityId": "sc-core1-frame1-auth1-record1-cap1",
    "coreAbi": 1,
    "secureConnection": "SC-SECURE-CONNECTION-v1",
    "protocol": {
      "auth": "SC-AUTH-v1",
      "capability": 1,
      "frame": 1,
      "record": "SC-RECORD-v1"
    }
  },
  "release": {
    "build": "1",
    "createdAtUtc": "YYYY-MM-DDTHH:MM:SSZ",
    "dirty": false,
    "gitSha": "FULL_CLEAN_HEAD_SHA",
    "id": "superconnect-1.0.0-1",
    "version": "1.0.0"
  }
}
```

Use `appgallery`, `app-store` or `microsoft-store` for the listing being bound. `all-device` uses
`priceMinor=6800` and its own provider-confirmed product ID. The placeholder IDs above must be
resolved from the migrated machine contract, not invented or renamed by price alone; the sample
is not an executable release draft until then. Version/build must match
`mac/app/product-identities.conf` and the selected artifact. Price and listing identity are release
metadata; they never enter the Rust core or wire protocol.

## 2. Build, sign, notarize, and bind the Mac companion

Use an Apple Developer ID Application identity, not `-` and not the local Superconnect self-signed
certificate. The expected SHA-256 is the DER leaf certificate fingerprint, and the output ZIP path
must not exist:

```bash
SC_MAC_DEVELOPER_ID_APPLICATION='Developer ID Application: LEGAL NAME (TEAMID)' \
SC_MAC_NOTARY_KEYCHAIN_PROFILE=superconnect-notary \
SC_MAC_EXPECTED_SIGNER_SHA256=MAC_LEAF_CERT_SHA256 \
SC_MAC_NOTARIZED_OUTPUT=/private/release-input/Superconnect-1.0.0-macos.zip \
  mac/build-notarized-companion.sh
```

The formal builder requires a clean worktree and an installed matching Developer ID identity. It
creates a private pre-staple upload ZIP, waits for an exact `Accepted` notary result, staples the
app, runs `codesign`, the product identity gate, `stapler validate` and Gatekeeper, then creates a
new ZIP from the stapled app. It extracts and re-verifies that ZIP before publishing it without
replacement. `mac/build-standard-app.sh --dist` alone produces only the private upload archive; it
is deliberately labelled as not public.

Extract the final ZIP with `ditto`, then create the content-addressed Mac base from that independently
verified app:

```bash
mkdir /private/release-input/mac-notarized
ditto -x -k /private/release-input/Superconnect-1.0.0-macos.zip \
  /private/release-input/mac-notarized

python3 tools/mac_release_manifest_v3.py \
  --base-draft /private/release-set/empty-standard-v3.json \
  --standard-app /private/release-input/mac-notarized/Superconnect.app \
  --expected-signer-sha256 MAC_LEAF_CERT_SHA256 \
  --output /private/release-set/mac-standard-base-v3.json
```

The v3 Mac binder requires a clean matching HEAD, a verified exact Store price point in the selected
commercial draft, exact Standard plist/capabilities, canonical Rust and
record ABIs, a Developer ID signature, pinned certificate, Gatekeeper acceptance and a stapled
notarization ticket. It copies the app to
`artifacts/macos/superconnect-standard-<tree-sha256>.app`, re-runs every check on that copy, and
publishes both a canonical content-addressed inspection receipt and the base atomically without
replacement. It cannot consume or emit Free/VIP or subscription metadata. The HarmonyOS, Android,
Windows and iPadOS v3 binders below consume this exact Mac base; each Store platform uses a separate
commercial draft and release set.

## 3. Build and bind the HarmonyOS paid product

Keep all secrets outside Git. The private signing directory must contain the release `.p12`, public
certificate and the bundle-bound AppGallery release `.p7b` profile. Build exactly the `default`
Hvigor product through the framed-stdin entrypoint; password argv and environment variables are
forbidden:

```sh
/usr/bin/python3 tools/frame-harmony-release-secrets.py --store-fd 3 --key-fd 4 \
  3< <(/usr/bin/security find-generic-password -w -s superconnect-harmony-store) \
  4< <(/usr/bin/security find-generic-password -w -s superconnect-harmony-key) \
  | harmony/build-app-store.sh
```

The required non-secret `SC_HARMONY_RELEASE_*` paths, exact SHA, alias and pinned leaf are documented
in `harmony/README.md`. The entrypoint publishes one private three-file dossier and immediately runs
an independent no-follow verifier. Re-run that read-only verifier before using the App Pack in any
release-set binder:

```sh
python3 tools/verify-harmony-release-dossier.py --dossier /private/release/harmony-local-bound
```

That unanchored result is only `INTERNAL_CONSISTENCY`: it checks the exact three-file closure and
receipt bindings but neither reruns Huawei platform verification nor detects a fully canonical
receipt rewrite. Record the printed `receiptSha256` through an independent channel and require it in
the later review with `--expected-receipt-sha256`; only then is the dossier
`EXTERNAL_RECEIPT_SHA256_BOUND`. Both states remain local-bound and are not Store/device evidence.

Then bind the verified App Pack to the Mac base:

```bash
python3 tools/harmony_release_manifest_v3.py \
  --base-draft /private/release-set/mac-standard-base-v3.json \
  --standard-artifact /private/release/harmony-local-bound/superconnect-standard-<sha>.app \
  --expected-signer-sha256 HARMONY_LEAF_CERT_SHA256 \
  --output /private/release-set/release-manifest-v3.json

python3 tools/release_manifest_v3.py verify \
  /private/release-set/release-manifest-v3.json
```

The dossier verifier independently enforces canonical receipt/schema, exact three-file closure,
artifact/log hash and size, source/Core/profile/material cross-bindings and private regular-file
identity. The Harmony binder then verifies the official signature/profile, exact bundle/version/build, release
mode, Standard ArkTS product marker, Rust Core exports, four capability codecs, eight record NAPI
routes, `SC-RECORD-v1` exports and the absence of retired Free/VIP/parser shadows. It copies and
re-opens the content-addressed artifact, creates a canonical inspection receipt, binds the current
OHOS full Core ABI identity and re-verifies the entire release set before create-only publication of
the final v3 manifest.

## 4. Build the Android AppGallery paid artifact

Use the checked-in Gradle 8.9 wrapper with strict dependency verification. Provision the stable
release key (or a separately registered upload key when Huawei App Signing owns the distribution
key) through the gitignored `android/keystore.properties` contract:

```bash
./android/gradlew --dependency-verification strict -p android \
  :app:assembleStandardRelease
```

The Gradle graph runs `validateReleaseSigning` and refuses missing, partial or debug signing
material. Reinspect the resulting APK with `apksigner` and the Standard composition gate before the
release orchestrator copies it into a content-addressed release set. `android/build-apk.sh` is a
developer-only debug helper and is forbidden as a release authority. If AppGallery re-signs the
upload, download that exact Store APK and treat its signer/hash as the device artifact; the upload
APK alone is not Store evidence. See `android/sign-release.md`.

Create an Android-specific empty v3 draft (`platform=android`) and bind the same notarized Mac
companion before adding the signed APK:

```bash
python3 tools/mac_release_manifest_v3.py \
  --base-draft /private/release-set/android/empty-standard-v3.json \
  --standard-app /private/release-input/mac-notarized/Superconnect.app \
  --expected-signer-sha256 MAC_LEAF_CERT_SHA256 \
  --output /private/release-set/android/mac-standard-base-v3.json

python3 tools/android_release_manifest_v3.py \
  --base-draft /private/release-set/android/mac-standard-base-v3.json \
  --standard-apk android/app/build/outputs/apk/standard/release/app-standard-release.apk \
  --expected-signer-sha256 ANDROID_RELEASE_LEAF_SHA256 \
  --output /private/release-set/android/release-manifest-v3.json
```

The Android v3 inspector requires one pinned APK signer and APK Signature Scheme v2 or v3, rejects
debug/wrong-package artifacts, executes the complete Standard source+receiver composition gate,
and verifies the exact arm64 Core member. Its artifact `build` remains the real Android
`versionCode` (`1000003` currently), while `releaseBuild` binds the cross-platform release-set build
(`1` currently); neither value may be relabelled to imitate another platform.

For the Harmony App Pack, never export a private DevEco `build-profile.json5`. Use
`harmony/build-app-store.sh` with the framed-stdin credential flow documented in
`harmony/README.md`; password argv/environment inputs are forbidden. The builder uses an exact clean
HEAD archive, lock-bound no-symlink dependency stages and no-follow material snapshots. Its signing
overlay is zeroized in private temporary storage and has no persistent hash/oracle. Post-sign
verification binds the embedded profile's raw and semantic identities back to the snapshot. The
published dossier remains `LOCAL_BOUND/NOT_CLEAN_ROOM/NOT_STORE_EVIDENCE`, not formal Store proof.

## 5. Build the iPadOS App Store candidate

Install the Rust device and Apple Silicon simulator targets, then build and platform-verify both
canonical archives with `ipados/build-core-archives.sh`. Use the printed physical-device archive
for the formal build; a simulator or macOS archive is rejected. Copy
`ipados/store/ExportOptions-AppStore.example.plist` outside Git and fill in the real team ID:

```bash
SC_IPADOS_CORE_ARCHIVE=/private/ipados/libsuperconnect_core.a \
SC_IPADOS_CORE_RECEIPT=/private/ipados/core-ffi-receipt-v1.json \
SC_IPADOS_CORE_ABI_MANIFEST=/private/ipados/core-abi-manifest-v1.json \
SC_IPADOS_COMMERCIAL_ARCHIVE=/private/ipados/libsuperconnect_commercial.a \
SC_IPADOS_DEVELOPMENT_TEAM=APPLE_TEAM_ID \
SC_IPADOS_EXPECTED_TEAM_ID=APPLE_TEAM_ID \
SC_IPADOS_EXPECTED_CERT_SHA256=APPLE_DISTRIBUTION_CERT_SHA256 \
SC_IPADOS_OUTPUT_IPA=/private/release-input/SuperconnectIPad.ipa \
  ipados/build-app-store.sh /private/ipados/ExportOptions.plist
```

The builder first verifies the clean-source Core receipt against the current commit/tree, Cargo
manifest and lock, toolchain locks, complete canonical ABI manifest, private archive ABI marker,
exact global Core symbols, target architecture and archive hash. Only `ffi-release` archives can
receive this receipt. They are compiled from an isolated clean-HEAD snapshot whose selected Core,
ABI, generator and builder inputs have a content-addressed identity; dirty builds cannot later be
relabelled as clean. `dev-ffi` archives are diagnostic. It then archives the sole Standard target, exports with
the App Store Connect method, checks the archive team and the exported Apple Distribution leaf
certificate, profile, application/team entitlements and `get-task-allow=false`. The exported
device Mach-O must be arm64, retain the required canonical Rust ABI symbols and contain neither the
unfinished iPad source/discovery adapters nor retired tier/paywall markers. The script then
publishes without replacement and prints the final SHA-256. TestFlight processing and the build
selected in App Store Connect are separate evidence.

Create a separate empty v3 draft whose `storefront` is `app-store` and `platform` is `ipados`, bind
the same notarized Mac companion with `mac_release_manifest_v3.py`, then bind the verified IPA
without relabelling its native `CFBundleVersion` as the cross-platform release build:

```bash
python3 tools/mac_release_manifest_v3.py \
  --base-draft /private/release-set/ipados/empty-standard-v3.json \
  --standard-app /private/release-input/mac-notarized/Superconnect.app \
  --expected-signer-sha256 MAC_LEAF_CERT_SHA256 \
  --output /private/release-set/ipados/mac-standard-base-v3.json

python3 tools/ipados_release_manifest_v3.py \
  --base-draft /private/release-set/ipados/mac-standard-base-v3.json \
  --standard-ipa /private/release-input/SuperconnectIPad.ipa \
  --expected-team-id APPLE_TEAM_ID \
  --expected-version 1.0.0 --expected-build 1 \
  --expected-certificate-sha256 APPLE_DISTRIBUTION_CERT_SHA256 \
  --output /private/release-set/ipados/release-manifest-v3.json
```

The binder preflights the IPA ZIP member graph, rejects traversal, encryption and symlinks, re-runs
the App Store signature/profile/Core-symbol inspector on the source and content-addressed copy, and
publishes a canonical inspection receipt and manifest only if all repeated identities and hashes
remain equal. The manifest binds the generated `aarch64-apple-ios` full Core ABI identity and keeps
the native iPadOS build and release-set build as separate fields.

## 6. Build the direct Windows artifact; keep Microsoft Store optional

The first Windows paid release follows the commercial authority's
`trusted-signed-direct-download` route. It requires a production Authenticode-signed installer, an
approved direct-checkout provider, SC-EMAIL-ACTIVATION-v1 account proof, server-side payment
verification, device proof and a separately signed grant. Email verification alone never unlocks
casting. Its signed evidence uses two owned hosts: Windows runs the official reinspection and
`windows/create-host-reinspection-attestation.ps1` signs the exact source, release manifest, MSIX,
native inspection receipt, signer and inspector digest with an enrolled host Ed25519 key. The Mac
gate separately reinspects the notarized companion and accepts the Windows result only after
checking that attestation against `qa/gates/trust/windows-hosts-v1.json`. Until a host key is
enrolled and the production provider, trusted signing certificate and Windows-device evidence
exist, direct Windows release remains `BLOCKED`.

The Microsoft Store/MSIX flow below is retained as an optional post-launch distribution path. Its
unverified listing, product IDs and Partner Center evidence do not block the direct Windows launch,
and must not be used as evidence that the direct checkout path executed.

Reserve the Partner Center identity, sign the physical Standard EXE, retain its trusted link map and
run `windows/build-store-msix.ps1` with the matching certificate subject, SHA-1 thumbprint and pinned
certificate SHA-256. The command and asset contract are documented in `windows/README.md`.

The builder re-runs the signed PE/Core ABI contract and hidden raw Core observer, creates the
full-trust manifest, signs the MSIX, unpacks it to bind the exact EXE and Store identity, and
publishes the MSIX together with a canonical inspection receipt without replacement. Its required
`SourceGitSha` and `InspectionReceiptOutput` arguments bind those two files to the exact source.
The ephemeral certificate used by Windows CI is a pipeline fixture only; a Partner Center flight
and Store installation are still required.

Create a Windows-specific empty v3 draft and Mac base, then bind the Windows-native receipt without
attempting to emulate Authenticode verification on macOS:

```bash
python3 tools/mac_release_manifest_v3.py \
  --base-draft /private/release-set/windows/empty-standard-v3.json \
  --standard-app /private/release-input/mac-notarized/Superconnect.app \
  --expected-signer-sha256 MAC_LEAF_CERT_SHA256 \
  --output /private/release-set/windows/mac-standard-base-v3.json

python3 tools/windows_release_manifest_v3.py \
  --base-draft /private/release-set/windows/mac-standard-base-v3.json \
  --standard-msix /private/release-input/Superconnect.Standard.msix \
  --inspection-receipt /private/release-input/Superconnect.Standard.inspection.json \
  --expected-signer-sha256 WINDOWS_CERTIFICATE_SHA256 \
  --output /private/release-set/windows/release-manifest-v3.json
```

The binder requires a timestamped Windows-native receipt, rehashes the MSIX, binds the actual
x64/arm64 Core identity observed from `superconnect.exe`, and preserves the native Windows build
separately from `releaseBuild`. Source and host tests on macOS do not prove that MSVC,
Authenticode or MSIX packaging executed.

## 7. Required gates before device acceptance

```bash
tools/with-rust-toolchain.sh cargo test --locked --manifest-path core/Cargo.toml --all-features
tools/with-rust-toolchain.sh cargo test --locked --manifest-path core/Cargo.toml --no-default-features
zsh tools/check-core-abi.sh
bash tools/check-mac-product-compositions.sh
bash tools/check-mac-optical-watermark.sh
zsh tools/tests/check-harmony-product-compositions-fixture.sh
zsh tools/check-test-inventory.sh
zsh tools/check-module-size.sh
ruby tools/tests/check-ci-workflow-fixture.rb
git diff --check
```

Run `tools/gate-platform-products.sh --full` on a machine with DevEco when the complete local gate is
required. Passing these gates proves source and artifact composition; it does not prove device UX,
latency, presentation, store installation, or store payment.

## 8. Exact signed-device acceptance

Install each exact signed artifact or Store-returned build on the advertised sender/receiver pair.
Record device identifiers as hashes rather than plaintext serials. The immutable artifacts must
pass:

- clean install, paid-store install, upgrade, uninstall/reinstall and first launch;
- USB discovery, home/office Wi-Fi discovery, manual-address fallback and reconnect;
- first pairing, reject, timeout, wrong secret, revoked peer and disconnect reset;
- extend, mirror and primary-display requests that the final OS/device accepts;
- authenticated CONTROL/VIDEO/INPUT records, tamper/replay rejection and no plaintext downgrade;
- H.264/HEVC start, rotate/resize, foreground/background, sleep/wake and 30-minute stability;
- touch, stylus, keyboard and mouse input with a visible local escape path;
- capture, encode, transport, decode and actual platform-present evidence under one session and
  generation fence.

Store first-frame, input-response and recovery distributions. Decoder submission is not display
presentation; loopback or host fixtures are not cross-device latency evidence.

### Independent review of formal DEVICE and STORE bundles

A formal `DEVICE` or `STORE` gate descriptor must contain two fixed sidecars:

- `independent-review-attestation`;
- `independent-review-signature`.

The attestation contract is
`qa/gates/contracts/independent-review-attestation-v1.schema.json`. It repeats the descriptor
contract, source SHA, evidence class and complete metadata, then binds the strictly ID-sorted
`id`/`sha256` pair for every descriptor file except those two review sidecars. No other file is
excluded: release manifests, device evidence, raw logs, Store exports, optical video, optical
observer output and any platform-specific attestations all remain inside the signed set. Adding,
removing, renaming or rehashing one of them invalidates the review. The validator streams every file
again before signature acceptance. Different semantic file IDs may not resolve to the same path or
to different hard-link names for one `(st_dev, st_ino)` identity.

The reviewer signs the exact attestation bytes with SSH Ed25519 and namespace
`superconnect-gate-bundle-review-v1`. Production keys are pinned in
`qa/gates/trust/independent-reviewers-v1.json`, which intentionally remains empty until a genuinely
independent person enrolls. Enrollment must be approved by a different human from the evidence
producer and key owner; a self-authored `independent: true` field, sole-owner approval or fixture key
does not establish independence. Commit only the canonical public key without a comment. Never put
the private key in Git or the evidence bundle.

Missing review or an empty production trust registry returns `BLOCKED`; malformed, incomplete,
extra, untrusted or forged review material fails. Only a verified signature prints
`executionTrust=INDEPENDENT_REVIEWED` and permits the DEVICE/STORE validator to return success.
`signed-release-v2` remains fail-open blocked until its platform artifact reinspection is wired.
The gate runner receipt itself still reports `SELF_REPORTED`, because a reviewer signature over one
bundle does not attest the runner process or its host isolation.

This review is an authority over the submitted evidence, not an automatic camera, device or Store
oracle. The reviewer must independently inspect the raw physical-device capture, recovery/fault
injection, Store API export and observer execution claimed by that bundle. Hashing a video and an
observer output does not prove the output was extracted from those frames; a signed review cannot
create a recovery or purchase fact that the dossier never recorded. The Harmony optical review is a
separate presentation-specific signature and is included as ordinary signed input to this full
bundle review; neither signature substitutes for the other.

## 9. Paid Store launch

Prepare the first Mac-to-Harmony submission inputs through
`release/submission/mac-harmony/README.md`. Its three lane checkers can produce only `TEMPLATE`,
`BLOCKED` or narrowly scoped `OFFLINE_READY`; they deliberately reject global `READY` and do not
alter the storefront contract. Keep signed artifacts, provider receipts, raw captures and account
exports in the private evidence directory, never beside the committed templates.

Create the four listings recorded by `qa/storefronts/commercial-v2.json` and configure two distinct
one-time products: CNY 28.00 Supporter and CNY 68.00 all-device. They are neither monthly/yearly
periods nor aliases for one subscription. Record each Store-returned product ID and the immutable
price-observation export separately. Upload the exact verified artifact, privacy policy, support
contact, permission explanations, screenshots, descriptions and reviewer notes. Complete each
store's applicable real-name, merchant, filing, agreement and software-copyright prerequisites.

Submit first to internal/open testing. For each grant, a test account must independently complete
purchase, restore, refund/revoke, install, launch and upgrade without a local entitlement bypass.
Any artifact-byte change requires a new build number, receipt/manifest, signed-device acceptance set
and store upload. Production rollout for a platform is allowed only after those facts are archived
together with the signer fingerprints and listing receipt. Cross-store purchase restoration is not
supported.

Do not mark a listing or the Mac companion `submissionReady` by merely deleting its pending items.
When the Supporter evidence is complete, set `supporterEvidenceDossier` to its relative v3 JSON
path. Set `allDeviceEvidenceDossier` only after the inherited all-device offer has its own complete
transaction and direction evidence. Windows additionally requires `packageId`, `publisherId` and
`storePackageId`. Run the policy gate with the private evidence directory:

```bash
python3 tools/check-standard-storefronts.py \
  --evidence-root /private/superconnect-store-evidence --require-ready
```

The dossier contract is `superconnect.storefront-evidence.v3`. ¥28 and ¥68 use separate identities,
price-observation hashes and release manifests. Each dossier contains typed receipts for every
platform-specific category, the exact grant-specific release manifest and the Store-returned
artifact. Purchase, restore, refund, revoke, install and upgrade are six independent transactions
with their own operation, start/completion time, PASS result and authority attestation; one cannot
stand in for another. Every receipt binds the source SHA, release-manifest hash, Store artifact,
signer, package/listing identity, version/build and immutable raw logs. The two grant dossiers must
bind the same target artifact and the same signed Mac companion even though their commercial
manifests and price observations are intentionally different.

The Mac companion's separate `evidenceDossier` uses
`superconnect.mac-companion-evidence.v1`. It is accepted only after at least one Store grant dossier
has validated a release-manifest v3 containing that exact Mac artifact. Its six typed receipts bind
the Developer ID application certificate, notarization profile, production commercial trust
anchor, signed-grant cache/restore, signed-device acceptance and public download/update channel to
the same source SHA, release-manifest hash, artifact hash, signer, version and build. Deleting the
companion's pending items without this byte-bound dossier remains fail closed.

`--require-ready` means Store listings plus the licensed Mac companion; the out-of-band ¥666
requirement-review service cannot block a Store artifact submission or become a runtime grant. Its
separate launch gate is `--require-service-ready`. The typed contract
`superconnect.requirement-review-service-evidence.v1` requires owner-approved terms,
refund/cancellation, privacy/retention and intake workflow receipts from an independent reviewer,
plus public checkout/support ownership from an independent collector or reviewer. All receipts bind
the same canonical identity: CNY 66600, one-time feasibility review, separate service channel and
`runtimeGrant=null`. The validator is implemented; readiness remains blocked until the public URLs
and real external dossier exist.

The checker rejects absolute paths, parent traversal, symlinks, empty or changed files, duplicate or
missing categories, authority/category mismatches and cross-artifact identity drift. These typed JSON
attestations provide semantic and byte binding; they are not by themselves a cryptographic Store
trust root. Retain the original Store API export or independently signed review material in the
private dossier, keep signing keys, account exports and device receipts outside Git, and check in
only the audited readiness state.
