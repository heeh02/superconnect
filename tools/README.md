# Tool entry points

Shared tools build, generate and verify; product behavior lives in Core/platform modules.
Use [CONTRIBUTING](../CONTRIBUTING.md) and the
[contributor workflow](../docs/CONTRIBUTOR_WORKFLOW.md) for current Issue/PR ownership,
authorization and validation scope. This index does not start a task or create another execution
graph. In particular, a listed build command does not resume paused development.

Run commands from the repository root unless the owning README says otherwise. Read each script's
shebang and SDK requirements: `.sh` does not imply Bash. Use the pinned Rust wrapper for Cargo work.
Lack of an OS-specific SDK is recorded as unexecuted; it does not authorize a hosted job.

## Find the existing entry point

| Need | Entry point | Scope |
|---|---|---|
| Inspect gate definitions/closures | `tools/gates/run list`; `qa/gates/release-v1.json` | Definitions and prerequisites; listing is not execution evidence |
| Public source | `tools/with-rust-toolchain.sh bash tools/check-source.sh`; `python3 tools/check-free-source.py` | Core/transport host tests, transport ABI smoke and static inventory checks |
| Linux native development fixtures | `tools/with-rust-toolchain.sh bash tools/check-source.sh --linux-media` | Adds Linux tests and X11/FFmpeg fixtures; not Windows–WSL or physical-display acceptance |
| Core toolchain | `tools/with-rust-toolchain.sh` | Runs a command with pinned Rust; does not install a missing toolchain |
| Protocol vectors | `tools/check-protocol.sh` | Canonical vector/consumer checks selected by the script |
| Secure runtime | `tools/check-secure-connection-runtime.sh` | Existing runtime contract checks |
| ABI / product behavior | `zsh tools/check-core-abi.sh`; `tools/check-core-abi-product-behavior.sh` | Host ABI checks and the separate product-behavior gate |
| Windows portable checks | `bash tools/check-windows-portable.sh` | CMake/CTest with Windows product disabled |
| Windows native product | [Windows README](../windows/README.md) and `windows/CMakeLists.txt` | MSVC/Windows SDK product and native fixtures |
| Mac native tests/product | `bash mac/test-core-active.sh`; `bash tools/check-mac-product-compositions.sh` | Apple tools and actual Swift/product consumers; tests use a verified Core archive |
| Android integration | `bash tools/gates/run-android-integration.sh` | Host fixtures, strict Gradle build and APK composition checks; runs Gradle clean |
| Harmony HAP | `SC_DEVECO_HOME=<installed-toolchain> bash tools/gates/run-harmony-hap.sh` | Matching SDK/dependencies, ArkTS/native link and debug HAP composition; runs Hvigor clean |
| iPad adapter/product | `zsh tools/check-ipados-adapter.sh` | Apple SDK/product checks; `--structure-only` is narrower and is not a native build |
| Shared GUI | `bash tools/check-ui-theme.sh` | Generated outputs and consumer structure; affected native fixtures are still needed |
| Static test inventory | `python3 tools/test_inventory.py verify --root . --baselines qa/baselines/test-inventory` | Static sources, cases and execution relationships |
| Full inventory / source size | `zsh tools/check-test-inventory.sh`; `tools/check-module-size.sh` | Full inventory also enumerates native tests; see requirements below |
| Public website | `tools/generate-privacy-support-pack.py`; `tools/check-privacy-support-pack.py`; `tools/check-public-publication.py` | Existing website generation and publication checks; publication requires its own authorization |
| Private backup | `tools/git/install-private-push-guard.sh`; `tools/git/push-private-review-branch.sh` | Operator checkout only; inspect Git hook/config scope before use |

The full test-inventory script invokes `xcrun swift test list`, builds a temporary Apple-host Core
archive and enumerates CTest. It is not a portable static-only check. The Python static verifier
does not replace that native enumeration. Review semantic changes before using any inventory update
mode; a regenerated baseline does not itself prove behavior.

Mac `test-core-active.sh` does not build Rust: supply `SC_MAC_CORE_FFI_LIBRARY_PATH` from a
verified permitted build, or ensure its existing default archive is present. iPadOS work remains
deferred until explicitly activated. Android host/emulator checks, Harmony unsigned HAPs and
unsigned Apple/Windows builds retain the evidence limits in their owning READMEs.

## Output locations and concurrent work

Follow [workstation storage policy](../CONTRIBUTING.md#workstation-storage): new build,
staging and temporary output belongs on the authorized non-system development drive. Reuse
installed toolchains and a bounded pool of lanes; preserve active output and open-issue evidence.

| Existing entry point | Output behavior relevant to lane ownership |
|---|---|
| `check-source.sh` | Defaults `CARGO_TARGET_DIR` to `.build/public-source`; honors an existing value |
| `build-core-ffi.sh` | Supports `SC_CORE_FFI_OUTPUT_ROOT` and `SC_CORE_CARGO_TARGET_DIR`; defaults to repository `.build/` locations |
| `build-android-wire-host.sh` | Uses fixed `.build/android-wire-host` and reads the fixed `.build/core-ffi/` archive path |
| `check-windows-portable.sh` | Uses fixed `.build/platform-windows-portable` |
| Windows direct CMake invocation | Caller chooses `-B`; Core and transport Rust outputs live under that binary directory |
| Android integration gate | Cleans/builds the same `android/` project and reads its fixed APK output under `android/app/build/` |
| Harmony HAP gate | Cleans/builds the same `harmony/` project and reads its fixed HAP output under `harmony/entry/build/` |
| Mac SwiftPM tests | Use the package build directory unless an explicit supported scratch-path argument is supplied |
| ABI/full-inventory gates | Create temporary directories through `TMPDIR`; full inventory also invokes platform build tools |

Do not run concurrent build/clean jobs against the same writable output. Use a separate approved
lane or serialize the jobs. Moving only a Core output variable is insufficient when an upper-level
wrapper still reads a fixed archive path. Inspect nested commands before assigning a new output
location; do not share one compiler directory among independent source revisions.

## Evidence and maintenance

Run only the checks relevant to an authorized change. Documentation-only work uses link and
consistency review; it does not require new tests. Full formal closure belongs to clean, frozen
source and one immutable artifact/config set. Store raw logs outside Git and bind every receipt to
the actual source, tools and artifacts. Publish only reviewed, shareable or sanitized evidence in
GitHub Issues/PRs or release assets. Resumption must not require a retired workstation directory or
private file library. If original evidence is unavailable, record that limit; its summary cannot
replace a future required execution.

Portable host tests, OS-native builds, emulator runs, physical-device runs, signed artifacts and
Store delivery are separate evidence levels. A render submission or decoder callback does not
establish physical scanout or end-to-end latency. Skipped opt-in fixtures remain skipped.
The manual-only hosted workflow is not dispatched for this work and does not replace device,
permission, interoperability or release evidence.

Internal organization already includes `gates/`, `git/`, `lib/` and `tests/`.
New helpers go with their tool family. Moving existing root scripts requires migrating all callers,
source-binding lists and execution inventory together; path renames are not ordinary file cleanup.
