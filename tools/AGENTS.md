# Shared tooling owner

Apply the [contribution rules](../CONTRIBUTING.md) and
[Issue/PR workflow](../docs/CONTRIBUTOR_WORKFLOW.md). Assign one explicit writer to each changed
tool path in the current Issue/PR, coordinating integration or release consumers as appropriate.
Own tooling only: native product behavior belongs to platform modules; portable decisions to Rust.
Old handoffs do not resume paused work. Use an explicit handoff to transfer existing WIP.

Reuse the existing command family and public entry point before adding a new checker.
Internal helpers, executable acceptance checks and generators have different responsibilities.
New tests must exercise actual CLI/consumer behavior, not merely assert an invented filename.

Use focused `tests/` during development and bind the receipt to that exact lane SHA. Refresh
inventory/source seals through canonical generators after semantic review; preserve negative cases.
Run full closure only on one frozen clean promotion SHA and immutable artifact/config set. Record
expected artifact identity separately from identity observed in the installed/running product;
never combine several lane receipts into a claim that they ran at the promotion SHA.
Keep old entry points callable during deliberate path migrations. Follow CONTRIBUTING's
execution-host and storage policy for authorized work. `product-ci.yml` is manual-only:
do not add automatic triggers or dispatch hosted jobs for this work. Record exact-SHA local
build/test evidence. Formal device/signing/release gates still require their existing independent
evidence and human review; `ci.yml` remains an inert local-gate reference.

Git hooks/config affect sibling worktrees unless explicitly worktree-local; inspect scope before
changing them. Private push visibility/Actions checks cannot be bypassed. Tooling changes are code
changes and need relevant regression tests; documentation-only changes need link/consistency checks.
Development speed never authorizes deleting or weakening security, protocol, artifact-identity or
release checks; move broad checks to the frozen promotion boundary when appropriate.
