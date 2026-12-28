# Windows adapter

Apply the [contribution rules](../CONTRIBUTING.md) and
[Issue/PR workflow](../docs/CONTRIBUTOR_WORKFLOW.md). Own the assigned `windows/` paths and tests.
Record the source base, relevant design/API decisions and scoped native evidence in the Issue/PR.
Report a reproduced shared gap to the Core and integration owners before changing semantics;
provide one reviewed artifact/config manifest for cross-peer testing. Existing WIP transfers only
through an explicit handoff; old assignments do not resume paused work.
Linux changes need their own current scope. A WSL host build does not prove a Linux client
or a Windows native effect. New Linux interfaces need an approved placement/consumer plan.
Use `src/core/` for thin Rust adapters, `src/media/` and `src/presentation/` for native owners,
and `src/win/` for Win32 composition/effects. No portable protocol parser in the UI/server.

Winsock send completion, Media Foundation output and D3D presentation are different facts.
CNG/DPAPI handle device proof and storage.
Source capability requires a real capture → encode → secure session → transport path; Receiver
work or portable tests cannot prove it.

Use CMake/CTest portable tests for portable code; report MSVC/Windows SDK/native runtime separately.
Do not infer a Windows product build from AppleClang success. Self-signed fixture certificates do
not establish a trusted Authenticode release. Microsoft Store is optional for the first direct
release; trusted installation/update and device evidence are still required.
