# Archive and resumption

Superconnect development is paused as of **2026-12-28**. `main` is the single integration
baseline for any future work. Repository organization does not establish new product,
performance, device or release acceptance.

## Start here when work resumes

1. Read the [handoff index](PROJECT_MANAGEMENT_PLAN.md) and choose one existing Issue or Draft PR.
2. Confirm the current scope and owner, record the starting `main` commit, and follow the
   [contributor workflow](CONTRIBUTOR_WORKFLOW.md).
3. Recreate the required environment from the pinned toolchain and platform README. Old
   workstation checkouts and build output are not a recovery dependency.
4. Review any historical artifact against its recorded source identity. Revalidate the actual
   new candidate; a successful old build is not a current acceptance result.

## Preserved public source

The following archive tags were read back and matched to their original commits during this
handoff. They preserve historical source after branch retirement; they are not release approvals
or claims of server-enforced immutability.

| Archive tag | Original commit |
| --- | --- |
| [`archive/2026-12-28/product-integration`](https://github.com/heeh02/superconnect/tree/archive/2026-12-28/product-integration) | `527dcd15653a0d7ade41c89afd76ca21c15663dd` |
| [`archive/2026-12-28/product-core`](https://github.com/heeh02/superconnect/tree/archive/2026-12-28/product-core) | `c8d43bd61b65d8ff2143e2b804aa853619054487` |
| [`archive/2026-12-28/product-android`](https://github.com/heeh02/superconnect/tree/archive/2026-12-28/product-android) | `678f737169c10da091b2036705dbae423c935115` |
| [`archive/2026-12-28/product-windows`](https://github.com/heeh02/superconnect/tree/archive/2026-12-28/product-windows) | `df7e3f1fb1f484b351e6fa910c74b4c11d03cff0` |
| [`archive/2026-12-28/product-linux-eof`](https://github.com/heeh02/superconnect/tree/archive/2026-12-28/product-linux-eof) | `5c3a25449145832bf3a42b155134b910e66ae29e` |
| [`archive/2026-12-28/dev`](https://github.com/heeh02/superconnect/tree/archive/2026-12-28/dev) | `88d818d96bbac979b59622bfc4a91f31ad742b91` |

Historical compatibility previews remain at [`v0.2.1`](https://github.com/heeh02/superconnect/tree/v0.2.1)
(`2033217efff05bcc8fabf4d72f4b5bb5c852e22e`) and
[`v0.2.2`](https://github.com/heeh02/superconnect/tree/v0.2.2)
(`5456e976f94f21aac285fc395056af5e3975046d`). PRs #1 and #2 are closed as historical work;
their original source and [release assets](https://github.com/heeh02/superconnect/releases) remain.
They are not merged wholesale into the current Standard product.

The main source contains the gesture/input and quality-control paths examined during the
handoff. That limited source review neither proves a missing legacy feature nor carries forward
old physical-device acceptance. The [dated audit](audits/productization-20261228.md) records the
actual artifact identities and evidence boundaries.

## Unfinished native work

Draft PRs [#4](https://github.com/heeh02/superconnect/pull/4),
[#8](https://github.com/heeh02/superconnect/pull/8) and
[#13](https://github.com/heeh02/superconnect/pull/13) retain their source and context. Their target
is `main`; they require reconciliation and their stated native validation before integration.
No draft is activated by this handoff. Existing Issues #18, #19 and #22 remain open.

## Restricted workstation preservation

Local-only history, working changes, diagnostic records and unpublished packages belong in the
maintainer's access-controlled GitHub archive, with an asset manifest and SHA-256 receipts.
That archive's locator and host details are kept in the private handoff. It is separate from the
public source tree and is not required to make an ordinary contribution from `main`.

Signing credentials and shared development tools are not public source artifacts. Archive
verification precedes workstation deletion; any unresolved local preservation or tooling
constraint must remain explicit in the maintainer's receipt.
