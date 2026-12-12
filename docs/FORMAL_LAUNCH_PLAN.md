# Release scope

The default application on every platform is free. All implemented roles and supported
media options are available without an account. A connection still requires the supported
protocol, explicit pairing, appropriate OS permissions and negotiated capabilities.

## Public preview

The first free mainline preview targets Windows x64 and Android arm64. Publish only the
default Windows application and the Standard Android test APK with hashes, clear signature
status and device limitations. Keep private test compositions, device traces, build caches,
debug symbols and signing secrets out of the distribution. A preview does not replace
the [formal release procedure](RELEASING.md).

## Stable promotion

- Build the reviewed source on each native toolchain, bind artifact identities and verify
  signatures, launch and upgrades. Rebuild when the candidate source changes.
- Test the actual advertised pairs in both directions. Cover first enrollment, rejection,
  cancellation, reconnect, interrupted transfer, display updates, sleep, lock and stop.
  Check that read-only sessions cannot emit control data and that permission loss releases input.
- Measure latency under actual capture, encoding and display. Preserve crash diagnostics,
  hashes and signed review evidence separately from user-facing downloads.
- Qualify each channel independently. Publish the appropriate signed package and verified
  update metadata only after review. A successful local build gives no store approval.
