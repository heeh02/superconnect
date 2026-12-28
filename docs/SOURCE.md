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

- The application source has no account activation, license server or third-party payment SDK.
  Obtaining a platform SDK or signing service may require its provider's account and terms;
  native HarmonyOS SDK access is such a current build blocker.
  Native SDKs, release signing keys, private logs and evidence stay external.
  Distribution and device checks require genuine records for the target channel.
- The project code uses the [MIT license](../LICENSE). External libraries and tools retain their
  own licenses. The pinned Gradle wrapper is included. Intel macOS HDC and libusb binaries are
  obtained separately with [the verified fetch script](../tools/fetch-hdc-macos-x86_64.sh).
  See [HDC notices](../mac/vendor/hdc/licenses/) and the licenses of your local FFmpeg and x264
  builds before distributing native bundles.
- The historical reference workflow has no triggers; the product recipe is manual-only.
  This round runs on the 5080 workstation and does not dispatch hosted Actions.
  Production publication requires
  the relevant native verification, signing and distribution evidence described in
  [RELEASING.md](RELEASING.md).

## Current engineering priorities

The current scope covers the four consumer platforms while preserving Linux/WSL and iPadOS.
Windows and Linux development peers have completed both media directions on one 5080 host;
their exact source, explicit consent, local relay and rendering limits are in the
[laboratory record](audits/windows-wsl-20261228.md). Cross-device acceptance, interrupted-network
recovery and sustained display on each target remain distinct checks. The
[productization audit](audits/productization-20261228.md) lists current bugs and platform evidence.
Keep network round-trip time separate from capture-to-display latency when reporting results.
