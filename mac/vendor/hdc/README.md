# Bundled HDC for Intel macOS

`x86_64/hdc` is the x86_64 HDC from the official OpenHarmony SDK 6.1.0.31
toolchains archive (API 23). It is bundled so Intel Mac users do not need to
install DevEco Studio or a system HDC.

The public source tree omits the two prebuilt binaries. On macOS fetch and verify them with:

```sh
./tools/fetch-hdc-macos-x86_64.sh
```

The archive is distributed by `repo.harmonyos.com`, has SHA-256
`548db2c51667f8f81343edb0c830fd87a0b08e74d71a4b4baae83fef5243079b`,
and contains HDC 3.2.0c. Both binaries are signed by Developer ID Application
`OpenAtom Foundation (RVSQZNHQM5)`. HDC targets macOS 10.13 or newer and loads
the adjacent `libusb_shared.dylib` through `@rpath`.

## Current artifact checksums

```text
72f33401ba8576c4c591d03394c98aa78c60511a15b5e3e6f22b3e59ada3b9ef  hdc
e281cf0883d36e3a4b5c1b2c34f04218c6dd14709bd01aeeb11469b575a0ade8  libusb_shared.dylib
```

The SDK's unmodified `NOTICE.txt` and component licenses are in `licenses/`
and are copied into the application bundle by `build-app.sh`.

This artifact has been verified for architecture, signature, dependencies,
startup, and server-port isolation on Apple Silicon through Rosetta. Intel Mac
hardware and a commercial HarmonyOS MatePad must still be verified together;
that device matrix is not inferred from successful local execution alone.
