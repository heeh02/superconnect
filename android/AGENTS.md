# Android adapter

Apply the [contribution rules](../CONTRIBUTING.md) and
[Issue/PR workflow](../docs/CONTRIBUTOR_WORKFLOW.md). Own the assigned `android/` paths and tests.
Record the source base and relevant design/API decisions in the current Issue/PR; preserve existing
WIP and use an explicit handoff before taking over a lane. Old assignments do not resume paused work.
Report a reproduced public-interface gap to the Core and integration owners before changing
semantics. Source and Receiver are separate consumers; verify both when affected.
Regressions must use production callback ordering and actual completion facts. Provide one reviewed
artifact/config manifest and scoped evidence in the Issue/PR for coordinated cross-peer testing.
Keep Activity/view projection, composition, Source/Receiver lifecycle, media and transport separate.
`core-wire/` is the JNI adapter over Rust; Kotlin does not own portable wire/recovery decisions.

MediaProjection requires current explicit consent and the proper foreground-service lifecycle.
MediaCodec/VirtualDisplay/capture and sockets stay off the UI thread.
Use AndroidKeyStore device identity; a preference UUID is not a device key.
Report write/flush and decoder callbacks at their actual completion points.

Both packages share a free runtime. Standard only sends view-only media. Keep the experimental
source gesture service isolated to the debug root package with per-session consent and OS permission.
Use platform-local host fixtures, `tools/tests/`, native CMake tests and Gradle compile first.
`../tools/gates/run-android-integration.sh` is the clean-candidate gate.
Debug helper `build-apk.sh` is not the release-signing authority. Physical/Store results remain
separate from emulator and host tests.
