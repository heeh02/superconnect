# Superconnect interface decisions

The public tree contains the current Superconnect implementation under the MIT license.
The commercial service, native binaries, trusted device credentials and published builds
have separate distribution and verification requirements. See [source scope](SOURCE.md).

## Shared TCP transport

The Windows and Linux endpoints share the same socket implementation. Core
owns Auth, Record, framing, capability/session and recovery decisions and exposes a Rust rlib.
It must remain a pure kernel without sockets, threads, clocks, capture or codec objects.

Use the sibling `transport/` Rust crate for direct TCP effects: numeric endpoints,
connect/listen/read/ordered write, cancellation and explicit write completion. Linux consumes its
Rust API; Windows consumes a separate opt-in versioned transport C ABI outside Core's manifest.
Use the same implementation on both hosts. Queue ownership is single and bounded by item count
and aggregate bytes; do not stack an extra large queue beneath a platform's existing scheduler.
Preserve exact final-ACK completion, failure/cancel cleanup, generation/attempt/write identity and
buffer wiping. Enable TCP_NODELAY on connected and accepted streams, explicitly set accepted-socket
blocking state, and measure the result. No new application wire or cryptographic protocol is needed.

Private development compositions must have honest Windows/Linux identities, distinct data/key
namespaces and a view-only mirror profile. Preserve Standard licensing and the Mac-peer G1 product;
do not pretend a Linux peer is a Mac or issue a fake paid grant. Loopback is not trusted-local:
retain normal pairing/consent and SC-AUTH/SC-RECORD. The two receivers need distinct explicit ports
on the mirrored localhost route; platform endpoint entry must preserve existing default ports.

Adoption: Windows IMPLEMENT in both source and receiver transport consumers; Linux/WSL IMPLEMENT
as the real Rust consumer and native window endpoint. macOS/Android/Harmony NO_CHANGE to current
protocol/Core/transport consumers in this slice; later common-transport adoption requires their
own native checks. iPadOS DEFERRED. Core public ABI/wire semantics NO_CHANGE. The new transport
ABI owns its own contract/smoke tests and does not inflate Core's frozen ABI manifest.

### Numeric endpoint acceptance boundary

The Windows–WSL reference flow uses explicit numeric loopback addresses. The shared Rust API
does not resolve names. The existing Windows hostname adapter retains its synchronous OS resolver,
which predates this transport adoption; cancelling the later Rust dial cannot interrupt that
lookup, so a hostname Stop may wait for the OS resolver. Keep that limitation visible in the
Windows development documentation and do not claim hostname-resolution cancellation from numeric
loopback checks. Replacing the resolver is a separate native follow-up, not a prerequisite for the
selected numeric Windows–WSL casting flow.

### Private pairing recovery boundary

The first Linux development endpoint keeps its OS-random identity and insert-once credentials
in process memory. Connection Stop/reconnect retains them; app exit deliberately creates a fresh
identity on the next launch. It does not read a production profile or claim durable Linux key storage.
The current shared authentication contract persists the responder credential before its final ACK.
If that initial ACK is lost, the peers can retain asymmetric credentials. Preserve this fail-closed
ordering and the prohibition on silently re-enrolling a known peer; do not roll back a responder key
merely because a write reports failure, since delivery may already have occurred. For this private
composition, interrupted-first-pairing recovery is an explicit Linux app restart/fresh identity and
new consent. Verify both the safe same-identity failure and that explicit recovery, and show the
limitation in the development UI/README. This is not a resolution of durable production pairing
recovery, nor a reason to alter Core/wire semantics in the transport slice.

### First-pairing wait budget

Real Linux Source → Windows Receiver enrollment exposed a local adapter timing mismatch: the
Windows receiver requests normal user approval before sending HELLO_ACK, with the existing
75-second Core admission pairing budget, while the new Linux Source expired its initial greeting
after the 10-second authentication budget. The successor approves an adapter-only correction using
those existing constants: Source's initial HELLO response wait uses the pairing budget; a valid
HELLO_ACK re-arms the current token with the authentication budget. Linux Receiver budget values
are unchanged; replacing a platform timer must cancel the previous same-token timer before arming.
The Windows receiver's outer Session clock must also extend to the existing Core-issued pairing
admission deadline before opening consent, instead of preempting it at its 30-second default.
The native extension preserves both generation and token, rejects expired or mismatched timers,
and leaves known-peer timing unchanged. Core, wire and admission policy are unchanged.
Malformed, stale or duplicate responses must not extend the wait. A delayed test-owned approval beyond 10 seconds exercises the
actual runtime path; it does not replace normal interactive pairing evidence.

### Phone mirror window and consented control

Use a compact resizable native desktop mirror fitted to actual visible content geometry, warm theme,
minimal chrome, accessible fullscreen exit and optional diagnostics. Main product screens do not
show session counters/evidence jargon. Rendering and input share scale/offset/rotation; do not infer
content bounds by scanning black pixels or crop valid content to fill a window.
Use canonical INPUT/Record/ownership and public native effects for focused click/drag/scroll where
supported and explicitly consented. ViewOnly stays usable without Accessibility/control permission;
release held input on focus loss, disconnect or revocation. No shell-injected production control,
phone rooting, unlock bypass or claim of universal OS injection.

This existing desktop interactive-mirror GUI decision is outside Rust. It does not turn every
platform Preview flag on or authorize a new wire API. Keep other clients' defaults and review only
actual affected consumers. PRODUCT_EXPERIENCE_V1 remains the experience specification, not a new
blanket redesign before first-frame repair.

Mac permissions use the existing native owner and actual refresh on return from System Settings.
Source needs capture consent; Receiver does not require screen recording. In-window pointer capture
alone does not require Mac Accessibility. Preserve stable installation/signing identity; root and
Standard permissions are separate. No impersonation, TCC database edits, routine consent reset or
mapping every capture failure to permission denied.

#### G2-S1 approved Harmony Store runtime extension

Decision 2026-09-13: **APPROVED_FOR_IMPLEMENTATION**, not deployed, registered or release-qualified.
G2's commercial owner and Harmony platform owner jointly established that the legacy Store route and the
selected CommercialPlatform Runtime are incompatible. Approve an explicitly versioned/negotiated
Store extension in that existing commercial Runtime/SDK and a Huawei authoritative provider;
do not revive the retired service, substitute an origin or add a casting Core/wire API.

Decision input: `529d87d5`, `release/submission/mac-harmony/harmony/runtime-store-interface-proposal.md`,
SHA-256 `3084f992254a7f9d9eaa9cb4880442c2ed90f3a9f70807ff1bb85644c4416df5`.
The controller reviewed the complete joint proposal and current architectural boundaries, not a
fresh audit of every implementation. Source evidence is owner-reviewed; real provider/device
evidence remains outstanding.

- Commercial owner owns negotiation, SDK action/result types, stable opaque account binding,
  purchase context, provider verification/notifications and existing durable ledger/license flow.
  Use a fresh negotiated contract revision/capability; current Direct v1 and separately gated v2
  keep their meaning. Unknown/unsupported Store capability must not fall back to Direct checkout.
  Freeze the concrete schema/SDK version and one canonical purchase/restore example in the existing
  commercial authority before the Harmony owner consumes it; this mechanical version/DTO selection does not need
  another controller ACK when it remains inside this decision.
- Approve distinct identifiers: application `superconnect`, target `superconnect.harmonyos.appgallery`,
  bundle `com.superconnect.pad`, audience `com.superconnect.harmony`. Production origin/issuer is
  `https://commercial.geminihe.org`; these names are design reservations, not real AGC app IDs,
  product registration, deployed config or keys. Preserve isolated Sandbox trust/environment.
- Separate stable opaque `applicationUserName` from short-lived `developerPayload` context. Bind
  fresh purchases to authenticated account/application/target/environment; preserve original
  `jwsPurchaseOrder` and explicitly map native `purchaseOrderId` to the provider's `orderId`.
  Native SDK and authoritative server definitions determine exact encoding/size/API requirements;
  verify the selected HarmonyOS IAPKit version, not Android HMS or subscription-only examples.
- Treat references and decoded fields as untrusted. Authoritative app/product/type/environment,
  signature, revocation and account binding must pass before the existing BillingFact/Entitlement
  is accepted. Each genuine purchase has one durable delivery; duplicate submission may return the
  same accepted result without granting twice. Account control and native parsing never prove payment.
- `durableAccepted` and `canFinish` are explicit results, independent of `changed`. A valid duplicate
  can acknowledge its outstanding delivery obligation. Only the current accepted obligation may
  be finished; native `requiresFinish` is a hint, not authority. Failed finish does not revoke an
  accepted entitlement; retain the obligation using existing owners, without an unbounded retry loop.
- Historical restore uses verified original transaction plus persistent account binding, not an
  expired short-lived context. Merge CURRENT/UNFINISHED finish obligations with OR. Missing or
  conflicting historical binding cannot silently attach the purchase to the current caller from
  receipt possession alone; use a verified migration/recovery rule or return a specific conflict.
  Keep existing deleted-account/no-resurrection rules and require current device proof for a grant.
- Refund/revocation follows the existing verified ProviderInbox path. Standard grants remain device
  bound with their existing expiry/offline rules. Keep the two NONCONSUMABLE SKU identities and
  actual verified 28/68 product mapping; 666 has no runtime grant and no Store-to-Direct bypass.

The assigned Harmony platform owner owns native IAPKit effects, raw result preservation, DTO mapping,
completion/restore and HUKS/Asset/UI. G2 owns actual AGC inputs and end-to-end evidence; the existing
commercial owner remains the only backend/SDK writer. Positive purchase/duplicate/old restore and
wrong binding/app/environment, finish failure and revocation regressions must exercise this real
composition, with old Direct compatibility retained. Missing Live/Store/signing/device inputs are
not implementation approval blockers, but remain blockers to those release claims.

Huawei's [server data model](https://developer.huawei.com/consumer/cn/doc/doccenter-capabilities/api/iap-server-data-model)
distinguishes environment, order/token and app identity; its
[delivery confirmation](https://developer.huawei.com/consumer/cn/doc/doccenter-capabilities/api/iap-confirm-purchase-for-order)
follows actual entitlement delivery. These support the boundary; the implementing owner still
verifies full current API declarations and selected environment before freezing the adapter.

#### G2-R1 approved Direct release and update profile

Decision 2026-09-13: **APPROVED_FOR_IMPLEMENTATION**, not a published release or permission to
weaken Store gates. Input: `ef0f9a025d0224cb79b7fc8f3e58a424774f9f7f`,
`release/submission/mac-harmony/harmony/direct-update-release-gap.md`, SHA-256
`1f6a84d3a9d6b15928a4f09e974d0498d862e31ab8f7f50d8d39d86a3a8492d0`.
Approve a new explicit Direct profile/revision in the existing manifest/receipt/binder family.
G2 freezes its unused contract version, discriminator and native/website-consumed example in the
canonical schema; existing Store v3 remains callable with unchanged channel meaning and negative
cases. Old readers reject an unknown profile instead of interpreting it as a Store artifact.

- Direct releases may contain a standalone platform artifact; no artificial Mac companion, Store
  flight/listing or per-buyer Store receipt is required to describe a Direct installation package.
  Actual interop evidence still names its peer. Runtime commercial authorization and verified
  provider/catalog evidence stay separate from public package/compatibility identity.
- Bind clean source, Standard product, actual roles/capabilities, platform/architecture, native
  version/build, release/channel identity, installed application identity, package bytes/hash,
  platform signer/inspection, Core compatibility and exact public Runtime config/trust selection.
  Never include user account/order/license secrets in a public release manifest or update feed.
- Mac inspection binds the actual signed/notarized app contents to the signed Sparkle archive;
  Windows inspection binds the executable/payload to the real NSIS installer and Authenticode
  identity; Android Direct binds the APK/package/version/signer without fake AppGallery identity.
  Native owners implement inspections/packaging; G2 does not substitute self-reported fixture facts.
- Reuse content-addressed immutable artifacts and inspection receipts. **Feeds are different:**
  a stable appcast/update URL may advance through a reviewed atomic deployment, with the previous
  feed snapshot retained. Never overwrite an artifact at an existing content-addressed URL or
  require create-only appcast publication that prevents all subsequent upgrades.
- Generate updater metadata from accepted artifact facts, using each selected updater's signature
  format and verified version comparison. Keep stable/beta and root identities separate; public
  Direct profile admits Standard only. Updating a package is not a licence purchase or entitlement.
- Website owner extends its existing generator/checker/publication record together to admit an
  exact declared set of approved update paths. Reject undeclared files, path/channel substitutions,
  private root/debug packages and mismatched package metadata; do not simply disable exact-set checks.

G2 owns the additive release schemas/tooling after checking current path ownership with the integration and
website owners; native packaging/updater code stays with the platform owners, website publishing with website owner.
G2 integration ownership clarification: the existing `Superconnect HarmonyOS 上架与付费交付`
task, role `qa-release-owner`, is also the independent G2 integration/QA owner. No third coordinator
or G1 handoff is required. It may integrate its reviewed Direct packet on its own G2 branch and
owns that branch's G2 changes to `qa/gates/release-v1.json`,
`qa/baselines/test-inventory/general-tests.txt` and `execution-edges.txt`. Include other inventory
outputs only when the canonical generator demonstrably changes them; explain and review that delta.
This grants no writes into G1's worktree or ownership of native/Core source. At a later common
merge, affected metadata owners reconcile generated results once; never replace another branch's
whole manifest/baseline with G2's copy or require G1 to integrate this unrelated packet now.
Direct checks must remain explicitly selected G2/release checks, not added to G1's default required
closure. If the existing manifest cannot express that separation, use the current standalone Direct
entry for development and propose the smallest selector change before altering runner semantics.
An inherited unregistered Harmony fixture must be checked against its actual entry/owner and
registered through the canonical generator where valid, not ignored or satisfied by hand-written
hashes. Existing blockers remain explicit; no full-GREEN claim from a partial inventory run.
Implementation authors cannot supply their own independent review. G2 uses a separate Sol Max or
Astra reviewer for its combined gate/inventory/CLI changes, then the approved private push guard.
This is source-integration authority only: native config parity, official inspectors, signed
artifacts, device upgrades and publication remain independently qualified. All new general checks
use a verified owned-server environment. Restored 5070 access does not turn historical results into
new execution evidence or require rerunning unaffected completed checks.
One complete positive CLI→receipt→generated feed→publication fixture plus material wrong-channel,
tampered-payload/identity and Store compatibility cases must cover the real entry path. Formal
artifact inspection, N→N+1 data/permission preservation, device evidence and required independent
human review still precede protected merge/release. No certificate purchase, Live charge or public
package is authorized solely by these design decisions. G1 proceeds independently.

[Sparkle publishing](https://sparkle-project.org/documentation/publishing/) defines the signed archive
and evolving appcast; use that native format, not the historical companion JSON as an appcast.

## Three interface boundaries

| Boundary | Shared contract | Native responsibility / prohibited duplication |
|---|---|---|
| Rust to adapter, in one process | Versioned typed events, effects, snapshots and borrowed data through existing C ABI | Map Swift/JNI/NAPI/C++ types; no shadow reducer, crypto or JSON authority |
| Adapter to OS and GUI | Native effect ports with equivalent fact meanings, ownership and completion | Socket/timer/storage/capture/codec/render/input/permission/window effects; no universal OS class hierarchy required |
| Device to device | Canonical framed, authenticated, negotiated wire messages | Carry Rust-produced bytes; never transmit C struct memory or call another platform's implementation |

### In-process and native effect obligations

1. Reuse existing domain APIs. Public records use the version/size/reserved-field rules of their
   headers; preserve UInt64 identity losslessly through language bindings. ABI target/variant
   identity validates the local library-binding pair, not equality between different peer CPUs.
2. A mutable Core handle has one serial owner. Drain its effects as the ABI requires. OS workers
   return typed completion on that owner's queue; do not block that queue while waiting for a
   callback that itself needs the queue or lock.
3. Carry the operation, generation, timer or frame identity already required by that domain.
   Do not add a universal token stack to every internal call. A callback from a replaced owner
   cannot mutate its replacement; native shutdown closes/cancels its resources.
4. `ScSecureInboundViewV1.payload` is borrowed until consume/free. Copy before releasing the view
   or handing data to asynchronous work. Owned output and temporary secrets follow their existing
   free/wipe contracts; avoid redundant copies and repeated validation of trusted typed values.
5. Report facts at the actual boundary: ordered socket write completion, capture timestamp,
   encoded access unit, decoder submission/output, render submission and observable presentation
   are different facts. Queue admission is not completion. No decoder callback proves optical
   scanout or end-to-end latency.
6. GUI sends intent and projects state; composition connects existing native owners to Rust.
   Raw keyframe identity is a fact; Core owns progress-anchor activation at decoder output.
   Progress diagnostics and presentation projections do not command or gate native codec work.
   Enhanced marker-to-decoder correlation follows SCAPI-007's actual per-consumer adoption below;
   its absence does not block ordinary unmarked media.
7. Platform port documents identify inputs/outputs, owner, queue, buffer lifetime, bounds,
   ordinary failure and the production regression. Keep them in the existing module README or
   interface; do not create a framework or per-function document to satisfy this checklist.

### Peer handshake and compatibility obligations

The direct casting path is transport, hello/hello_ack, optional enrollment and mutual auth,
Record preparation/activation, encrypted capability negotiation, Ready, video configuration and
media/input. Detailed fields remain in the wire specs, not this summary.

- Initiator/responder and Source/Receiver are separate concepts. Current direct compositions pair
  a Source initiator with a Receiver responder. Reversing a direction establishes the appropriate
  session on the other device; this is not an unimplemented live role-switch command. Same-OS
  devices use the same contracts, not platform-name exceptions.
- Observe the peer Record version through Core. The responder's final auth ACK completion means
  the native writer completed, not enqueued. The initiator verifies the received mutual proof.
  On each side Core then controls material preparation, activation and capability release.
- For untrusted connections, capability/Ready require active SC-RECORD. Before activation only
  the existing handshake allowlist is accepted; afterward CONTROL/VIDEO/INPUT must be encrypted.
  A missing required security capability rejects the connection; no platform plaintext fallback.
- Route one Core-exposed frame at a time. After consumption, resolve transition-gating asynchronous
  work before draining coalesced bytes with `push(NULL, 0)`. Ordinary bounded media writes do not
  require a new global synchronous barrier. Keep the existing domain completion semantics.
- Rust classifies CONTROL and negotiates the intersection of already-authorized local effects,
  peer capabilities and intent. Local commercial composition filters permissions before this;
  price, email, provider, order and grant contents never enter the casting protocol.
- Use each role's existing negotiation path and explicit advertisements. Android/Windows Source
  currently require v2; their receivers support v1/v2. Do not promise all-role v1 fallback.
  Unsupported options reject or use a documented fallback; malformed selected v2 never silently
  downgrades. Local session generation is not automatically the peer's negotiation generation.
- `mediaRecoveryVersion=0` or absence does not forbid ordinary encrypted `request_keyframe` and
  reliable TCP IDR recovery. The enhanced anchor/accepted/output transaction is used only where
  negotiated. Do not require its marker to recognize every ordinary keyframe.
- Media starts only after negotiated readiness and the required video-configuration completion.
  Input is allowed only for supported negotiated policy; network receipt or decoder submission
  cannot be relabelled as displayed output. Peer and local completions retain separate identities.

## API register

Status: PROPOSED -> APPROVED -> IMPLEMENTED -> INTEROP_VERIFIED. DEFERRED and RETIRED are explicit
alternatives. IMPLEMENTED is scoped to the named component and implementation SHA: a Core API
needs executable public-ABI behavior evidence; client adoption needs an actual product consumer.
Neither implies the other. INTEROP_VERIFIED applies only to named directions/artifacts/scenarios.
Release readiness is a separate acceptance decision.
Per-client adoption uses IMPLEMENT, NO_CHANGE, NOT_APPLICABLE or DEFERRED with reasons.

The initial entries below summarize owner reports at the baseline, not a fresh full-code audit.
Existing API implementations are distinguished from not-yet-approved new abstractions. First-wave
owners must reconcile their assigned rows; a wrapper or exported symbol alone cannot close adoption.

| ID | Contract / authority | Initial implementation status | Consumers / remaining qualification |
|---|---|---|---|
| SCAPI-001 | Secure connection; `core/include/superconnect_secure_connection.h` | IMPLEMENTED, source-reported at baseline | Existing five-client runtime paths are documented; platform/Core owners verify active consumers; iPadOS deferred |
| SCAPI-002 | Capability intent; `core/include/superconnect_capability_intent_v2.h`, `proto/CAPABILITY-INTENT-V2-WIRE.md` | IMPLEMENTED, source-reported | Per-role v1/v2 adoption must be named; codec support is not support for every topology |
| SCAPI-003 | Receiver progress/presentation; `core/include/superconnect_receiver_progress.h`, `core/include/superconnect_receiver_presentation.h` | IMPLEMENTED; one scoped interop result below | Platform callbacks report actual stages; no universal optical-presentation claim |
| SCAPI-004 | Connection/media recovery; `core/include/superconnect_connection_recovery.h`, `core/include/superconnect_media_recovery.h` | IMPLEMENTED, adoption varies | Ordinary keyframe recovery and enhanced transactions stay distinct |
| SCAPI-005 | Input ownership; `core/include/superconnect_input_ownership.h` | IMPLEMENTED, source-reported | Native capture/injection availability limits each direction |
| SCAPI-006 | Native effect ports described above | APPROVED | Existing native interfaces implement individual ports; this row approves common obligations, not a new universal SDK |
| SCAPI-007 | Receiver enhanced marker-to-decoder correlation | IMPLEMENTED Core; Android source/host adoption accepted in D3 | Android candidate 6f2df302; device adoption unverified; Windows enhanced adopter parked/HOLD; no enhanced interop claim |
| SCAPI-008 | Remote rendezvous/relay traversal | DEFERRED | Preserve transport separation; no remote-service or relay implementation claim |
| SCAPI-009 | Verified license to composition; `docs/COMMERCIAL-AUTHORIZATION.md` | IMPLEMENTED, source-reported; live provider qualification separate | Commercial module, not casting Rust; external provider choice stays with payment owner |

Implementation identity caveat: the governance checkout is not the product candidate.
SCAPI-007 implementation was delivered at `b6fba81e`; its header and consumers must be read at
the delivered product revision, not assumed present in every older governance branch. Android
source/host adoption is not device acceptance; Windows enhanced OUTPUT_ACK remains HOLD.
Ordinary unmarked reliable IDR must not depend on enhanced correlation completion.

Carry-forward qualifications from the D1 source reviews: Android/Windows Source require v2;
Mac Receiver ordinary recovery is implemented without a universal presentation/optical or enhanced
ACK claim; Windows Source is view-only. Mac config-write/first-AU and Android decoder-readiness
boundaries were identified for qualification, not proven universal failures. Revisit only a real
affected consumer; do not turn these notes into new global per-frame barriers.
The scoped Windows WGC → Android emulator recovery result `20260909T050343Z` had Windows
Source mediaRecoveryVersion=0 and lab-overlay provenance; it proves neither enhanced ACKs nor
a clean signed release. Linux client and iPadOS current-stage adoption remain DEFERRED; host ABI
tests do not create a Linux client. Full historical source reports remain in Git before this reset.

## Requesting or changing an API

For casting, the affected platform owners and integration owner reconcile existing interfaces, with
the Core owner for portable questions. Only a demonstrated public API/wire/shared-semantics gap
needs one joint proposal; unchanged-interface bug fixes proceed within the approved stage:

```text
API ID / proposal revision / owner / base SHA:
Real user flow and consumer; why the existing interface is insufficient:
Proposed input -> output; completion/ownership/failure semantics:
Placement options: native local / shared UI or commercial / Rust / wire change:
Affected clients and roles; paused-client compatibility:
Smallest behavior acceptance or regression; migration/removal plan:
Affected owners' and Core/integration conclusion; why existing interfaces cannot resolve the need:
```

Project-control decides placement and records APPROVED, revise, or DEFERRED with a reason. Astra
reviews portable/ABI/wire proposals; affected native owners confirm consumer feasibility. A new header symbol is
not the default solution. Existing-interface fixes, native helpers, environment setup, command
errors, tests and legitimate generated metadata are solved by the assigned owners within the agreed stage.
They do not require root arbitration at each step. New cost, destructive action or other authority
outside that stage still requires the appropriate approval; ordinary tooling failures do not.

Once approved, the task packet pins the register revision and exact source base. A lane discovering
a contract gap reports it before changing public meaning; it may continue independent approved
work. An amendment pauses only affected consumers, not every unrelated task. Do not require the
maintainer to answer ordinary implementation choices already within the approved goal.

## Incremental migration to Rust

Move logic when multiple real consumers duplicate the same portable decision or show semantic
drift, and its inputs can be expressed without native frameworks. Prefer an existing Core domain.
Keep capture, codec resources, sockets, UI and platform permission policy native.

For one bounded behavior: capture current acceptance -> approve typed contract -> implement and
test Core -> migrate named adapters -> cross-test -> remove replaced policy. Temporary compatibility
bridges need an owner and removal condition; never keep two authoritative reducers indefinitely.
New consumers may arrive incrementally, with unmigrated/deferred ones recorded honestly. No mass
binding generator, parser rewrite or speculative recovery framework accompanies a small migration.

### SCAPI-007 Core-R1 R2 approval

This retains the approved R2 semantics following the historical Astra/A/B reports at `e3b24a56`,
not a new implementation dispatch. Current Core/client status is the API register above. Reuse the media_recovery domain with one
small receiver-facing owner; do not widen the old Source handle or add a general recovery framework.
This replaces duplicated Android `ReceiverRecoveryAnchor` / Windows `ReceiverRecoveryTracker`
correlation, not progress-anchor activation, codec admission or keyframe scheduling.

- Media binding is the existing adopter owner lifetime. Begin/close clears epoch, correlation and
  watermarks. A separately represented binding generation is needed only when that lifetime does
  not already isolate the handle; no new universal token stack.
- The first complete, authenticated and validated v2 VIDEO metadata establishes the binding's
  streamEpoch. A pending enhanced marker may arrive first but cannot establish or change it.
  Mismatch rejects only enhanced correlation, not ordinary media. A new epoch requires an explicit
  new media binding, not a numerically larger marker or a decoder-only reset.
- Within the bound epoch, higher recoveryId replaces; at equal recoveryId only higher sourceFrameId
  replaces. Equal tuple is idempotent, lower tuple ignored. Retain completed watermarks until the
  media binding ends. Source timeout legitimately retries one recoveryId with a higher frame ID.
- Observe/bind does not consume the tuple. Failed native submission has no accepted fact, so the
  same full tuple may retry in the same decoder generation. Successful accepted then output facts
  emit their exact ACK identities at most once. Both adopters have this callback order; do not
  invent accepted or add a reordered-output buffer. Native pending entries carry the full tuple.
- Marker-triggered decoder replacement is one serial correlation decision: validate epoch/tuple,
  bind the target decoder generation and replace the old in-flight tuple before native rebuilding.
  Rejection must precede an enhanced rebuild. Do not immediately erase the newly armed tuple via
  a generic reset callback. An independent decoder-only reset clears in-flight correlation but
  preserves binding epoch/watermarks; late old-decoder output cannot ACK the new owner.
- Keep only scalar identities, no caller buffers/callbacks/clock/socket. Return bounded caller-owned
  ignored/rejected/bound/accepted-ACK/output-ACK results. Existing canonical recovery wire codecs
  encode ACKs. Ordinary unmarked reliable IDR, progress and media flow stay independent.
- Astra selects the smallest additive C representation in the existing domain/header, preserves
  old symbols/layouts and supplies canonical ABI generation plus Core/FFI tests. Consumer adoption
  waits for the reviewed interface handoff; do not guess offsets or alter existing event semantics.

Current adoption: Android source/host accepted; Windows enhanced OUTPUT_ACK remains HOLD;
Mac/Harmony ordinary Receiver paths do not require this optional enhanced adopter. Preserve their
existing ABI/wire. iPadOS is DEFERRED; Linux client NOT_APPLICABLE. This does not restart completed
Android work or suspend active Harmony G1 work. For an affected adopter, focused cases are
duplicate/completed tuple, same-recovery higher-frame retry, marker/epoch mismatch, rejected native
submit then same-tuple retry, decoder replacement, exact accepted/output and ordinary unmarked IDR.
Use existing tests/vectors on the assigned execution server, then a named directed scenario; no new blanket test matrix.

Shared keyframe-trigger scheduling is a separate possible proposal, not part of Core-R1.
Encoder, network, decoder and display measurements must also guide latency work; Rust alone cannot
guarantee low end-to-end latency.
