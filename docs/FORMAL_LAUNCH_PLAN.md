# Standard G1 to G2 delivery plan

This file sequences product and release work. [PROPOSAL](PROPOSAL.md) owns current scope and
approved shared decisions; [PROJECT_MANAGEMENT_PLAN](PROJECT_MANAGEMENT_PLAN.md) owns the current
organization and evidence workflow. Code, inspected artifacts and executed evidence determine
completion. Dated audits and old handoffs remain historical inputs, not active assignments.

## End state

Superconnect maintains one portable Rust core, native adapters, an accurate website and one
Standard product family. The commercial boundary remains:

- one-time CNY 28 Supporter for macOS/Windows to HarmonyOS/Android;
- one-time CNY 68 all-device for bidirectional casting across those four platforms;
- a separate CNY 666 requirement-review service with no runtime grant;
- no blanket Free/VIP graph, subscription or paid local self-grant; FOSS-P1 is the explicit bounded exception.

A supported casting direction requires native capture and encode, authenticated transport,
decode and observable presentation, normal Stop/reconnect and bounded recovery. A release adds
exact artifact identity, signing, installation/update, provider authorization, device evidence and
the applicable distribution-channel result. Source, host, artifact, installed, device, provider and
Store evidence are separate.
The precise allowed directions and exclusions live in [MONETIZATION](MONETIZATION.md#2-三个档位的真实边界).
These are product targets, not current availability. No paid tier promises unverified input,
deferred platforms or a measured latency number that does not exist.

## Active engineering sequence

### Immediate launch milestone — 2026-10-04

The maintainer now prioritizes the existing Mac-to-Android Direct product and payment support,
followed by incremental updates. This limited launch is the next milestone, not completion of G1's
four-platform goal. Android-in-卓易通 compatibility needs its own evidence; native Harmony Store,
Windows and reverse directions stay outside this milestone's critical path.

Run three independent existing-owner lanes: commercial closes the existing Paddle/Resend account,
payment and signed-device-grant flow; native owners close the actual Mac/Android user journey and
installable Standard artifacts; market/release and website owners assemble the scoped release,
update/install evidence and truthful purchase/download material. No second backend, new provider,
GUI redesign or speculative framework is required. Preserve existing FOSS downloads and purchases.

The release checklist is the G2 completion list below applied to this exact accepted scope, plus
actual changing presentation, normal consent, Stop, two reconnects and sustained use. List every
missing external input with an owner and concrete action. A scope reduction changes marketing and
acceptance scope, not security, signing, transaction verification or the meaning of a passed test.
No full four-platform sales claim or charge for undelivered roadmap functionality is permitted.

### Parallel delivery work

The FOSS-P1 `v0.2.1` prerelease was published on 2026-09-27 with matching public source and Android
APK; it is no longer an unpublished-source blocker. Its one-time device-test waiver and Android
Debug signature do not become Standard release evidence. An Apple Development-signed experimental
Mac ZIP was subsequently added under PROPOSAL's one-time exception; it is not an ordinary signed/
notarized installer or device acceptance. No native Harmony HAP was released. Follow PROPOSAL's
post-preview resume: close the Mac/Android real-user slice first,
then rotate into native Harmony and Windows while disjoint launch preparation proceeds.

Current F1 in PROPOSAL prioritizes Mac -> Android and the connected Harmony tablet, with native
HAP and Android-in-卓易通 results kept separate. Mac/Android Direct is the first release scope;
Windows native runs and Harmony Store/payment work do not gate that first slice. Existing work is preserved.
G1's longer goal remains usable four-platform casting. G2 closes market, payment and update delivery. They may
advance independently where ownership and resources do not conflict, but G2 must not take a native
writer or test surface needed to remove G1's current first-frame blockers. Existing commercial and
website owners continue their separate scopes.

### G1: four-platform interop

The retained full-product set is six pairs and twelve directed paths; it is not F1's current exit:

- macOS and Android, both directions;
- macOS and Windows, both directions;
- macOS and HarmonyOS, both directions;
- Android and Windows, both directions;
- Android and HarmonyOS, both directions;
- Windows and HarmonyOS, both directions.

Same-system casting between distinct peers remains part of the long-term product goal and is tested
when suitable peers exist. It does not substitute for any of the twelve cross-platform paths.
Linux and iPadOS remain outside this active implementation packet unless PROPOSAL explicitly
changes their status.
The native journey and GUI target remains [Product Experience v1](PRODUCT_EXPERIENCE_V1.md),
subject to the current scope and amendments in PROPOSAL.

#### Starting point and order

The accepted 3a source/build closure and older D5 emulator/Windows bidirectional recipe are
historical inputs, not current device acceptance. Before adding features, the integration owner:

1. records the four native lane heads, subtree/WIP state and a compatible immutable artifact set;
   a unified source candidate is required for stage delivery, not as a prerequisite to the first
   native reproduction;
2. inspects every selected artifact's actual package/bundle, Standard versus internal-root profile,
   version, source, Core ABI and signer class before naming, transfer or installation;
3. rejects the Android artifact previously labelled as root but built with the Standard identity,
   then obtains one correctly inspected internal-root test artifact without changing Standard;
4. reproduces the earliest incomplete path with the same application identities, role/profile,
   transport and consent sequence before changing timeout or recovery policy;
5. fixes the first demonstrated product boundary, repeats that same recipe, and only then expands
   to its reverse direction and the remaining pairs;
6. after the native changes settle, reconciles them into one clean candidate and refreshes affected
   generated inventories and closure inputs once.

Low-cost Core, headless and adapter-host checks run before native GUI/device work where they consume
the real production Core and role configuration. They may prove wire, lifecycle or adapter behavior;
they never prove OS consent, capture, hardware presentation or a Store build. Use the closest
regression during development. Refresh generated inventories and broad closure inputs once after
candidate freeze, not after each small native edit.

#### Ownership

| Owner | Exclusive responsibility | Handoff |
|---|---|---|
| macOS native owner | Mac app, permissions, capture/presentation, GUI, installation and update effects | Reviewed lane and artifact to integration testing |
| Android native owner | Kotlin/JNI app, MediaProjection/MediaCodec, GUI/services, internal-root and Standard identity, installation/update | Reviewed lane and inspected artifact to integration testing |
| HarmonyOS native owner | ArkTS/NAPI app, capture/presentation, IAP consumer, package and update effects | Reviewed lane and inspected HAP to integration testing/G2 |
| Windows native owner | Win32/WGC/MF/D3D, input, GUI, installer/update effects | Reviewed lane and inspected artifact to integration testing |
| Integration and interop owner | Candidate reconciliation, complete cross-peer runs, evidence classification, defect routing and private delivery | One G1 result to project-control |
| Core owner (Astra) | Existing portable Core/ABI work and only a concrete cross-consumer gap that native owners cannot solve | Reviewed interface/result to its consumers |
| Project-control | Current stage, shared decisions and acceptance | One acceptance decision to the maintainer |

One platform path has one writer. One cross-peer run has one complete execution owner from
preflight through consent, observation and cleanup; it is not split into prepare/ready/click
messages. Shared API or wire work begins only after the current native owners and Core owner confirm
that existing contracts cannot represent the observed need.

#### G1 completion

G1 completes only when one reconciled candidate has:

1. runnable, correctly identified internal artifacts for all four platforms;
2. changing source pixels through the actual capture/encode/authenticated-network/decode/display
   path for all twelve directions;
3. normal pairing and OS consent, preview/fullscreen/exit, explicit Stop and two fresh reconnects;
4. background/orientation/permission behavior appropriate to each OS, with understandable recovery;
5. a bounded sustained session for each path, plus representative latency/quality measurements
   across selected scenarios without creating a twelve-direction performance matrix;
6. separately stated view-only and consented-control results—unsupported input is not a casting
   failure and is never presented as universal control;
7. affected host checks, independent review, exact artifact/evidence identities and one joint
   private handoff.

An open port, Ready, successful auth, decode submission, host fixture or HAP build is not changing
displayed pixels. Missing Harmony runtime/device evidence remains NOT_EXECUTED rather than inferred
from source or host success. Peer authentication, encrypted Record traffic and normal OS consent
must not be weakened for internal testing.

## G2 parallel market payment and update goal

### Scope-first release checkpoints

Keep G1's full twelve-direction roadmap. An accepted direction may continue private internal
testing; internal-root packages never become public downloads. Follow F1's current Mac-first
ordering and safely release resources from paused Windows runs. A usable Android compatibility
environment on the connected tablet can support a separately labelled APK test without AppGallery
approval; it is neither native HAP acceptance nor proof of all Harmony devices.

A limited public beta is only a separately reviewed, explicitly named subset of supported
directions using Standard artifacts and the applicable G2 safeguards. It cannot be advertised as
the complete 28 or 68 product, silently change existing entitlements, or justify early charges.
Mac/Android-only Direct release preparation and scoped G2 acceptance need not wait for Windows
or Harmony official publication. Keep the 28/68 amounts and grant targets, but disclose the exact
currently supported subset before checkout/download; no promise that deferred directions are
already available or arrive by a guaranteed date. Complete 28/four-platform 68 claims still require
their full direction sets and release checks. This ordering does not itself enable public downloads,
Live collection, presales or bypass of signing/provider review.

### Market, payment and updates

G2 first prepares verified Standard Mac/Android Direct distribution: approved purchases and account
restoration, signed device-bound grants, native updates and truthful website delivery. HarmonyOS
AppGallery and Windows distribution remain later work; preserve their existing inputs and WIP.
Its current approved contracts are:

- [G2-S1: Harmony Store Runtime extension](PROPOSAL.md#g2-s1-approved-harmony-store-runtime-extension),
  which adds a negotiated Store capability to the existing CommercialPlatform Runtime/SDK while
  preserving Direct compatibility, authoritative Huawei verification, durable delivery/finish,
  restore, account binding and revocation semantics;
- [G2-R1: Direct release and update profile](PROPOSAL.md#g2-r1-approved-direct-release-and-update-profile),
  which binds a standalone Standard artifact to clean source, native identity, signer inspection,
  Core compatibility and public Runtime configuration, while keeping immutable artifacts distinct
  from advancing signed update feeds.

These are approved implementation boundaries, not evidence of deployment, provider readiness,
signing, installation or release. Unknown Store capability never falls back to Direct checkout.
Internal-root/debug packages never enter public manifests or feeds.

### Ownership and sequencing

| Owner | Responsibility |
|---|---|
| G2 market/release owner | Provider and Store readiness, release identity, signing/evidence coordination and final G2 result; not a second backend or native writer |
| Existing commercial owner | Sole CommercialPlatform/service/SDK, provider verification, ledger, device grant, secrets and deployment |
| Existing website owner | Public product status, support/privacy, approved downloads and update-feed publication |
| Four native owners | Their own Store/direct authorization, package inspection, updater/install and OS effects after the G1 writer is available |
| Project-control | Shared product/policy decisions and G2 acceptance |

G2 may finish independent provider, listing, commercial service and website work while G1 runs.
Native updater or packaging work queues behind an occupied G1 path unless it is demonstrably
disjoint. No market deadline authorizes a second writer in the same platform tree.

### G2 completion

G2 requires actual results for the release scope:

1. current provider/Store eligibility, catalog, domains and listing facts without invented legal or
   merchant claims;
2. real provider verification, email account control, device proof, signed grant, restore,
   refund/revocation and deletion/retention behavior;
3. inspected, correctly signed Standard artifacts and exact public configuration;
4. native N-to-N+1 update, cancel/failure, active-session deferral, relaunch and preservation of
   account/device keys, pairing, settings and required OS permissions;
5. applicable physical-device, independent-review and channel acceptance;
6. publication of only approved artifacts, directions, prices and limitations.

A Sandbox result, saved listing, provider login, source receipt, host build or visible update button
is not Live/Store completion. G2 uses G1 interop evidence where the exact artifacts match; it does
not relabel an older run or make release work a prerequisite for G1 internal casting.

## Account and payment integration

The only authorization chain is:

```text
provider-confirmed payment -> account ledger
email code -> short-lived account-control session
device proof -> device binding
signed SC-LICENSE-v1 -> local verification/cache -> authorized composition
```

Email, order, SKU and price never enter casting Core or peer capabilities. Existing valid purchases
remain restorable under the migration policy. Paddle is the selected direct provider; Resend is
email delivery only. Alipay/WeChat remain deferred. Store purchases follow the Store's own rules.

## Per-platform distribution

| Platform | First supported route | Evidence beyond host/source checks |
|---|---|---|
| macOS | Trusted direct download | Developer ID, notarization/Gatekeeper, grant, install/update and device |
| Android direct | Signed APK and approved checkout | Signer/channel, payment/grant, install/update and cross-device run |
| Android Store | Applicable Store purchase/restore | Store-returned artifact/product/price, transactions and device |
| HarmonyOS native | AppGallery, later | Release profile/artifact, Store purchase/restore, install/update and device |
| Android APK in 卓易通 | Compatibility test of the Android artifact, not native Harmony distribution | Exact container/device, installation, network, decode/presentation, lifecycle and applicable channel validation |
| Windows | Trusted direct installer, deferred | Native build, Authenticode, grant, install/update and device |
| iPadOS | Deferred in the current packet | Existing App Store contracts remain; no current implementation claim |

Optional Mac or Microsoft Store routes do not block an otherwise approved direct route. Host output
must never be reported as signed installer, Store-returned artifact or installed-device behavior.

## Verification and release exit

1. Freeze one reviewed source SHA after affected tests, generators and inventories settle.
2. Run the required closure on owned machines; GitHub-hosted runners remain disabled.
3. Inspect each final artifact and retain source, content, signer and Core ABI identities.
4. Run the exact installed artifacts on real source/receiver peers for consent, first frame,
   sustained presentation, supported input, Stop/reconnect and recovery.
5. Run provider/account/grant, restore/refund/revocation/deletion and N-to-N+1 update acceptance.
6. Obtain required independent and channel review.
7. Publish only the verified scope.

Missing signer, device, provider or Store facts remain NOT_EXECUTED or BLOCKED. They are not repaired
by editing a status, baseline hash or document.

## ¥666 service

The requirement-review service has no runtime grant. Before sale it needs its separate terms,
feasibility/intake workflow, refund/cancellation, retention and checkout/support ownership.
Its evidence never substitutes for software, casting, payment-grant or release acceptance.
