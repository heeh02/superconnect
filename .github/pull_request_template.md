Link the task and complete the relevant sections. Replace non-applicable sections with a short
reason; do not invent checks or builds. Scope guidance is in the
[contributor workflow](https://github.com/heeh02/superconnect/blob/main/docs/CONTRIBUTOR_WORKFLOW.md).

## Task and result

- Related Issue / agreed task:
- User-visible result and completion conditions:
- Change type: documentation / platform-local / shared behavior / distribution:
- Implementation owner / human sponsor for AI-assisted work:
- Owned paths, scope limits and dependencies:

## Fixed revision

- Base SHA:
- Head SHA and actually tested commit/tree:
- Affected platforms and roles:
- Shared contract/authority, or why this change is local:

## Authority and risk — when behavior or product composition changes

- [ ] Portable decisions and wire authority remain with their existing owner.
- [ ] ABI impact is described, or the public ABI is unaffected.
- [ ] Changed authentication, record-layer, secret-lifecycle and completion semantics are described.
- [ ] Product remains the single `standard` graph with no runtime tier.

## Evidence

Include only checks required by the change. State the actual command, source and environment.
Native builds, host tests, emulators, physical devices and signed artifacts are distinct evidence.

| Check / command | Status (`PASS`/`FAIL`/`NOT_EXECUTED`/`BLOCKED`) | Tested source / environment | Result, receipt or reason |
|---|---|---|---|
|  |  |  |  |

## Cross-platform adoption — for shared behavior

For local code or documentation, explain unaffected consumers instead of filling this table with
unexecuted builds. Preserve the five-platform registry's scope; Linux/WSL impact is recorded separately.

| Platform | Implementation (`IMPLEMENTED`/`PARTIAL`/`PENDING`/`NOT_APPLICABLE`) | Verification actually executed | Missing/reason |
|---|---|---|---|
| macOS |  |  |  |
| HarmonyOS |  |  |  |
| Android |  |  |  |
| Windows |  |  |  |
| iPadOS |  |  |  |
| Linux / WSL |  |  |  |

When the shared registry or adoption changes, include the result of
`python3 tools/check_cross_platform_capabilities.py`. Explain reasoned no-change/non-applicable
consumers. Deferred platforms do not gain validation from another platform's result.

## Baselines and generated files — when affected

- Authority and generator commands; semantic reason for baseline/hash changes:
- Relevant inventory diff:
- Generated outputs regenerated from their authority, without hand-edited generated hashes:

## Review and rollback

- Required reviewers and their scope:
- Rollback plan:
- Residual risks and acceptance still missing:

Core/ABI/auth/record/security/release changes retain independent human review. AI review supplements
it; an author cannot be the sole closer of a P0/P1 issue. Name exact tested source and distinguish
local logs from a GitHub check result. Hosted workflows remain manual-only: do not dispatch them
for maintenance/handoff work; later use requires the separate maintainer decision in CONTRIBUTING.md.
Keep private infrastructure, device identifiers, credentials and raw evidence out of the public PR.
