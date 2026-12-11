# Cross-platform UI authority

`ui/` owns portable visual and receiver-interaction inputs. It does not own protocol, authentication,
transport, Store entitlement or OS effects.

## Authorities

- `theme-tokens.json` generates the maintained platform color, geometry and type-scale outputs.
- `receiver-display-mode-v1.json` defines the receiver Idle, Preview and Fullscreen behavior plus
  the platform adoption matrix. Its schema separates code adoption from executed verification.
  Its `experienceSemantics` section is a small key/rule vocabulary, not a UI state machine: native
  owners localize the keys and project actual media/control/permission facts into them. The rules
  deliberately keep media visibility separate from control ownership, make Back preserve a live
  session, and make Stop terminal for the current session.
  The additive `desktopInteractiveMirror` section is a Mac-led opt-in policy surface: it keeps
  Preview view-only for every existing receiver and describes pure capture/release predicates for
  the Mac and Windows native consumers. Generated predicates are not native reset/send completion
  evidence; their adoption entries record source/host status while physical phone input remains
  `NOT_EXECUTED`. The semantic-key adoption entries remain `PENDING` until the Mac, Android,
  Windows and Harmony consumers use the generated key names; iPadOS stays `DEFERRED` in this wave.
  The Mac SwiftPM source is generated at `mac/Sources/SuperconnectDesignSystem/ReceiverDisplayModeContract.generated.swift`; the existing `ui/generated/macos` file remains a compatibility projection.
- `../architecture/cross-platform-capabilities-v1.json` indexes every shared contract and requires
  an explicit decision for macOS, HarmonyOS, Android, Windows and iPadOS.

Run generators only from the repository root:

```bash
node tools/generate-theme-tokens.mjs
node tools/generate-receiver-display-mode-contract.mjs
python3 tools/check_cross_platform_capabilities.py
bash tools/check-ui-theme.sh
```

Android and HarmonyOS consume generated receiver-display constants. Mac and iPadOS have native
receiver preview/fullscreen implementations; their host checks do not establish device acceptance.
Windows has native receiver presentation components; consult its adoption entry for remaining
implementation/evidence gaps. iPadOS theme-token consumption is still staged independently from
its receiver-display behavior. The interactive mirror extension does not change the shared
`preview.inputCaptureEnabled=false` state, does not add Linux as a client, and leaves Android
receiver Preview, HarmonyOS and iPadOS at `NO_CHANGE`; Android Source injection is a separate
native consumer. Keep these two contracts separate.

Current adoption is recorded in the two JSON authorities, with concrete implementation paths and
verification status. Audit their consumers when a status and its missing list disagree; do not
assume a generated file proves runtime use.

### PXV1 semantic-key mapping

The generated receiver-display outputs expose one stable key namespace for native localization:

| Group | Keys | First consumers |
|---|---|---|
| navigation | `devices`, `settings`, `sendThisDevice`, `receiveScreen` | Mac `DashboardWorkspaceFlow.swift`; Android `StandardWorkspaceChrome.kt` / `StandardSourceDashboardView.kt` |
| session | `connect`, `cancel`, `stop`, `disconnect`, `fullscreen`, `exitFullscreen`, `restoreControls` | Mac `MacPrivateReceiverWorkspace.swift`; Android `ReceiverDisplayChrome.kt`; Windows/Harmony receiver chrome |
| control | `viewOnly`, `available`, `active`, `paused`, `peerNotReady` | Mac `MacPrivateReceiverDashboardProjection.swift`; Android `ReceiverPresentationCopy.kt` / `StandardSourceDashboardView.kt`; Windows/Harmony presentation copy |
| endpoint | `invalidAddress`, `invalidPort` | Android `StandardSourceDashboardView.kt`; Harmony `SourceSharePanel.ets` |
| capture | `cancelled`, `againStart` | Android `StandardWorkspaceChrome.kt`; native capture-owner pages |
| internal | `internalTesting` | root-only Mac/Android composition labels |

`ReceiverExperienceSemantics` is intentionally only six truth rules. In particular, Streaming does
not imply control; unknown peer control reasons stay generic; localized copy must distinguish
cancel/retry/Stop without inventing transport or OS state. Generated constants are a handoff
surface, not evidence that a platform has consumed the keys.

The theme generator also emits dark primary/secondary/support text roles and the minimum
`sectionGap`, `controlMinHeight`, `touchTargetMin`, and mobile body-size tokens. The support role
replaces tertiary text for required small instructions/errors; native owners choose the actual
light/dark resource and remain responsible for full-screen contrast and accessibility validation.

Generated files are never edited directly. Any authority change must update contract fixtures,
platform adoption status and executable gates in the same review.
