## Problem and result

- User-visible problem / resulting behavior:
- Owning module / human sponsor:
- Owned paths and dependencies:

## Fixed revision

- Base SHA:
- Head SHA:
- Affected platforms:
- Shared contract/authority (or why this is platform-only):

## Authority and risk

- [ ] No portable decision or wire authority moved into a platform adapter.
- [ ] ABI manifest impact is attached, or this change cannot affect the public ABI.
- [ ] Authentication, record-layer, secret-lifecycle and completion semantics are described.
- [ ] Product remains the single `standard` graph with no runtime tier.

## Evidence matrix

| Gate | Status (`PASS`/`FAIL`/`NOT_EXECUTED`/`BLOCKED`) | Log or evidence digest | Reason if not executed |
|---|---|---|---|
| Core/unit/ABI |  |  |  |
| Affected platform |  |  |  |
| Artifact/signing |  |  |  |
| Physical device |  |  |  |
| Store |  |  |  |

## Cross-platform adoption

Complete this table for shared behavior. For a native-only or documentation change, state which
consumers are affected and why the other platforms require no change; do not invent five builds.

| Platform | Implementation (`IMPLEMENTED`/`PARTIAL`/`PENDING`/`NOT_APPLICABLE`) | Verification actually executed | Missing/reason |
|---|---|---|---|
| macOS |  |  |  |
| HarmonyOS |  |  |  |
| Android |  |  |  |
| Windows |  |  |  |
| iPadOS |  |  |  |
| Linux / WSL |  |  |  |

- [ ] `python3 tools/check_cross_platform_capabilities.py` passes.
- [ ] Generated outputs were regenerated from the authority; generated files were not hand-edited.

## Baselines and generated files

- Generator command and semantic reason for every baseline/hash change:
- Test inventory diff:

## Review and rollback

- Required Core/security/platform/QA reviewers:
- Rollback plan:
- Residual risk and unsupported claims:

Current validation uses authorized local workstations. Do not dispatch paid hosted Actions
without maintainer authorization. Name the exact tested source SHA and distinguish local logs
from a GitHub check result.
