# Project pause and resumption

Project implementation is paused for handoff on 2026-12-28. This index records follow-up work;
it does not authorize builds, experiments or resumption of an old task.

The [archive index](ARCHIVE.md) lists the preserved public refs and the boundary for restricted evidence.

## Resume from GitHub

Start from the current [main](https://github.com/heeh02/superconnect/tree/main),
[open Issues](https://github.com/heeh02/superconnect/issues) and
[PRs](https://github.com/heeh02/superconnect/pulls). Confirm which task is being resumed and its
allowed paths before creating a short-lived branch. Use source refs and artifacts archived for
this project on GitHub; do not assume a 5080 checkout, cached binary or personal file-library
session still exists. Missing environment or archive access is a blocker to record explicitly.

| Follow-up | Existing record | Remaining boundary |
|---|---|---|
| Windows hardware-path tail degradation | [Issue #22](https://github.com/heeh02/superconnect/issues/22) | Short observation validation does not close the two-hour regression |
| Windows capture picker | [Draft PR #13](https://github.com/heeh02/superconnect/pull/13) | Retargeted to main; resolve conflicts and verify real selection plus the combined media/lifecycle path |
| macOS native acceptance | [Issue #18](https://github.com/heeh02/superconnect/issues/18), [Draft PR #4](https://github.com/heeh02/superconnect/pull/4) | Authorized Xcode environment, native build and scoped runtime evidence |
| Native HarmonyOS acceptance | [Issue #19](https://github.com/heeh02/superconnect/issues/19), [Draft PR #8](https://github.com/heeh02/superconnect/pull/8) | Matching official SDK, HAP and device evidence |

The [dated product audit](audits/productization-20261228.md) preserves package identities,
directed interoperability evidence and limitations. Historical receipts do not verify a new
candidate. Linux/WSL remains an experimental consumer; iPadOS work remains deferred unless a new
task authorizes it. No platform gains device or release acceptance from repository organization.

Use the [contributor workflow](CONTRIBUTOR_WORKFLOW.md) for ownership, isolated work and integration;
the [repository map](REPOSITORY_MAP.md) for placement; [PROPOSAL.md](PROPOSAL.md) for design decisions;
and [RELEASING.md](RELEASING.md) for distribution requirements. Update task progress in its Issue/PR,
not in a second project-status table.
