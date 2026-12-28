# HarmonyOS adapter

Apply the [contribution rules](../CONTRIBUTING.md) and
[Issue/PR workflow](../docs/CONTRIBUTOR_WORKFLOW.md). Own the assigned `harmony/` paths and tests.
Record the source base and relevant design/API decisions in the current Issue/PR; preserve existing
WIP and use an explicit handoff before taking over a lane. Old assignments do not resume paused work.
Under a maintenance-only assignment, preserve existing behavior and assess shared compatibility
without starting new features. Do not substitute a Mac build when the authorized workstation lacks
Harmony SDKs. Apply an explicit maintainer host exception only to its named workload.
Report a reproduced public-interface gap to the Core and integration owners; provide one reviewed
artifact/config manifest and scoped native evidence in the Issue/PR for cross-peer testing.
Record concrete Store/update dependencies without expanding routine casting work into release work.
ArkTS orchestrates typed native effects; NAPI adapts to Rust. Keep feature contracts out of
`Index.ets`; group session, media, discovery, presentation and input owners separately.

Use public capture consent, OH video codec, XComponent, native transports, HUKS and Asset Store.
Preserve lossless operation/generation values across ArkTS/NAPI and real socket/decoder completions.
A recovery bridge must be called by a product consumer, not only an ABI marker fixture.

Use `entry/src/test/`, the relevant scripts under `../tools/`, and
`SC_DEVECO_HOME=<installed-toolchain> bash tools/gates/run-harmony-hap.sh` from the repository root. ArkTS compile and native link must cover new registrations.
Keep signing profiles outside Git; debug profiles/unsigned HAPs are not AppGallery release proof.
Do not advertise codecs, capture roles or physical presentation without matching evidence.
