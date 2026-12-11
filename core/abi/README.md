# Canonical Core ABI manifests

`tools/core_abi_manifest.py` is the only writer for the generated files in this directory and
`core/include/superconnect_core_abi_identity_v1.h`.

The generator asks Clang for the public declarations and complete record layouts exposed through
`superconnect_core.h`. It records every exported `sc_*` symbol and signature, C calling convention
and visibility, every public `SC_*` enum value, public typedefs, and each complete `Sc*` struct's
size, alignment, field types and field offsets. The exact build target and the `full` or `minimal`
variant are then added to the materialized manifest.

The supported target matrix collapses to three generated declaration/layout surfaces:

- `apple-lp64.json`
- `unix-lp64.json`
- `windows-llp64.json`

`core/build.rs` resolves the target and variant against those surfaces, writes the complete
canonical manifest into Cargo's `OUT_DIR`, and exports the first 64 bits of that manifest's SHA-256
as `sc_core_abi_identity_v1()`. No crate version, source hash, manually typed ABI constant or other
input participates in that identity. `tools/build-core-ffi.sh` also publishes the same resolved
`core-abi-manifest-v1.json` beside each target archive.

The ABI identity and the archive receipt are separate contracts. The canonical builder rejects a
dirty or hidden-index source, computes a path/mode/Git-blob/raw-content identity for every Core and
ABI build input, and compiles an isolated `git archive HEAD` snapshot. It runs
`generate-set --check` inside that snapshot, then embeds one private, non-exported object marker
containing the full manifest SHA-256, exact target, full/minimal variant, `ffi-release` profile,
source commit/tree, build-input identity and `clean=1`. It rechecks the source identity after the
build and receipt operation. Ambient Rust flags, wrappers and target linker/runner overrides are
rejected.

`tools/core_ffi_receipt.py` independently requires the same clean source and input identity, parses
the archive member graph (including trailing-byte checks), requires exactly one marker in a real
object member, and compares the exact `sc_*` global symbol set with the manifest using `llvm-nm`
from Rust 1.97.1's pinned `llvm-tools-preview` component. It also re-runs the archive architecture
check. `dev-ffi` is diagnostic and never receives a canonical receipt.

Regenerate after an intentional public ABI change:

```sh
PYTHONDONTWRITEBYTECODE=1 python3 tools/core_abi_manifest.py generate-set
```

The ABI gate uses `generate-set --check`, so editing a generated surface or identity header by hand
fails closed. A manifest change requires an explicit ABI compatibility review; regeneration is not
itself approval to ship a breaking ABI.
