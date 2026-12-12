# iPadOS adapter

Apply the repository contract; role: `ipados-adapter`. Own `ipados/` and its tests.
Read the allocation in [PROPOSAL](../docs/PROPOSAL.md) on every resumption. If DEFERRED, do not start
implementation or builds; preserve source and record impact without claiming verified compatibility.
New work requires an active project-control assignment, not an old handoff. The macOS host exception
does not permit local iPadOS builds.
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
