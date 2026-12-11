# G2 Direct update evidence: compatibility gap

Owner: `qa-release-owner`; prepared 2026-09-12 from `529d87d5` and the current website handoff.
Status: **APPROVED_FOR_IMPLEMENTATION / NOT_PUBLISHED**, decision 2026-09-13. Project-control
approved G2-R1 in main authority commit `548f401e4f9c8cb9071ba0c5d1f9396d627eca55`.
This record itself does not change validator or release semantics.

Product Experience v1 already selects Sparkle 2 archives, WinSparkle/NSIS and Android Direct
PackageInstaller. Native owners may implement those approved routes. The current evidence path
does not yet express the corresponding Direct artifacts faithfully.

| Existing consumer | Accepted input | Missing Direct input |
|---|---|---|
| `release_manifest_v3.py` and `release-manifest-v3.schema.json` | Store commercial authority; Mac companion plus Store artifact | No Direct channel; Store price, identity and combination rules cannot be relabelled |
| `mac_release_manifest_v3.py` | Inspected directory-form notarized `.app` | Binding that app to the signed Sparkle archive and appcast item |
| `windows_release_manifest_v3.py` and `windows_release_receipt.py` | MSIX and native MSIX/Store identity receipt | NSIS `.exe` fails current artifact-name/receipt-binding rules |
| `android_release_manifest_v3.py` | Signed APK under AppGallery identity plus Mac companion | APK inspection is reusable, but Direct distribution/update identity is missing |
| Website exact-file-set pack | Existing fixed website contents | Additional `updates/` files fail `pack-exact-set` |

Tools are under `tools/`; the schema is under `qa/contracts/`. The old Mac companion update JSON
is source/hash/Developer-ID metadata, not an RSS appcast or valid `SUFeedURL`.

## Approved shared decision

Extend the existing release-manifest/receipt family with an explicit versioned Direct profile,
preserving callable fail-closed Store validation. Record the final schema/version in the owning
authority before implementation. This extends existing tools, not another release ledger or
generic update framework.

Bind exact clean source, Standard identity, platform/architecture, native version/build, channel,
installed application identity, package hash/bytes, actual platform signer/inspection and selected
Runtime configuration/trust. Bind the inspected Mac app to its archive and Windows EXE to its
NSIS installer. Provider admission and price facts keep their real commercial evidence; never
create fake Store flights or receipts for Direct packages. Formal signing, device and independent
review remain separate promotion requirements.

Generate native appcast/Android metadata from the accepted receipt using existing content-addressed
hashing and create-only publication. Website owner must extend the existing generator, checker and
publication manifest together: declared update files must exactly match served files. Unlisted
files and private root remain rejected.

## Ownership and next consumer

G2 owns the existing manifest/receipt/binder tools and approved schema after exact path allocation
and shared decision. Native owners retain packaging, native inspections, updater effects and real
N-to-N+1 checks. Website owner retains `privacy_support_content.py`, `privacy_support_pack.py`,
publication checks and its existing manifest/source paths. No domain gains a second writer.

Existing hosting can serve `/updates/macos/stable/appcast.xml`,
`/updates/windows/stable/appcast.xml` and `/updates/android/stable/update.json`; beta has separate
paths. These routes are not deployed. Public hosting admits only verified Standard artifacts;
private root needs a separate authorized private location.

During implementation, freeze a concrete field/receipt example from native artifact facts with the native
and website consumers. Preserve Store negative cases, reject mislabeled NSIS/MSIX/APK channels,
altered payloads and root/Standard substitution, and verify the CLI-to-publication path. Do not
rewrite expected hashes merely to pass. G2's canonical Direct v4 implementation remains source
work until its focused checks and consumer handoff complete; native update acceptance is NOT_EXECUTED.
