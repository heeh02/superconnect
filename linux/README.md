# Windows–WSL development endpoint

This application exercises actual X11 window capture, H.264 encode/decode, authenticated TCP and
WSLg window display. It is an opt-in, view-only development endpoint. It captures a selected X11 window and does not capture a complete WSL desktop.

## Build and run

Use the repository-pinned Rust toolchain on x86_64 Linux. Native effects require a C++17 compiler,
X11 development headers/libraries and FFmpeg 8 development headers/libraries (avcodec 62,
avutil 60 and swscale 9), with the libx264 encoder available. A separately extracted, verified
dependency root can be selected without changing system packages:

```sh
export SC_LINUX_MEDIA_ROOT=/path/to/dependency-root
export CARGO_TARGET_DIR=/path/to/build-cache
cargo build --locked --manifest-path linux/Cargo.toml
"$CARGO_TARGET_DIR/debug/superconnect-linux-dev"
```

For system dependencies, omit SC_LINUX_MEDIA_ROOT. Run inside an active X11/WSLg session.
The default listener is 127.0.0.1:8891; the Windows development receiver uses 127.0.0.1:8890.
Both use mirrored localhost on the acceptance host. No firewall or global network change is needed.

The window stays still while idle. Press **S** to share it and animate the marker against a
steady background, or select another explicit X11 window with `--capture-window XID`. The capture worker reads
the OS drawable; it does not feed the animation buffer directly to the encoder. This first
implementation requires even capture dimensions and stops clearly if the selected window changes
size or disappears.

- **S** starts or stops Source; `--target 127.0.0.1:8890` selects the numeric destination.
- **Y / N** accepts or declines the displayed peer's pairing request.
- **Esc** stops both directions and the listener; **R** starts listening again after teardown.
- **Q** or the window close button exits and drains owned workers.
- `--fps 30 --bitrate 5000000` selects Source encoder settings.
- `--help` prints the complete command-line entry points.

Use the distinct Windows Linux-development product for the other endpoint, select the desired
display and enter 127.0.0.1:8891 before Share. Standard and the private Mac-peer product retain
their own admission and profile boundaries.

## Pairing and recovery

The Linux identity and verified credentials exist only in process memory. Stop/reconnect during
one launch retains them. Exiting and restarting Linux creates a new identity and requires new
consent. The application never reads or deletes a production profile.

The first Source HELLO wait allows the existing 75-second pairing window for the remote peer's
normal approval. A valid HELLO_ACK switches to the 10-second authentication budget; Stop remains
available during the wait. If a request expires, start a fresh connection when both peers are ready.

If the final ACK of the first pairing is lost, the current Core contract can leave asymmetric
credentials: the responder has saved the key while the initiator has not received confirmation.
Retry with the same identity fails closed. Explicitly restart this private Linux application,
then approve the new peer identity. This is a bounded development recovery procedure, not
durable production pairing recovery; it does not roll back a possibly delivered credential.

## Ownership and evidence

Core owns authentication, records, framing, capability negotiation and session decisions.
The sibling `transport/` crate owns real TCP effects and default TCP_NODELAY.
Rust application workers own capture/encode, read/write, timers and bounded delivery; the UI
only projects events, issues intent and acknowledges an actual native render call.
Native C++ owns X11 and FFmpeg effects. Closing wakes socket I/O and joins owned workers.
The receiver decodes every accepted H.264 access unit in order. It retains one unclaimed
pixel buffer for the UI. A newer decoded frame replaces that buffer when rendering falls
behind. The local `superseded` count tracks these replacements separately from render calls.

Operation metrics distinguish capture, encode, local write completion, decode and render calls.
Ping/Pong is local-clock RTT. Each window composes its frame in an offscreen pixmap, then copies
it to the visible window in one X11 operation. Render duration measures submission to X11. Physical
scan-out and one-way latency need separate measurement. The executable writes JSON to standard output:
stage metrics sampled every 250 ms and a record for each successful native render call.
At most one sample per role waits for the UI. While it is pending, workers continue processing
TCP traffic and updating cumulative counters without filling the event queue.
The decoded-output-to-render interval includes the local UI queue and render call; it is not
capture-to-display latency. Keep these logs with the exact binary/configuration outside Git.

```sh
cargo test --locked --manifest-path linux/Cargo.toml --no-default-features --lib
cargo test --locked --manifest-path linux/Cargo.toml
cargo run --locked --manifest-path linux/Cargo.toml --example native_smoke
# Optional headless regression with Xvfb and xauth installed
xvfb-run -a -s "-screen 0 1280x800x24 -nolisten tcp" cargo run --release --locked --manifest-path linux/Cargo.toml --example native_smoke -- --present-stress
cargo run --locked --manifest-path linux/Cargo.toml --example runtime_smoke
cargo run --locked --manifest-path linux/Cargo.toml --example runtime_smoke -- --approval-delay-ms 12000
xvfb-run -a -s "-screen 0 1280x800x24 -nolisten tcp" cargo run --locked --manifest-path linux/Cargo.toml --example runtime_smoke -- --stall-render
```

The native smoke captures actual X11 content and checks codec/display effects locally.
The runtime fixture creates two test-owned peers/windows, explicitly approves its fixture pairing,
and exercises three authenticated capture-to-render rounds with Stop, reconnect and receiver
drawable readback. With `--stall-render` the first round deliberately waits for at least
80 decoded frames before taking any output. It checks that every replaced output is counted,
that unpainted frames receive zero render credits and that rendering resumes on fresh pixels.
Its automated fixture approval is not human-consent evidence.
It cannot establish Windows↔WSL casting. That acceptance additionally requires both frozen
endpoints, normal consent, changing visible received pixels, Stop, two reconnects and transport
interruption. Machine-specific recipes, raw logs and artifacts stay in the private host evidence
directory, outside Git.
