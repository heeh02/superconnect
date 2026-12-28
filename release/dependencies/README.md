# Dependency evidence

`rust-20261228.json` records the deduplicated, locked Cargo metadata graph for Core
and Transport at public commit `c8d43bd61b65d8ff2143e2b804aa853619054487` (the tree
merged in PR #5). It contains name, version, package-declared license, license-file
field and registry source; absolute cache paths and package IDs were removed.

The graph was obtained on the 5080 WSL host using the pinned Rust 1.97.1 toolchain,
`cargo metadata --locked --format-version 1` for each manifest, then replayed with
`--offline`. Neither Cargo.lock changed. The normalized JSON SHA-256 is
`69e7a7afeb9d49c8b1f0ad8488382f2d7b5b66c9f87d9d955e7bfcc1a0ad18f2`.

There are 59 package/version/source tuples: 57 registry dependencies, each with a
declared license, and the two local crates. The local crates have no Cargo license
field in this snapshot; the repository root contains the MIT license. Optional and
target-specific dependencies are included, so this is broader than a particular
linked executable. It is an inventory of package declarations, not a legal clearance,
a vulnerability scan, a complete cross-platform SBOM or proof that notice obligations
have been fulfilled. Android/Gradle, Apple, Huawei, Windows SDK and FFmpeg inputs need
their own applicable inventory and distribution notices. Keep full applicable license
texts with distributed packages; do not replace them with this JSON.
