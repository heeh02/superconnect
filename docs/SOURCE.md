# Public source and verification

The public tree contains the current first-party Superconnect source. It includes Core, TCP
transport, all six native adapters, in-tree commercial verification and licensing, the website
and local panel templates, build scripts, test suites and release tooling. The prior public
history is preserved. The [v0.2.2 tree](https://github.com/heeh02/superconnect/tree/v0.2.2)
remains available for reproducing that preview.

## Independent builds

With rustup, a C/C++ toolchain, Python 3, Bash and the native build dependencies installed,
run the following from a Linux checkout. Cargo resolves the versions in the committed lockfiles.

```sh
bash tools/check-source.sh
bash tools/check-source.sh --linux-media
```

The first command runs the Core, transport, verifier and licensing service suites and the
transport C/C++ loopback tests. The optional media checks require x86_64 Linux, X11 headers,
FFmpeg 8 with libx264, Xvfb and xauth. They exercise concurrent capture during rendering and a
three-session round trip over real local TCP with test-owned approval. They measure changes in
the X11 drawable. Physical display timing and interactive interoperability require native devices.

See [Linux](../linux/README.md) and [Windows](../windows/README.md) for interactive use.
When calling the transport from Rust, use its safe socket types. Direct calls to its raw-pointer
exports require an unsafe block and adherence to the documented lifetime rules. The C entry
points keep their version 1 signatures.

## External inputs

- CommercialPlatform is a separate project. Direct builds for macOS and Android need its
  [SDK package and operator configuration](../commercial/sdk/README.md). The in-tree
  [licensing service](../services/licensing/README.md) has its own implementation and tests.
- SDKs, credentials, signing identities, transaction records, provider evidence, deployment
  identifiers, personnel handoffs, internal dashboard data and private Git ancestry are outside
  this source distribution. Deployment examples require operator settings. Release and panel
  checks tied to those inputs require the original records. Missing records cannot grant approval.
- The project code uses the [MIT license](../LICENSE). External libraries and tools retain their
  own licenses. The pinned Gradle wrapper is included. Intel macOS HDC and libusb binaries are
  obtained separately with [the verified fetch script](../tools/fetch-hdc-macos-x86_64.sh).
  See [HDC notices](../mac/vendor/hdc/licenses/) and the licenses of your local FFmpeg and x264
  builds before distributing native bundles.
- The reference workflow has no triggers. Run checks locally. Production publication requires
  the relevant native verification, signing and distribution evidence described in
  [RELEASING.md](RELEASING.md).

## Current engineering priorities

The Linux development endpoint draws complete frames offscreen, keeps the idle scene still
and removes the previous peer's picture on replacement. The TCP adapter waits for connection
readiness on Windows and Unix. Remaining interactive checks include Windows → WSL capture,
reconnects after interruption and sustained display on target hardware. Keep network round-trip
time separate from capture-to-display latency when reporting results.
