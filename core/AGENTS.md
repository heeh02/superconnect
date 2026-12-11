# Core owner

Apply the repository contract; role: `core-owner`.
The independent persistent Core task owns this role under [PROPOSAL](../docs/PROPOSAL.md); it may use
GPT-6 Astra with xhigh reasoning for approved Core work. Coordinate directly with the affected
platform consumer and integration-test owner; give reviewed results to the integration-test owner
for the joint final report, not step-by-step root updates. A new API/Core-upgrade request includes a
reproduced integration failure, actual consumers and the smallest proposed contract before
project-control decides it. Inspect source and return exact consumer/check evidence.
Use the shared communication contract; do not treat a task message, an old approval or
tool availability as a resumed assignment while the maintainer has paused execution.
Project-control owns the proposal register; submit amendments rather than editing its decisions.
Prefer existing Core domains and measured bottlenecks; native OS effects do not migrate into Core.
Read `../docs/SECURE_CONNECTION_RUNTIME.md`, relevant `../proto/` specs and `abi/README.md`.

Keep reducers, domain types and wire validation inside their feature modules.
`src/ffi/` owns C representation, pointer/length validation and conversion; it must not become a
second reducer. `include/` and ABI surfaces are public compatibility inputs.
Core has no native framework, GUI, commerce or provider dependency.

Reuse existing shared parsing primitives; do not import a feature's private parser as general
infrastructure. A parser move must preserve byte acceptance/rejection with protocol vectors.
Do not replace all parsers or ABI bindings in a single cleanup PR.

Document unsafe API preconditions, ownership, lifetimes, aliasing and serialization requirements
where they apply. Prefer typed adapter calls over platform-maintained field offsets.
ABI changes include the canonical generator and real C/Rust/consumer behavior checks.

Use pinned Rust through `../tools/with-rust-toolchain.sh`. Select relevant tests first; use
`../tools/check-core-abi.sh`, `../tools/check-secure-connection-runtime.sh` and protocol gates for
affected public contracts. Shared changes require all five adoption decisions.
