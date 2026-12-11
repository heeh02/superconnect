# Superconnect architecture

This document is the current code and product boundary. Historical Free/VIP build graphs are not
architecture contracts. Approved interface proposals, current work allocation and evidence-qualified
API adoption live in [PROPOSAL.md](PROPOSAL.md); this document describes the implemented architecture,
not a second task board. Current execution and the single-platform ownership model follow
[PROJECT_MANAGEMENT_PLAN.md](PROJECT_MANAGEMENT_PLAN.md). Platform activation and deferral follow
PROPOSAL, including the scoped Windows–WSL development goal; source availability is not release
availability. Paid ¥28/¥68/¥666 policy and
the 2026-09-23 FOSS-P1 free-preview exception are in `docs/MONETIZATION.md`;
the payment owner migrates `architecture/commercial-offerings-v1.json` and its consumers. Commercial
prices and provider selection remain outside the portable protocol and runtime.

## 1. One Standard product

The implemented paid product graph is `standard`; the bounded FOSS-P1 composition is approved for
implementation in PROPOSAL, not claimed implemented by the table below:

| Artifact | Identity | Implemented role | Included capabilities |
|---|---|---|---|
| macOS `Superconnect.app` | `com.superconnect.mac` | receiver/source | authenticated records, TCP/UDP source, input return and all-device reverse sink |
| HarmonyOS `superconnect-standard` | `com.superconnect.pad` | receiver/source | authenticated records, TCP/UDP receiver and consented TCP screen source |
| Android `superconnect-standard` | `com.superconnect.receiver` | receiver/source | TCP receiver and explicit-consent MediaProjection source |
| iPadOS `SuperconnectIPad` | `com.superconnect.ipad` | receiver/source | Network.framework receiver plus iPadOS 27 system-picker screen source |
| Windows `superconnect.exe` | Partner Center identity pending | receiver/source | TCP receiver, authorized input return and all-device view-only monitor source |

This table records implemented product roles, not completed release acceptance. Superconnect's
long-term product direction is for supported Mac, Windows, Android, HarmonyOS and iPadOS devices to
participate as sources or receivers wherever public operating-system APIs allow capture, encode,
decode, render and input effects. A direction is not release-ready until its native adapter,
signed artifact and physical-device evidence are complete. Early release subsets follow the current
PROPOSAL/FORMAL_LAUNCH_PLAN rather than the historical Mac-to-HarmonyOS-only launch baseline.

Store and direct-download builds share that `standard` family. Mac/Windows direct distribution
does not depend on Mac App Store/Microsoft Store launch; Android supports distinct Store/direct
purchase composition. Installation is a zero-capability acquisition state, not a Free edition.
A verified one-time ¥28 grant authorizes macOS/Windows sources to HarmonyOS/Android receivers;
a verified one-time ¥68 grant inherits them and permits the active four-platform bidirectional scope.
The complete direction and migration policy is in MONETIZATION section 2. Only directions with signed-device proof may
be advertised as release-ready. ¥666 is a separate
requirement-review service and never an in-app capability. Price, purchase and account state do not
enter the core, session protocol, peer capability exchange or platform OS capability facts. The Mac
companion consumes only a signed commercial grant at its composition root and contains no local
self-grant.

The repository remains MIT-licensed and can be self-built. FOSS-P1 is a separate explicit maintainer
release decision, not a consequence of MIT licensing or a new Store SKU. Reuse shared modules;
do not weaken or duplicate the portable secure-session implementation to provide it.

All five platforms have Source and Receiver implementations in their product graphs, with iPadOS
Source requiring the supported OS version. The capability matrix derives candidate directions,
not twenty independently tested device pairs. OS availability, input policy, native effects and exact-artifact device evidence still
bound each direction. Historical host/product-pair fixtures are not a formal launch claim.

### Private Windows–WSL development composition

The opt-in Windows Linux-development executable has its own identity, settings and credential
namespace. It reuses native Windows capture, Media Foundation and D3D effects with an honest
Windows peer identity and a view-only mirror profile; it does not grant Standard or impersonate
the Mac-peer product. The Linux development application uses the existing Core Rust API for
authentication, records, session/admission and capability negotiation. Native effects are explicit
X11 window capture, FFmpeg H.264 and WSLg window painting. Its identity and credentials are
ephemeral for one process; the scoped recovery boundary is in PROPOSAL.

The sibling `transport/` crate owns TCP effects outside pure Core. It exposes Rust handles and a
separately versioned C ABI for native consumers; it neither frames nor authenticates caller bytes.
Numeric endpoints, NODELAY, bounded ownership and real local write completion are transport facts.
Core retains final-ACK ordering and protocol decisions. A consumer with an existing outbound
scheduler uses serialized write-through; the optional bounded Rust writer replaces a scheduler,
rather than adding a second queue. Current platform adoption and cross-peer acceptance stay in
PROPOSAL. Linux UI rendering acknowledges only the native render call, not physical scan-out.

## 2. Universal Rust core

`core/` is the sole portable decision and wire authority. Platform code owns operating-system
effects only. The versioned C ABI currently covers:

| Core domain | Owned facts |
|---|---|
| frame, input, video meta | bounded encoding/decoding and canonical wire values |
| authentication | SC-AUTH-v1 proof, P-256/HKDF/AES-GCM facts and peer binding |
| session, admission | handshake ordering, one active owner, effects and terminal cleanup |
| capability and intent | capability projection, strict v2 profile, offer/selection/commit binding |
| connection recovery | discovery/path generations, retry and stale-event decisions |
| source/listener lifecycle | start/stop/drain, retry and generation ownership |
| media ledger/recovery | one terminal AU outcome, reliable anchor/fallback decisions and receiver enhanced identity correlation |
| receiver progress/presentation | monotonic decoder/render/presentation evidence |
| input ownership | typed owner/generation/release decisions |
| authenticated record layer | SC-RECORD-v1 key derivation, sealing, opening and replay fences |

The record layer derives independent keys and counters per direction and record type. CONTROL,
VIDEO and INPUT use a fixed 32-byte header and 16-byte authentication tag, with a 16 MiB maximum
plaintext. Session generation and record type are authenticated. Open failure, tamper, replay,
wrong key, wrong context, truncation, overflow or post-authentication plaintext downgrade fails
before delivery to a codec, decoder or input driver. Temporary secrets are zeroized.

The public v1 record ABI is:

- `sc_record_context_derive_v1`;
- `sc_record_sealer_new_v1` / `sc_record_sealer_free_v1`;
- `sc_record_opener_new_v1` / `sc_record_opener_free_v1`;
- `sc_record_seal_v1` / `sc_record_open_v1`.

`ScSecureConnectionV1` is the canonical composition owner above those component ABIs. For an
untrusted connection it holds capability commit until the matching Record preparation and real
activation completion, owns the sealer/opener and frame decoder, classifies opened CONTROL through
Rust, rejects post-activation plaintext, and disposes Record owners on every terminal path. The
legacy `ScSessionV1` ABI remains compatible while platforms migrate. The detailed state/effect/ABI
contract and bounded queue rules are in `SECURE_CONNECTION_RUNTIME.md`; exact platform adoption is
tracked in `architecture/secure-connection-runtime-v1.json` without inflating pending paths.

`proto/AUTH-SPEC.md` owns enrollment/authentication fields, P-256 and proof ordering;
`WIRELESS.md` describes discovery constraints. `proto/RECORD-SPEC.md` is the record byte contract.
ABI inventory, C/C++ header fixtures, Rust tests
and release artifact inspectors forbid unversioned exports, test-only panic exports and retired
shadow implementations.

### Platform adapter boundary

The three contracts are distinct: in-process Rust/C ABI, typed native effect ports and peer wire
bytes. [PROPOSAL.md](PROPOSAL.md#three-interface-boundaries) defines their shared obligations and
change approval; native languages need equivalent semantics, not identical classes or OS APIs.

- Mac Swift calls the Rust FFI through thin runtime wrappers. It retains Network.framework,
  ScreenCaptureKit, VideoToolbox, CoreGraphics, Keychain and AppKit effects.
- Harmony ArkTS calls NAPI wrappers for canonical codecs and record operations. It retains sockets,
  decoder surfaces, UI, HDC integration and platform input effects.
- Android JNI and Windows C++ remain thin adapters over the same core for their maintained paths.
- The iPadOS Swift adapter links the same versioned archive and retains Network.framework,
  VideoToolbox, ScreenCaptureKit, Keychain and UIKit effects. Its Source is present only on iPadOS
  27 or newer, requires the system content-sharing picker and remains view-only; older systems stay
  Receiver-only.

No platform may implement a renamed fallback parser, reducer, crypto record layer or ABI shadow.
Source-authority gates combine semantic owner checks, exact symbol counts, mutation fixtures and
raw-source seals; final artifact gates independently inspect linked symbols and product markers.
Development checks bind the affected behavior/consumer, not unrelated native GUI files. Broad seals
are narrowed only through reviewed replacements preserving real assertions; final release identity
still binds the frozen source and artifact. A source hash is not a runtime behavior oracle.

### Universal receiver display contract

`ui/receiver-display-mode-v1.json` is the GUI authority for receiver Idle, Preview and Fullscreen
behavior across platforms. It fixes navigation/settings reachability, the preview-to-fullscreen
transition, input-capture boundary, non-disconnecting exit behavior and shared preview/edge-handle
geometry. Generated constants are published for macOS, HarmonyOS, Android, Windows and iPadOS.
This contract is deliberately outside Rust Core: it controls presentation chrome and OS window
effects, never protocol, authentication, capabilities or transport. Its platform adoption matrix
must say `PARTIAL`, `PENDING` or `NOT_APPLICABLE` when a receiver role has not implemented the full
interaction; generated constants alone are not implementation or device evidence.

The approved phone-mirror amendment in [PROPOSAL.md](PROPOSAL.md#phone-mirror-window-and-consented-control)
adds a compact desktop surface and consented windowed control; its implementation is pending owner
verification. Native windows own chrome/size/focus, while rendering and input use the same actual
content geometry. The current blanket Preview input flag is not proof that this new interaction
exists. Adapt the shared GUI authority explicitly, retaining other clients' default view-only
preview. Protocol input encoding, authenticated records and ownership remain Rust responsibilities;
Android gesture/input injection and its OS permissions remain Android effects.

`architecture/cross-platform-capabilities-v1.json` is the machine-readable index for shared
contracts. It forces every shared change to account for all five maintained platforms and keeps
implementation, host verification, current-SHA device verification, signed-device verification and
Store verification as distinct claims. It indexes authorities; it does not duplicate their logic.

## 3. Mac sender and all-device receiver

The only SwiftPM product graph used for the formal app is `superconnect-app-standard`. It links:

- `SuperconnectCore` and `SuperconnectCoreFFI`;
- `SuperconnectProducer` and `SuperconnectMacPlatform`;
- `SuperconnectBaselineEntitlement`, the composition-root seam that will project only verified
  `supporter` or `all-device` grants into generic local product capabilities;
- `SuperconnectPrivateMirrorPrimary` and `SuperconnectPrivateUdp`, which are product capabilities,
  not paid overlays or hidden tiers;
- `SuperconnectPrivateReverseSink`, the canonical secure receiver and bounded preview path exposed
  only by a verified all-device grant;
- `SuperconnectAppStandardComposition` and the Standard app target.

The Mac receiver/reverse-sink is now part of the Standard dependency closure and product link map.
It uses the same signed commercial composition root as the sender: a Supporter grant keeps the Mac
source-only, while an all-device grant may start the receiver listener and preview. Host fixtures
prove the canonical encrypted receiver data path, Bonjour publication and fullscreen edge-exit
interaction. Signed artifacts and physical Android-to-Mac evidence remain open; those release
claims must stay pending until their own gates execute.

After SC-AUTH proof and `auth_ack`, `PortableSecureConnectionRuntime` follows Rust
`PrepareRecordContext` and `ActivateRecords` effects before releasing capability commit. TCP
CONTROL/INPUT and reliable media are opened or sealed by the same `ScSecureConnectionV1` owner;
CONTROL reaches Swift only with its canonical Rust envelope classification. Optional UDP video
extracts the already authenticated Record payload from that same owner, preserving the independent
VIDEO counter without reintroducing platform-owned key or activation state.

The Mac receiver shares one caller-owned video surface. Retiring its displayed owner removes both
queued samples and the held image; releasing a pending owner must not clear the active peer's view.
The native secure-media fixture passes generated H.264 through Session/SC-RECORD, the receiver media
owner, VideoToolbox and render submission. Its ordered in-memory transport and unshown AppKit view
do not establish physical-network delivery, screen scan-out or end-to-end latency.

`core/src/udp_video/` owns UDP packet/probe bytes, fragmentation, the two-frame reorder window and
the reliable-IDR epoch barrier. `superconnect_udp_video.h` exposes typed, borrowed-view operations.
`SuperconnectPrivateUdp/UdpVideoPacket.swift` and Harmony Standard `protocol/UdpVideoPacket.ets`
now adapt that owner rather than retaining independent packet/reassembly algorithms. Native code
copies output views before mutation, free or asynchronous delivery; sockets, pacing and source
filtering remain native. Reassembly is not authentication: complete records still pass through
the existing SC-RECORD opener before decoder delivery.
Adapters drain every ready UDP frame before awaiting another datagram. This output drain is
separate from secure-connection's one-frame-at-a-time TCP routing and completion barrier.

## 4. Harmony source and receiver

Hvigor keeps the mandatory internal product name `default`, but the external product identity and
release metadata are Standard only. `harmony/entry/src/standard` is the sole product-specific source
root. The former Free/VIP roots and package identities are absent.

`CoreSecureConnectionNapi` exposes the combined session, Record activation, framed data-plane and
typed CONTROL entry points. ArkTS carries generation and operation identity losslessly and does not
reimplement crypto or activation policy. `SessionHandshakeDriver`, `Session`, the TCP transports
and UDP video receiver route authenticated bytes through `CoreSecureConnectionRuntime` before
parsing or effect dispatch. The direct component Record NAPI is excluded from the product graph.

The AllDevice-only Source uses the public system capture prompt, native H.264 encoder and TCP
initiator. Video configuration completes before media starts; encoded access units are sealed by
the canonical secure connection on a bounded asynchronous path before the ordered writer sends
them. Supporter and unauthenticated states cannot expose the Source entry. Host HAP compilation is
an ArkTS/native composition check, while signing, AppGallery review and physical-device capture
remain separate evidence.

An approved Source capture uses the system `audioRecording` continuous-task mode so switching apps
does not itself stop sharing. `SourceBackgroundTaskOwner` owns the UIAbility task and its visible
notification; this mode also covers screen recording and does not enable microphone capture.
Native capture start acquires the task, and user/system cancellation closes Source and releases it.
Source stop completes capture, task and connection cleanup before a new start may reuse the owner.
This follows the [official background-task contract](https://raw.githubusercontent.com/openharmony/docs/master/zh-cn/application-dev/task-management/continuous-task.md);
physical-device background continuity is still required before making a delivery claim.

The release archive inspector requires:

- the exact Standard product and authenticated-record markers;
- all combined secure-connection ArkTS calls, native descriptors and Rust ABI exports;
- capability-intent codec calls and absence of retired parsers/product markers;
- one release-mode arm64 native library without a packaged shared C++ runtime;
- exact Standard bundle/version/build and a verified pinned Harmony signing profile.

### Android source and receiver

Android receiver and Standard MediaProjection source share one JNI `SessionReducer` wrapper over
`ScSecureConnectionV1`. Hello record-version observation, Record material preparation, real
activation completion, framed ingress, CONTROL classification and outbound CONTROL/VIDEO/INPUT
sealing all cross that combined handle. Kotlin owns only credentials, OS transport/writer,
MediaCodec/MediaProjection, UI and typed effect completion.

The receiver routes progress, input reset, touch/key/text and media through the active Session
sealer rather than directly to `TcpPeer`. The source has no independent `FrameDecoder`, generic
CONTROL claim path or default plaintext media framer. Its `StandardSourceSecureIngress` receives
only Rust-opened frames with an already classified CONTROL record. The APK gate requires all
combined secure C ABI and JNI entries and rejects missing, spoofed or retired product compositions.
Host verification and a debug APK prove code paths and artifact composition only; signed-device
capture-to-presentation, recovery and latency remain separate release evidence.

### Windows source and receiver

`RustSecureConnection` is the single C++ RAII adapter over `ScSecureConnectionV1`. The receiver
observes the peer Record version before Hello reaches Session, supplies the authenticated secret
and both challenges through a bounded zeroized material record, acknowledges activation, and then
accepts only Rust-opened frames with canonical CONTROL classification. CONTROL and INPUT output use
the same Rust sealer; the legacy component Session wrapper remains only as a versioned ABI/test
surface and is not the receiver product owner.

Final hello/auth ACK uses a dedicated writer path carrying operation and generation. It returns to
the reducer only after WinSock `send_all` succeeds or fails; queue admission is never reported as
completion. Timeout, socket replacement, send failure and server stop all fail closed. The portable
gate proves source/host behavior, `SCR1` ciphertext and plaintext-downgrade rejection. Native MSVC
builds and headless fixtures are distinct from signed EXE/MSIX and final Windows device acceptance.

The Standard Source profile is MIRROR / TCP / VIEW_ONLY / WINDOWED / RELIABLE / DIRECT. A verified
all-device grant and the current commercial fence expose display selection and Share/Stop controls.
The composition drains the Receiver before starting Source and waits for Source to become idle
before restarting the Receiver. Supporter and locked states cannot start Source.

`SourceSession` adapts the canonical Rust initiator, Record owner and capability-intent v2 reducer.
An actual `video_config` writer completion precedes capture/encode startup. Windows.Graphics.Capture
copies each selected monitor frame into an owned D3D texture before releasing the capture-pool
frame; Media Foundation converts and encodes H.264 SDR, and the ordered WinSock writer sends Rust-
sealed records. Native fixture textures and injected runtime effects do not establish interactive
desktop capture, a physical peer, hardware encoding or end-to-end latency. Windows Source currently
does not implement virtual-display extension, input injection, UDP, HEVC or HDR.

### iPadOS source and receiver

`IPadCanonicalSecureConnection` binds the responder to the combined Rust ABI. Older component
Session/Record/Frame wrappers are retained in the adapter target; they are not the active responder
owner, but target membership alone does not enforce test-only isolation. `IPadResponderSession`
observes Record version before Hello, prepares and activates records before capability commit,
routes only Rust-opened frames with a canonical CONTROL kind, and seals all outbound CONTROL with
the same owner. It no longer constructs a component FrameDecoder or RecordRuntime.

`IPadSessionArtifactOwner` is the only platform owner for the active pair secret, both challenges,
authentication artifacts and enrollment envelope. `IPadResponderSession` retains only artifact IDs,
so Swift `Data` copy-on-write cannot leave shadow `Data?` owners. Record preparation uses `defer` to
clear the owner on success or failure; cancellation, terminal failure and deinit repeat the same
idempotent byte overwrite. iPadOS is included in the global 500-line production-module gate. Host
typecheck/runtime/Xcode integration can establish source and unsigned composition only; signed IPA,
App Store profile and final iPad device evidence remain unexecuted release gates.

On iPadOS 27 or newer, an AllDevice grant may expose the explicit Source entry. The system
`SCContentSharingPicker` supplies the selected content, VideoToolbox emits H.264, and the initiator
uses the same canonical Auth -> Record -> capability -> Ready composition as the other sources.
The Source is view-only. `SCContentSharingPicker.present()` requests user-approved full-display
capture; the App declares `UIBackgroundModes=screen-capture` and backgrounding suspends only the
Receiver, not that active Source. Apple's iPadOS 27 capture API permits this background stream;
actual cross-app continuity still requires physical-device validation. It does not provide
cross-app input injection. Earlier iPadOS versions remain Receiver-only.

## 5. Transport and evidence model

The original scoped first-release acceptance path is Mac sender → Harmony receiver.
Other implemented source/receiver combinations are derived from the platform effect matrix;
the diagram below is one concrete path, not a product-wide dependency on a Mac.

```text
ScreenCaptureKit / CGVirtualDisplay
        -> VideoToolbox encode
        -> Rust frame + SC-RECORD-v1 seal
        -> TCP reliable path or optional UDP video path
        -> SC-RECORD-v1 open + Rust frame decode
        -> Harmony decoder surface
        -> platform presentation callback when observable

Harmony touch/stylus/keyboard/mouse
        -> Rust input codec + SC-RECORD-v1 seal
        -> authenticated return channel
        -> Rust open/decode
        -> Mac input effect driver
```

Authentication alone is not confidentiality. After record activation, plaintext CONTROL, VIDEO or
INPUT is forbidden. Decoder submission is not presentation; presentation may be claimed only when
the platform supplies an explicit observable fact.

Host tests prove their algorithms, ABI and executed adapters; debug/unsigned artifact gates prove
composition. An identified internal app run on a desktop/device/emulator can prove its observed
capture-to-display user flow, with the actual route and environment stated. This is G1 evidence,
not final signed-device or Store evidence. Formal release additionally requires the exact signed
artifacts, target devices and channel checks. Optical/end-to-end latency needs its own measurement;
neither Ready nor render submission substitutes for it.

### Executable composition and low-cost interop

Core accepts the local profile; native composition must supply the real supported, authorized
profile for that variant. Therefore a correct resolver can legitimately reject two inconsistent
product configurations. Root/Standard and ViewOnly/RemoteControl are real consumer inputs, not
labels inferred from an APK filename or test fixture. Native permissions stay OS facts.

The first headless seed reuses Android's production Session/Source driver and real TCP loopback,
Rust/JNI Auth/Record and existing enrollment/reconnect checks. Platform profile test inputs come
from their real composition and existing codecs. One process with two real owners is sufficient
for this scoped protocol test; it does not claim the other platform's native adapter executed.
Where the host permits it, adapter tests exercise the actual binding and controlled native effect.
No new common SDK, socket service or parallel capability registry is required.

Test oracles remain explicit: bytes delivered, valid video decoded, render submitted and changing
native screen pixels are different observations. The existing five-byte VIDEO loopback sample
proves delivery, not playable H.264; the native Mac synthetic-codec fixture is not a first-use
pairing/permission test. Use valid existing samples when decoding is the assertion. Controlled
completion tests should include normal delayed success as well as cancellation/failure, without
simulating every theoretical timing. Keep actual OS consent and hardware startup tests native.

Session protocol and native media preparation are distinct failure stages. A prepare timeout
must preserve its original cause/timing rather than turn into a generic TCP/permission failure.
Connection recovery also depends on the native endpoint identity semantics: repeated observations
must follow the existing contract, not mint a new identity accidentally. Investigate the actual
event sequence before adding retries or changing a Core policy.

## 6. Release set

Approved but not yet implemented: PROPOSAL [G2-S1](PROPOSAL.md#g2-s1-approved-harmony-store-runtime-extension)
places the new Harmony Store facade/provider in the existing CommercialPlatform, outside casting
Core; [G2-R1](PROPOSAL.md#g2-r1-approved-direct-release-and-update-profile) adds an explicit Direct
release/update profile to the existing evidence family. The following v3 description remains the
current Store implementation until the corresponding owners deliver and verify the new consumers.

The current generic contract is `qa/contracts/release-manifest-v3.schema.json`. Platform binders
build one Store-specific release set in two stages:

1. `tools/mac_release_manifest_v3.py` accepts one clean, notarized Developer-ID Standard app, pins
   its leaf certificate, copies it to a content-addressed directory, emits an immutable inspection
   receipt and creates the physical Mac v3 base.
2. Exactly one Store-platform binder accepts that base plus one verified Standard receiver:
   `tools/harmony_release_manifest_v3.py`, `tools/android_release_manifest_v3.py`,
   `tools/windows_release_manifest_v3.py` or `tools/ipados_release_manifest_v3.py`. Each binds the
   platform-native build separately from the release-set build, records the generated target Core
   ABI identity, reinspects the content-addressed copy and publishes without replacement.

The v2 schema and binders remain for historical evidence compatibility only. They are not current
release authority and cannot be used to bypass v3 price-point, Core ABI or inspection-receipt gates.

Each final manifest fixes `edition=standard`, the commercial contract identity, the selected
storefront and purchased grant, the Mac sender plus exactly the matching receiver platform, Core
ABI v1, SC-AUTH-v1, SC-RECORD-v1 and physical hashes/signers. A ¥28 receipt cannot be relabelled as
¥68; AppGallery, App Store and Microsoft Store receipts cannot be relabelled or mixed; ¥666 is never
a release-manifest entitlement. A dirty source tree, ad-hoc Mac signature, missing notarization,
debug receiver, wrong signer, changed copy, wrong capability/role or old product marker fails
closed.

The current Mac packaging/release metadata still declares a sender-only artifact. The Standard
runtime's all-device receiver therefore needs a reviewed release profile and corresponding device
acceptance before that role can be included in a release claim. Runtime target membership alone
does not update the release manifest.
Likewise, the Windows v3 Store binder still describes a receiver-only artifact. Its newly linked
Source requires a reviewed release profile and direction-specific device evidence before release
metadata may claim that role; this implementation wave does not change the signed-artifact contract.

## 7. Remaining release work

Code and host composition are not the end state. Formal release still requires:

- Apple Developer ID signing and notarization credentials;
- platform release certificates/profiles and applicable AppGallery/App Store listing IDs;
  Mac App Store and Microsoft Store are optional for first direct distribution;
- privacy policy, support contact, permissions/data-safety disclosures and listing media;
- exact signed Mac/receiver clean-install, upgrade, pairing, wired/Wi-Fi, input where supported,
  rotation, foreground/background, recovery and 30-minute stability evidence;
- measured first-frame/input/recovery distributions on the real pair;
- one successful paid test purchase/install/upgrade in each storefront before that platform's
  production rollout.

Any byte change after evidence creates a new build, manifest, device-evidence set and store upload.

## 8. All-device convergence

The long-term product is a capability-negotiated graph, not a promise that every operating system
can perform every role. Mac, Windows, Android, HarmonyOS and iPadOS all consume one Rust protocol and
state authority; each adapter advertises only effects the OS and store policy actually allow.

Implementation remains receiver-first, then source, then role symmetry where public APIs permit it.
iPadOS 27 Source, HarmonyOS Source and Windows Source have host implementations; physical-device
evidence remains open. Android and Windows enter paid listings only after their signed artifacts and
device evidence match the same Standard security contract.
`IPADOS-ADAPTER.md` owns the iPadOS constraints.

File transfer is not part of the casting wire today. After capture-to-presentation, input and
recovery are complete across advertised devices, a separate `SC-FILE-v1` capability may reuse
SC-AUTH and session identity but must receive a new record type/key/counter, bounded chunking,
content hashes, resume semantics, quotas and explicit user consent.

## 9. Module design and permitted dependencies

The repository is a modular monorepo. Keep the native project roots and one portable decision
authority; a directory rename does not reduce coupling. Placement rules and owner-local commands
are in `REPOSITORY_MAP.md` and the nearest `AGENTS.md`.

```text
Native GUI ── user intent ──> App composition <── verified commercial grant
    ^                            |
    | typed presentation         v
    +────────────────── Native effect/lifecycle owners
                                 | typed events/completions
                                 v
                      Rust public secure-session API
                                 |
                     Session / Auth / Record / Capability
                      Recovery / Progress / Input / Wire

Website <── public availability + artifact references ── Release owner
License service ──> provider/account ledger ──> device-bound grant
```

Runtime dependencies do not flow back from Core into GUI, commerce, platform SDKs or website.
No native platform imports another platform's implementation. Shared fixtures may exercise several
adapters, but they are not a production compatibility fallback.

Modules with public, native, asynchronous or FFI boundaries document the necessary ownership,
queue, failure behavior and focused check in their nearest existing contract/README. Do not create
a README or command for each small file. Use separate owners for different lifetimes; do not make
every function its own file or add a dispatcher layer merely to meet the size budget.

The composition root creates capture/encoder/session/renderer owners and connects them. It may
select a supported implementation, but it cannot recreate portable authentication, recovery or
capability decisions. Native GUI callbacks send intent and consume projection; network/codec work
has its own queue/worker. Configuration and tests inject effects through existing interfaces.

| Boundary | Input → output | Owner / lifetime |
|---|---|---|
| Discovery → connection | Observed endpoint/path → dial/cancel/timer effects | Native discovery plus Rust recovery, per connection attempt |
| Credential store → auth | Credential/consent result → proof/record preparation effects | Native secure storage plus Rust auth, per session |
| Capture → encoder | Consented surface + real timestamp → encoded access unit | Native capture/codec, per media generation |
| Media → transport | Typed frame → sealed bytes → actual write completion | Rust data plane plus ordered native writer, per session |
| Decoder → progress | Submitted/output/presented facts → typed progress/recovery | Native decoder/render plus Rust progress, per media generation |
| Runtime → GUI | Snapshot → preview/status/fullscreen controls | Native UI, attached to the current session |
| License → composition | Verified device grant → permitted local intent | Commercial owner; never changes OS support or wire semantics |

Changing an internal implementation behind these boundaries should not require editing the other
four platforms. Changing the shared meaning of an input/output does require consumer review.

### Core domain and FFI

`core/src/secure_connection/` owns the connection composition. Domain modules expose typed Rust
events/effects. `core/src/ffi/` translates C records/handles, validates foreign buffers and calls
those modules; it is not another implementation of the state transitions.

Current headers, Rust FFI types and some platform array/byte projections are separate expressions
of the same interface. ABI manifests plus Rust size/offset tests and product behavior probes
already provide coverage. There is still maintenance risk when adding a field or operation:
review all representations together and extend the relevant layout/consumer checks. Future
generated projections should reuse the existing ABI authority incrementally; do not rewrite all
bindings or widen the ABI solely for directory consistency.

Some generic flat JSON parsing currently resides under
`core/src/receiver_progress/wire.rs` and is imported by session/input/media wire modules. This is
a misplaced shared dependency. When related protocol work touches it, extract only the bounded
lexical helper to a neutral owner. Preserve message-specific validators, limits and byte acceptance;
do not start a wholesale parser rewrite or merge schemas into a permissive general parser.

### Native session and media lifetime

The source pipeline is consented capture → encode → Rust frame/record → ordered transport.
The receiver pipeline is Rust frame/record → decode → render → observable presentation feedback.
Receiver progress tracks an arriving anchor and subsequent frames while that anchor is still queued
in the native decoder. Only the anchor's actual decoder output activates progress; retaining later
frame facts does not infer decoding or presentation, and reset/recovery clears the old lineage.
Control/input remain typed, authenticated paths. Session replacement cancels/detaches the old
resource owner before callbacks can affect the new one. Native completion carries the identities
already required by Core; it does not invent additional portable states.

Recovery has two distinct consumers: connection recovery refreshes discovery/redials/replaces the
session; media recovery obtains a reliable anchor and observes receiver acceptance/output.
The native consumers are tracked in `architecture/portable-contracts-v1.json`; inspect their product
call paths and executed checks when changing recovery. A linked wrapper or exported symbol alone
does not prove reconnect, decoder recovery or presented output on a real device.

Receiver admission preserves a current active peer according to the canonical admission policy.
Different receivers retain independent sessions. Discovery card IDs, network addresses and
authenticated peer identity are distinct: `DeviceStore` may group wireless observations, while
the receiver/session owner enforces real admission. Do not add a global singleton lock that
prevents distinct devices from operating concurrently.

Input capture belongs to the receiving UI only where advertised; injection belongs to the native
source effect. Reset/release must clear held input on disconnect, revocation or mode exit.
System shortcuts and exit controls must stay available. Basic pen events are not evidence for an
OS-wide pressure-capable DriverKit/HID implementation.

### Low-latency and display constraints

TCP carries reliable control and recovery anchors. The current Mac/Harmony optional UDP video
path fragments an already encrypted SC-RECORD, not plaintext pixels. Bounded buffering and
dependency-chain loss request a reliable keyframe; do not display a partial reference chain.
Queue pressure, hardware codec output, actual refresh rate and display timing must be measured.
No first-frame time, 120 Hz target or encoder callback alone proves end-to-end latency.

Capture/display changes, foreground/background and permission loss are real lifecycle events.
Preview/fullscreen changes reuse the active media owner. Exit is reachable through native
keyboard/accessibility and an edge affordance. Rendering failure must not be projected as a
presented frame. H.264/HDR/HEVC and high-refresh claims require each platform's actual encoder,
decoder and device evidence.

## 10. Architecture decisions still required

1. Close actual user connection paths, including explicitly entered endpoints as well as discovery,
   and verify reconnect/media recovery through their native consumers on real device pairs.
2. Accept Windows Source on real displays and peers, including slow-writer continuity, stop/restart
   and network interruption. Native fixtures cannot supply physical capture-to-presentation evidence.
3. Replace duplicated/manual adapter representations incrementally when touched, and document
   unsafe FFI ownership contracts. Missing documentation is not proof of an observed memory bug.
4. Make the website an independently built source module through a reviewed path migration;
   preserve one source of public availability and stable URLs.
5. Implement the approved G2-R1 standalone direct-release profile. The existing v3 Store binders still
   require a Mac companion; Android Source+Receiver does not require a Mac at runtime. Keep
   artifact identity, payment evidence and device-pair acceptance explicit when evolving that
   release contract.

These are design follow-ups, not claims that their implementation or release evidence exists.
Project-control records shared interface decisions in PROPOSAL before affected owners implement them.
The Core owner, independent platform owners and integration/interop owner verify code and adoption,
including deferred clients. Reuse their existing isolated native lanes and execute complete pair
runs under `CONTRIBUTOR_WORKFLOW.md`; naming a new session does not require another source fork.
