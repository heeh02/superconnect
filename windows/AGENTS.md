# Windows adapter

Apply the repository contract; role: `windows-adapter`. Own `windows/` and its tests.
This is the persistent Windows platform task. Read [PROPOSAL](../docs/PROPOSAL.md), pin its design
revision and API IDs, and inherit the recorded Windows lane/WIP before creating another worktree.
Report a reproduced shared gap through the integration-test and Core owners before changing
semantics; hand one reviewed artifact/config manifest and native evidence to the integration-test
owner. Linux client work follows its own current PROPOSAL allocation: a WSL host build does not prove
a Linux client or a Windows native effect. New Linux client interfaces need an approved
placement/consumer plan before implementation.
Use `src/core/` for thin Rust adapters, `src/media/` and `src/presentation/` for native owners,
and `src/win/` for Win32 composition/effects. No portable protocol parser in the UI/server.

Winsock send completion, Media Foundation output and D3D presentation are different facts.
CNG/DPAPI handle device proof and storage. Keep payment/account effects outside casting Core.
Source capability requires a real capture → encode → secure session → transport path; Receiver
work or portable tests cannot prove it.

Use CMake/CTest portable tests for portable code; report MSVC/Windows SDK/native runtime separately.
Do not infer a Windows product build from AppleClang success. Self-signed fixture certificates do
not establish a trusted Authenticode release. Microsoft Store is optional for the first direct
release; trusted installation/update and device evidence are still required.
