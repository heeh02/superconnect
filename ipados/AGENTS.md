# iPadOS adapter

Apply the [contribution rules](../CONTRIBUTING.md) and
[Issue/PR workflow](../docs/CONTRIBUTOR_WORKFLOW.md). This module and its tests remain DEFERRED.
Do not start implementation or builds without explicit current maintainer activation recorded in
the Issue/PR. Preserve source and record shared-change impact without claiming verified compatibility.
An old handoff or another platform's host exception does not activate iPadOS work or authorize its
local builds. After activation, record owned paths, source base and applicable design decisions.
`App/` composes UIKit/capture/receiver owners; `Sources/SuperconnectIPadAdapter/` adapts
native effects to Rust. Keep scene code thin and put presentation behavior in cohesive owners.

Respect public system-mediated capture APIs and OS availability. Do not promise unrestricted
capture, background execution or remote input injection. Native media work stays off MainActor.
Full screen exits on interruption; typed recovery state must survive the UI transition.
Start discovery only after Core validation. Preserve pairing, system picker and media-ready checks.

New Swift files must enter both host fixtures and the Xcode product target when production-owned.
Use `../tools/check-ipados-canonical-runtime.sh`, relevant `Tests/` and
`../tools/check-ipados-adapter.sh`. An unsigned Xcode build is not an Apple Distribution IPA,
App Store delivery or physical-iPad result.
