# Superconnect interface decisions

This document records design decisions, interface obligations and scoped historical evidence.
Current task ownership, blockers, handoffs and approvals belong in Issues and PRs using the
[contributor workflow](CONTRIBUTOR_WORKFLOW.md). A design decision or historical handoff does not
start or resume implementation. Follow the maintainer's current scope and any pause.

As of 2026-12-12, Superconnect is free and open source under the MIT license. The default
app exposes all implemented capabilities subject to device support, explicit consent and
authenticated peer negotiation. Existing public builds have their own signatures and scope.
See [source scope](SOURCE.md) and [release requirements](RELEASING.md).

## Product scope and resumption (2026-12-28)

Product development is paused. Repository organization and project-specific workstation cleanup
are final maintenance tasks, not a resumption. This document does not authorize feature work,
builds or tests. Resume only under a current maintainer instruction recorded in the relevant
Issue/PR; use the [maintenance and resumption index](PROJECT_MANAGEMENT_PLAN.md) for blocker and
draft-PR pointers. Resume from GitHub source and its linked records; no existing workstation
checkout or private file library is a prerequisite.

The retained product priorities are Windows, macOS, Android and native HarmonyOS as connected
products: shared protocol, real native lifecycle, explicit consent, low-latency media and usable
device workflows. Preserve Linux/WSL and iPadOS; iPadOS implementation/build work remains DEFERRED
unless explicitly activated. The broader product scope retains the earlier Windows–WSL development
slice's authentication and authority boundaries. No platform gains a second protocol.

For subsequently authorized builds/tests, follow [CONTRIBUTING](../CONTRIBUTING.md) and use the
execution environment explicitly authorized for that task. Historical 5080 Windows/WSL results
do not imply that its project workspace or toolchains remain available. Record native Apple and
Huawei SDK/device availability explicitly; host-side tests do not substitute for those environments.
Hosted Actions remain manual-only and must not be dispatched for this work. Keep unbuilt native
changes in draft PRs.

The dated [productization audit](audits/productization-20261228.md) records inspected bugs,
build evidence, directed interoperability results and external blockers at its stated revisions.
Use the linked [Issues](https://github.com/heeh02/superconnect/issues) and
[PRs](https://github.com/heeh02/superconnect/pulls) for their current status and the next authorized
task; the audit is not a live assignment register. Only exact tested source/package identities
support an acceptance claim. Historical decisions below continue to explain constraints, but
historical evidence does not automatically validate a current build. A development snapshot is
not a formal release.

## Reconnection pacing decision (2026-12-12)

Approved for the free preview. With the Android Standard sender streaming to
the Windows receiver, losing the emulator forwarding route produced repeated
dial groups about 250 ms apart for a minute. Each discovery produces a new
endpoint handle. Treating each handle as a new path reset the retry delay.

Keep the existing timer, event and wire APIs. An elapsed retry advances the
configured schedule. A speculative next timer cancelled by a discovery result
does not consume another delay. The last delay repeats until the recovery
window closes. A new network path or successful dial resets backoff. Preserve
the separate overall recovery window and immediate user cancellation.

Android and Windows adopt the corrected reducer and exercise it on the host.
Mac and Harmony use the same recovery ABI on rebuild and need native follow-up.
iPadOS is deferred. The Linux development peer has no matching recovery
consumer. This change grants no authority to resume sharing or skip pairing.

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
namespaces and a view-only mirror profile. Keep the Mac-peer test product isolated.
A loopback address or forwarded USB socket is not proof of peer identity. All TCP routes
retain normal pairing/consent and SC-AUTH/SC-RECORD. The two receivers need distinct explicit ports
on the mirrored localhost route; platform endpoint entry must preserve existing default ports.

Adoption: Windows IMPLEMENT in both source and receiver transport consumers; Linux/WSL IMPLEMENT
as the real Rust consumer and native window endpoint. macOS/Android/Harmony NO_CHANGE to current
protocol/Core/transport consumers in this slice; later common-transport adoption requires their
own native checks. iPadOS DEFERRED. Core public ABI/wire semantics NO_CHANGE. The new transport
ABI owns its own contract/smoke tests and does not inflate Core's frozen ABI manifest.

### Numeric endpoint acceptance boundary

The Windows–WSL reference flow uses explicit numeric loopback addresses. The shared Rust API
does not resolve names, so numeric loopback checks do not establish hostname-resolution behavior.

The earlier synchronous Windows resolver limitation is superseded. The current
[Windows README](../windows/README.md) documents asynchronous Winsock resolution, one ten-second
deadline shared by lookup and numeric TCP attempts, and cancellation/discard of late results on
Stop. A legacy Windows name provider may continue internal work after cancellation; callback
storage remains independent of the session. Preserve that qualification. The controlled numeric
Windows–WSL path remains independent of DNS and does not substitute for native resolver checks.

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
after the 10-second authentication budget. The approved adapter-only correction uses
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

### Distribution and identity

Windows x64 and Android arm64 are the initial public preview targets. Desktop and mobile
builds retain their distinct platform and package identities. Do not distribute test-only
root or internal interoperability compositions. Preview files must state their signature
status and supported architecture.

Stable packages and updates require content hashes, platform inspection and verified channel
and predecessor metadata. Bind the running package to the approved source, retain signing
keys outside Git and reject wrong-channel packages, downgrade attempts and mismatched input
hashes. See [release tooling](RELEASING.md) for signed-device and store checks.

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
  peer capabilities and intent. The platform must also enforce user consent and OS permissions.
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

The entries below summarize historical owner reports at their baseline, not a fresh full-code
audit or a task assignment. Existing API implementations are distinguished from not-yet-approved
new abstractions. An active change must reconcile its affected rows against actual consumers and
record the result in its Issue/PR; a wrapper or exported symbol alone cannot close adoption.

| ID | Contract / authority | Initial implementation status | Consumers / remaining qualification |
|---|---|---|---|
| SCAPI-001 | Secure connection; `core/include/superconnect_secure_connection.h` | IMPLEMENTED, source-reported at baseline | Existing five-client runtime paths are documented; platform/Core owners verify active consumers; iPadOS deferred |
| SCAPI-002 | Capability intent; `core/include/superconnect_capability_intent_v2.h`, `proto/CAPABILITY-INTENT-V2-WIRE.md` | IMPLEMENTED, source-reported | Per-role v1/v2 adoption must be named; codec support is not support for every topology |
| SCAPI-003 | Receiver progress/presentation; `core/include/superconnect_receiver_progress.h`, `core/include/superconnect_receiver_presentation.h` | IMPLEMENTED; one scoped interop result below | Platform callbacks report actual stages; no universal optical-presentation claim |
| SCAPI-004 | Connection/media recovery; `core/include/superconnect_connection_recovery.h`, `core/include/superconnect_media_recovery.h` | IMPLEMENTED, adoption varies | Ordinary keyframe recovery and enhanced transactions stay distinct |
| SCAPI-005 | Input ownership; `core/include/superconnect_input_ownership.h` | IMPLEMENTED, source-reported | Native capture/injection availability limits each direction |
| SCAPI-006 | Native effect ports described above | APPROVED | Existing native interfaces implement individual ports; this row approves common obligations, not a new universal SDK |
| SCAPI-007 | Receiver enhanced marker-to-decoder correlation | IMPLEMENTED Core; Android source/host adoption accepted at the named historical candidate | Android candidate 6f2df302; device adoption unverified; Windows enhanced adopter parked/HOLD; no enhanced interop claim |
| SCAPI-008 | Remote rendezvous/relay traversal | DEFERRED | Preserve transport separation; no remote-service or relay implementation claim |
| SCAPI-009 | Retired in the free edition | REMOVED | Reserved identifier, no runtime consumer |

Historical implementation identity: a documentation revision is not a product candidate.
SCAPI-007 implementation was delivered at `b6fba81e`; its header and consumers must be read at
the delivered product revision, not assumed present in another checkout. Android
source/host adoption is not device acceptance; Windows enhanced OUTPUT_ACK remains HOLD.
Ordinary unmarked reliable IDR must not depend on enhanced correlation completion.

Carry-forward qualifications from the historical source reviews: Android/Windows Source require v2;
Mac Receiver ordinary recovery is implemented without a universal presentation/optical or enhanced
ACK claim; Windows Source is view-only. Mac config-write/first-AU and Android decoder-readiness
boundaries were identified for qualification, not proven universal failures. Revisit only a real
affected consumer; do not turn these notes into new global per-frame barriers.
The scoped Windows WGC → Android emulator recovery result `20260909T050343Z` had Windows
Source mediaRecoveryVersion=0 and lab-overlay provenance; it proves neither enhanced ACKs nor
a clean signed release. Linux client and iPadOS adoption were DEFERRED at that historical stage;
that statement is not the status of the later experimental Linux/WSL endpoint described under
Shared TCP transport and in the [Linux README](../linux/README.md). iPadOS remains DEFERRED.
Host ABI tests do not prove a native client. Full historical source reports remain in Git.

## Requesting or changing an API

For casting, the affected platform owners and integration owner reconcile existing interfaces, with
the Core owner for portable questions. Only a demonstrated public API/wire/shared-semantics gap
needs one joint proposal; unchanged-interface bug fixes proceed within the approved stage:

```text
API ID / proposal revision / owner / base SHA:
Real user flow and consumer; why the existing interface is insufficient:
Proposed input -> output; completion/ownership/failure semantics:
Placement options: native local / shared UI / Rust / wire change:
Affected clients and roles; paused-client compatibility:
Smallest behavior acceptance or regression; migration/removal plan:
Affected owners' and Core/integration conclusion; why existing interfaces cannot resolve the need:
```

The maintainer decides placement and records APPROVED, revise, or DEFERRED with a reason in the
Issue/PR. Core and affected native reviewers assess portable/ABI/wire proposals and actual consumer
feasibility. Sensitive Core/ABI/auth/record/wire/security/release changes require independent human
review under CONTRIBUTING; automated review supplements it. A new header symbol is not the default
solution. Existing-interface fixes, native helpers, environment setup, command errors, tests and
legitimate generated metadata stay with the assigned owners within the authorized scope.
They do not require maintainer arbitration at each step. New cost, destructive action or other
authority outside that scope still requires the appropriate approval; ordinary tooling failures do not.

Once approved, the Issue/PR records the register revision, owner, owned paths and exact source
base. A lane discovering a contract gap reports it before changing public meaning; it may continue
independent approved work. An amendment pauses only affected consumers, not every unrelated task. Do not require the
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

This retains the approved R2 semantics following the historical review at `e3b24a56`,
not a new implementation dispatch. Recorded Core/client qualifications are in the API register above. Reuse the media_recovery domain with one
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
- The Core owner selects the smallest additive C representation in the existing domain/header, preserves
  old symbols/layouts and supplies canonical ABI generation plus Core/FFI tests. Consumer adoption
  waits for the reviewed interface handoff; do not guess offsets or alter existing event semantics.

Recorded adoption: Android source/host accepted; Windows enhanced OUTPUT_ACK remains HOLD;
Mac/Harmony ordinary Receiver paths do not require this optional enhanced adopter. Preserve their
existing ABI/wire. iPadOS is DEFERRED; this enhanced adopter is NOT_APPLICABLE to the Linux client.
These design records do not restart completed work, resume paused tasks or suspend unrelated
authorized work. For an affected adopter, focused cases are
duplicate/completed tuple, same-recovery higher-frame retry, marker/epoch mismatch, rejected native
submit then same-tuple retry, decoder replacement, exact accepted/output and ordinary unmarked IDR.
Use existing tests/vectors on the assigned execution server, then a named directed scenario; no new blanket test matrix.

Shared keyframe-trigger scheduling is a separate possible proposal, not part of Core-R1.
Encoder, network, decoder and display measurements must also guide latency work; Rust alone cannot
guarantee low end-to-end latency.
