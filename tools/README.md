# Tool entry points

Shared tools build, generate and verify; product behavior lives in Core/platform modules.
Use [docs/CONTRIBUTOR_WORKFLOW.md](../docs/CONTRIBUTOR_WORKFLOW.md) to choose validation scope.
This index points to existing commands; it does not create another execution graph.

| Need | Entry point |
|---|---|
| Inspect gate definitions/closures | `tools/gates/run list`; `qa/gates/release-v1.json` |
| Public source | `bash tools/check-source.sh [--linux-media]` |
| Core toolchain | `tools/with-rust-toolchain.sh` |
| Protocol vectors | `tools/check-protocol.sh` |
| Secure runtime | `tools/check-secure-connection-runtime.sh` |
| ABI / product behavior | `tools/check-core-abi.sh`, `tools/check-core-abi-product-behavior.sh` |
| Mac native tests/product | `mac/test-core-active.sh`, `tools/check-mac-product-compositions.sh` |
| Android integration | `tools/gates/run-android-integration.sh` |
| Harmony HAP | `tools/gates/run-harmony-hap.sh` |
| iPad adapter/product | `tools/check-ipados-adapter.sh` |
| Windows portable checks | `tools/check-windows-portable.sh`; native build in `windows/README.md` |
| Shared GUI | `tools/check-ui-theme.sh` |
| Commercial verifier/service | `tools/check-commercial-license.sh`, `tools/check-commercial-license-service.sh` |
| Inventory / source size | `tools/check-test-inventory.sh`, `tools/check-module-size.sh` |
| Public website | `tools/generate-privacy-support-pack.py`, `tools/check-privacy-support-pack.py`, `tools/check-public-publication.py` |
| Paid private push | `tools/git/install-private-push-guard.sh`, `tools/git/push-private-review-branch.sh` |

Read the script header/owning README for shell and SDK requirements. Lack of an OS-specific SDK is
reported as unexecuted; it is not a reason to run a GitHub-hosted job.

Run focused checks while implementing. Inventory may enumerate native tests and is comparatively
expensive; update it after semantic changes stabilize. Full formal closure runs only on clean,
frozen source. Store raw logs outside Git and bind formal receipts to their actual source/artifacts.

Internal organization already includes `gates/`, `git/`, `lib/` and `tests/`.
New helpers go with their tool family. Moving existing root scripts requires migrating all callers,
source-binding lists and execution inventory together; path renames are not ordinary file cleanup.
