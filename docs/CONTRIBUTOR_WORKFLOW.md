# Contributor workflow

[CONTRIBUTING.md](../CONTRIBUTING.md) owns contribution policy; the
[repository map](REPOSITORY_MAP.md) owns placement. `main` is the single integration baseline.
Release tags identify fixed distribution snapshots. An unverified platform draft is not release
acceptance. Check the [resumption index](PROJECT_MANAGEMENT_PLAN.md) before restarting paused work.

## 1. Choose and claim a task

Use an existing [Issue](https://github.com/heeh02/superconnect/issues) when it describes the problem.
A new [task form](https://github.com/heeh02/superconnect/issues/new?template=task.yml) records:

- the user-visible result and completion conditions;
- the affected module, allowed paths and explicit scope limits;
- the starting `main` commit and dependencies on Issues, PRs or shared contracts;
- an implementation owner, required reviewers, relevant checks and known environment blockers;
- any shared device or performance window, the Draft PR and the next handoff step.

A maintainer confirms ownership and overlapping paths. Module maintainers own boundaries and
review; tasks may work on independent paths within one module. Shared contract and generated-source
changes have one explicit implementation owner. Agree use of a shared device or interactive session
with its current owner before execution; an Issue assignment alone does not reserve that resource.

## 2. Work in isolation

Use a short-lived task branch from a recorded `main` revision, with a separate working directory
and writable build output for each active task. Contributors may use a fork/clone; an available
local worktree may be reused only after its previous work and processes are accounted for.

Do not switch branches, stage, revert, clean or regenerate files in another task's checkout.
Several scripts use checkout-relative output and Android integration invokes Gradle clean;
a different branch name alone does not isolate those effects. Contributors within one task may
edit agreed non-overlapping paths, but designate **one Git writer per checkout** for staging,
commits, branch changes and rebases. Freeze the whole clean candidate for final checks.

Use the pinned toolchain and the platform's documented filesystem/environment. Reuse installed
dependencies where supported; concurrent jobs must not share writable compiler target directories.
Follow the [storage rules](../CONTRIBUTING.md#workstation-storage). A later session starts from the
recorded GitHub refs and artifacts, not an assumed surviving workstation lane.

## 3. Coordinate shared behavior

Keep portable decisions in Core and native effects in their owning adapters. Reuse existing
interfaces where they express the required behavior. For a shared change, identify the authority,
version, compatibility behavior and actual consumers in the task and relevant
[design decision](PROPOSAL.md). Dependent tasks agree on that contract revision before adapting it.

Preserve the existing machine registry's five-platform scope; record Linux/WSL impact separately
where it is an actual consumer, with reasoned no-change or non-applicable decisions. Deferred
iPadOS work remains deferred until a current task explicitly authorizes its resumption.

Generate outputs from their authority. Include commands and reasons for baseline changes,
and reconcile affected generated results for the final candidate. Do not hand-edit generated
hashes to make a check pass.

## 4. Run checks proportional to the change

| Change | Required development evidence |
|---|---|
| Documentation or navigation | Relevant links, commands and factual consistency |
| Platform-local implementation | Focused regressions and the affected product/consumer build; explain unaffected platforms |
| Core, ABI or shared behavior | Relevant unit/ABI/vector/consumer checks, adoption impact and required independent human review |
| Cross-peer or performance work | Fixed source/artifact identities, direction, workload, environment and relevant observations |
| Distribution or release | Applicable signing, identity, upgrade, device and channel requirements |

Use existing platform READMEs and [tool entry points](../tools/README.md). Preserve script
interpreters and platform requirements. Host fixtures, static inventories, native builds,
emulator runs, physical-device runs and signed releases establish different facts.

Record `PASS`, `FAIL`, `NOT_EXECUTED` or `BLOCKED` truthfully. Omit non-applicable template sections
with a reason. Do not require unrelated builds for documentation-only work or relabel unavailable
native checks as passed. Unbuilt native changes remain blocked/draft as appropriate.

Use the execution host authorized for the task. Hosted workflows remain manual-only; do not dispatch
them for this maintenance/handoff work. Later use requires the separate decision in
[CONTRIBUTING.md](../CONTRIBUTING.md#validation-and-review).

## 5. Review the concrete candidate

Open a Draft PR early enough to expose dependencies and paths. Use the
[existing template](../.github/pull_request_template.md) and link the task. State the tested
commit/tree, commands, results, relevant artifact identities, limitations and rollback.

Platform and documentation reviews may proceed independently. Core/ABI/auth/record/security/release
changes retain independent human review. AI review supplements it; an author cannot be the sole
closer of a P0/P1 issue. Public contributions contain sanitized, reproducible evidence, not private
infrastructure, device identifiers, raw recordings or signing material. Restricted evidence belongs
in an access-controlled project archive, not the public PR.

## 6. Integrate into main

The integration owner handles dependency order and the combined candidate. Reconcile against current
`main`, resolve conflicts and freeze the clean candidate for checks required by its actual impact.
If `main` or a dependency changes, reassess affected checks. Do not combine successful results from
unrelated branch revisions into a claim that the final `main` passed.

Follow the repository's actual review and branch rules. A required check needs a functioning,
trusted reporting path; a pasted log is not a GitHub status check. After merge, record the main
revision and its relationship to tested source/tree and packages. Close only the task whose
completion conditions were met; keep remaining native, physical-device or performance work explicit.

## 7. Finish or hand off

Record the branch/commit, uncommitted work, running jobs, completed checks, archived output,
blockers and next step. Keep restricted host details in the access-controlled project record.
On resumption, check the current Issue/PR and maintainer scope before starting work.

Retire a completed branch only after checking dependent PRs, active work and required source refs.
Keep original tested commits reachable when needed, especially after rewritten merges.
After verified delivery or archival, reclaim inactive project-owned intermediates and temporary
staging under the storage rules. Preserve necessary source and evidence in the project archive;
protect active jobs and shared toolchains when retiring a workstation workspace.
