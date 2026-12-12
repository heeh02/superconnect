# Public source and verification

The public tree includes the Rust Core, TCP transport, six platform adapters, website,
test suites, release verification and build tooling. All supported features are available
without online activation. Standard names the default build. The [older preview](https://github.com/heeh02/superconnect/tree/v0.2.2)
remains available in its original history.

## Independent builds

With rustup, a C/C++ toolchain, Python 3, Bash and the native build dependencies installed,
run the following from a Linux checkout. Cargo resolves the versions in the committed lockfiles.

```sh
bash tools/check-source.sh
bash tools/check-source.sh --linux-media
```

The first command checks the native inputs, runs the Core and transport suites and the
transport C/C++ loopback tests. The optional media checks require x86_64 Linux, X11 headers,
FFmpeg 8 with libx264, Xvfb and xauth. They exercise concurrent capture during rendering and a
three-session round trip over real local TCP with test-owned approval. They measure changes in
the X11 drawable. Physical display timing and interactive interoperability require native devices.

See [Linux](../linux/README.md) and [Windows](../windows/README.md) for interactive use.
When calling the transport from Rust, use its safe socket types. Direct calls to its raw-pointer
exports require an unsafe block and adherence to the documented lifetime rules. The C entry
points keep their version 1 signatures.

## External inputs

- A source build needs no account, license server or third-party payment SDK.
  Native SDKs, release signing keys, private logs and evidence stay external.
  Distribution and device checks require genuine records for the target channel.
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
