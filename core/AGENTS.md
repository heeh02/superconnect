# Core module

Apply the [contribution rules](../CONTRIBUTING.md) and
[Issue/PR workflow](../docs/CONTRIBUTOR_WORKFLOW.md). Own only the Core paths assigned in the
current task. Record the source base, affected consumers and design decision in its Issue/PR;
coordinate shared changes with the affected platform and integration owners. An old or delegated
task message without current maintainer activation, an old handoff or available tool does not
resume work that the maintainer has paused.
For a proposed Core/API change, first record the reproduced integration gap, actual consumers
and smallest contract; the maintainer decides placement with the affected reviewers.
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
Preserve the independent human review required by CONTRIBUTING for sensitive Core/ABI/security
and release changes; automated review does not replace it.

Use pinned Rust through `../tools/with-rust-toolchain.sh`. Select relevant tests first; use
`../tools/check-core-abi.sh`, `../tools/check-secure-connection-runtime.sh` and protocol gates for
affected public contracts. Shared changes require all five maintained-platform adoption decisions
and an explicit decision for any affected experimental Linux/WSL consumer.
