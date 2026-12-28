# Contributing to Superconnect

This is the contribution entry point. Use `main` as the single integration baseline and a
short-lived branch for one scoped task. Release tags identify fixed distribution snapshots;
source availability does not establish native-device or release acceptance.

Start with the existing [Issue](https://github.com/heeh02/superconnect/issues) for the problem,
then follow the [contributor workflow](docs/CONTRIBUTOR_WORKFLOW.md). Use the
[repository map](docs/REPOSITORY_MAP.md) and nearest module `AGENTS.md` for placement and native
constraints. For paused work, check the [resumption index](docs/PROJECT_MANAGEMENT_PLAN.md)
before asking to take it on; an old handoff is not a new assignment.

## Contribution scope

For a public contribution, use a clone/fork of the public MIT repository and open a reviewable
PR against `main`. Do not copy private history, operational configuration, signed artifacts or
credentials into it. Repository visibility applies to every branch.

Each PR should explain:

- the linked task, user-visible result and completion conditions;
- base/head and tested SHA, owning module and human sponsor for AI-assisted work;
- owned paths, dependencies and shared contract changes;
- relevant checks and actual results, including missing platform/device/provider evidence;
- generator commands and semantic reasons for changed baselines;
- remaining limitations and a rollback approach.

Keep Rust Core as the portable state/wire authority and platform code as native effects.
Keep all supported features free. Protect explicit pairing and session consent.
Shared changes record all affected platform adoption decisions with reasoned
`NO_CHANGE`/`NOT_APPLICABLE`. Preserve the existing five-platform machine registry's scope and
record Linux/WSL consumer impact separately. Platform-local and documentation-only changes use
proportional checks, as described in the workflow.

Module maintainers own boundaries and review; each task owns its agreed paths. Parallel tasks
use separate working directories and writable build outputs. Designate one Git writer per
checkout for staging, commits, branch changes and rebases. Do not commit, revert or clean
another contributor's WIP. Freeze the whole clean candidate before final checks.

## Validation and review

Use the execution environment authorized for the current task and the pinned toolchain.
Historical 5080lp receipts do not imply that its checkout, build outputs or environment remain
available. Record exact source identity, toolchain versions, commands, exit codes and sanitized
results. Windows native runs, WSL tests, Android emulator runs and physical-device runs are
separate evidence categories.

[product-ci.yml](.github/workflows/product-ci.yml) is an optional **manual-only** build recipe:
pushes and PRs do not start hosted jobs or consume a hosted CI budget. Do not dispatch it for
this maintenance/handoff work. Any later use requires a separate maintainer decision; its hosts
have read-only repository access and no signing/deployment secrets. The historical
[ci.yml](.github/workflows/ci.yml) remains an inert reference for separate local release gates.
Hosted success does not establish device interoperability, permission behavior or release readiness.

Core/ABI/auth/record/security/release changes require independent human review before protected
merge/release. AI review supplements that obligation; the author cannot be the sole closer of
a P0/P1 issue. Follow the repository's actual review requirements without claiming that a written
policy is an enforced GitHub setting.

Do not submit credentials, signing material, raw device IDs, private logs or generated build
caches. Public evidence contains reproducible steps and sanitized summaries; restricted evidence
stays in an access-controlled project archive. See [SECURITY.md](SECURITY.md) for responsible reporting.

## Workstation storage

During authorized development, place new build output, package staging and temporary files on
the non-system development drive. Reuse installed toolchains and a bounded pool of build lanes.
Record free space on the system and working drives before substantial builds and after packaging;
keep at least **20 GiB free on each drive** and aim for a **40 GiB system reserve**. Do not start
another large build below the floor.

After a completed build and verified delivery, inspect inactive generated output and remove
superseded intermediates. During active work retain the latest validated build, undelivered
artifacts, reports, open-issue evidence and source changes until they are durably preserved.
Before retiring a project workspace, verify that required source refs, artifacts and evidence
are archived at the project's authorized GitHub destinations. Future resumption must not depend
on a retained workstation directory or a personal file-library session.

Confirm no process uses a cleanup candidate. Remove only identified project-owned files;
do not remove shared Rust installations, SDKs or dependency caches used by other work. Do not
delete whole worktrees or shared caches by age or name alone. Keep cleanup manifests and
before/after byte counts with the project archive, restricting sensitive host details.
Shared WSL virtual disks must not be stopped or compacted while another task is running.
