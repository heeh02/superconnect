# macOS adapter

Apply the repository contract; role: `macos-adapter`. Own `mac/` and its tests.
This is the persistent macOS platform task. Read [the shared proposal](../docs/PROPOSAL.md), pin its
design revision and assigned API IDs, and inherit the recorded Mac lane/WIP before creating any new
worktree. Report a reproduced public-interface gap through the integration-test and Core owners
before changing semantics; ordinary native fixes stay local. Hand one reviewed artifact/config
manifest and scoped evidence to the integration-test owner, not directly to project-control. Do not
restart the old main-task/platform-worker or two-Sol arrangement after compaction.
`Sources/SuperconnectCore` is a Swift adapter over portable Rust, not another Core implementation.
Keep app composition, views, discovery, capture/encode, transport and receiver owners separate.

Use ScreenCaptureKit, VideoToolbox, Network, AppKit/Metal and Keychain at native effect boundaries.
UI updates occur on the main actor; capture, encoding, I/O and media work do not.
TCC presence is not capture permission. Keep permissions bound to the actual app identity.
Private CoreGraphics display interfaces need explicit distribution/compatibility evidence.

Use `test-core-active.sh` and affected `Tests/` first. It runs native Swift tests without building
Rust. Supply `SC_MAC_CORE_FFI_LIBRARY_PATH` (and the commercial archive path when needed) from the
verified server build; the existing package default is usable only when that archive is present.
Standard composition is checked by `../tools/check-mac-product-compositions.sh`; follow the root
execution-host rule and inspect nested build steps before running broader gates.
Source-seal refresh belongs to QA/integration after reviewing the production diff.
Ad-hoc builds are not Developer ID/notarized release artifacts.
