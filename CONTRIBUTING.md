# Contributing to Superconnect

Start with [AGENTS.md](AGENTS.md), the nearest directory AGENTS and
[repository map](docs/REPOSITORY_MAP.md). The full workflow is
[docs/CONTRIBUTOR_WORKFLOW.md](docs/CONTRIBUTOR_WORKFLOW.md).

For a public contribution, use a separate clone/fork of the public MIT repository and open a
reviewable PR there. Do not copy private history, operational configuration, signed artifacts or
credentials into it. Maintainer private integration uses its guarded private remote. Repository
visibility applies to all branches.

Each PR should explain:

- the user-visible problem and resulting behavior;
- base/head SHA, module owner and human sponsor for AI-assisted work;
- owned paths, dependencies and shared contract changes;
- relevant tests and their results, plus missing platform/device/provider evidence;
- generator commands and semantic reasons for changed baselines;
- remaining limitations and a rollback approach.

Keep Rust as the portable state/wire authority and platform code as native effects.
Keep all supported features free. Protect explicit pairing and session consent.
A shared contract change records all affected platform adoption decisions, including Linux/WSL, with reasoned
NO_CHANGE/NOT_APPLICABLE. A platform-local or documentation-only change uses proportional checks.

Use one writer per module in isolated worktrees. Return scoped commits; do not commit/revert
another contributor's WIP. Before final gates, freeze the candidate so parallel writers cannot
invalidate the clean-source check.

Current productization builds and tests run on the authorized 5080lp workstation. Record the exact
source commit, toolchain versions, commands, exit codes and sanitized logs with each PR. Windows
native runs, WSL tests and Android emulator runs are distinct evidence categories.

`.github/workflows/product-ci.yml` is an optional **manual-only** build recipe: pushes and PRs do
not start hosted jobs or consume a hosted CI budget. Do not dispatch it for this work. If a maintainer
later chooses to use it, its hosts have read-only repository access and no signing/deployment secrets.
The historical `ci.yml` remains an inert reference for the separate local release gates. Hosted success does
not establish device interoperability, permission behavior or release readiness. Core/ABI/auth/record/security/release changes require
independent human review before protected merge/release. AI review supplements that obligation;
the author cannot be the sole closer of a P0/P1 issue.

Do not submit credentials, signing material, raw device IDs, private logs or generated build caches.
See [SECURITY.md](SECURITY.md) for responsible reporting.

## Workstation storage (5080lp)

Place new build output, package staging and temporary files on the non-system development drive
(`E:\Superconnect-dev` for the current workstation). Reuse the installed toolchains and a bounded
pool of build lanes. Record free space on both the system and working drives before substantial
builds and after packaging; keep at least 20 GiB free on each drive and aim for a 40 GiB system
reserve. Do not start another large build below that floor.

After a completed build and verified package delivery, inspect inactive generated output and
remove superseded compiler intermediates. Retain the latest validated build, artifacts awaiting
delivery, test reports, open-issue evidence and all source changes. Confirm no process uses a
candidate directory; do not delete whole worktrees or shared caches by age or name alone.
Keep cleanup manifests and before/after byte counts in private evidence storage. Shared WSL
virtual disks must not be stopped or compacted while another task is running.
