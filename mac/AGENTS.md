# macOS adapter

Apply the [contribution rules](../CONTRIBUTING.md) and
[Issue/PR workflow](../docs/CONTRIBUTOR_WORKFLOW.md). Own the assigned `mac/` paths and tests.
Record the source base and relevant design/API decisions in the current Issue/PR; preserve existing
WIP and use an explicit handoff before taking over a lane. Old assignments do not resume paused work.
Report a reproduced public-interface gap to the Core and integration owners before changing
semantics; ordinary native fixes stay local. Provide one reviewed artifact/config manifest and
scoped evidence in the Issue/PR for coordinated cross-peer testing.
`Sources/SuperconnectCore` is a Swift adapter over portable Rust, not another Core implementation.
Keep app composition, views, discovery, capture/encode, transport and receiver owners separate.

Use ScreenCaptureKit, VideoToolbox, Network, AppKit/Metal and Keychain at native effect boundaries.
UI updates occur on the main actor; capture, encoding, I/O and media work do not.
TCC presence is not capture permission. Keep permissions bound to the actual app identity.
Private CoreGraphics display interfaces need explicit distribution/compatibility evidence.

Use `test-core-active.sh` and affected `Tests/` first. It runs native Swift tests without building
Rust. Supply `SC_MAC_CORE_FFI_LIBRARY_PATH` from the
verified build permitted by the current execution-host policy; the existing package default is
usable only when that archive is present.
Standard composition is checked by `../tools/check-mac-product-compositions.sh`; follow the root
execution-host rule and inspect nested build steps before running broader gates.
Source-seal refresh belongs to QA/integration after reviewing the production diff.
Ad-hoc builds are not Developer ID/notarized release artifacts.
