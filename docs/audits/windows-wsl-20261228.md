# Windows and WSL bidirectional loopback evidence

The authorized 5080 workstation ran both directions on 2026-12-28 local time (2026-12-27 UTC). Both were internal view-only sessions between the native Windows lab programs and the Linux development application in isolated Xvfb on WSL2 Ubuntu 22.04. The Windows programs use the shipping source/receiver runtimes with in-memory authorization and test-owned windows. No desktop monitor, system input, persistent user identity or test-only protocol was used. No firewall or host network configuration changed.

## Exact artifacts

| Artifact | Source commit | SHA-256 |
|---|---|---|
| Windows source `superconnect_windows_android_lab_tests.exe` | `31a6e423d37a4ad35958b04456444a53960a665e` | `11FA906D9DC0A748DF27415C56EAA4E736DC9AC63983A333F9DC0188B063909B` |
| Windows receiver `superconnect_windows_android_receiver_lab_tests.exe` | `31a6e423d37a4ad35958b04456444a53960a665e` | `F9F1D761B7F5820546816D55AEF9A3A14DED6E9BF344A1B6E19E5DF742924B3B` |
| WSL release `superconnect-linux-dev` | `c8d43bd61b65d8ff2143e2b804aa853619054487`, tree `75b5b7433fea283ef18abdd55aca7ef5cf517f62` | `262ca3ee79e44e8d5b2f97150b2b40385582b0573b662a31e732a1f2d5442133` |

The Linux source tree matches integrated main `f72aab75ac4b9fb284373fe5ede957e30a04bf4d`. Windows agent supplied the Windows source-to-binary mapping. Both copied binaries were rehashed before launch. The Windows source used the software-encoder build. These results cannot validate subsequent hardware-encoder changes.

## Reproduction

Use fresh directories, unused local ports and fresh identities on every run. The Windows copies were taken from `C:\Superconnect-qa\lab\31a6e42` and launched in `C:\Superconnect-qa\runs\linux-2794-c8d43-01`. PowerShell placeholders below stand for that fresh directory and the exact ephemeral ID printed by the Linux process.

```bash
./tools/with-rust-toolchain.sh cargo build --offline --locked --release --manifest-path linux/Cargo.toml --bin superconnect-linux-dev
"$CARGO_TARGET_DIR/release/superconnect-linux-dev" --listen-port 18996 --target 127.0.0.1:18997 --fps 30 --bitrate 5000000
```

The Linux application ran in Xvfb at 1280×800×24 with TCP display access disabled. A test driver addressed only the XID from the new application's readiness log after matching the process ID, title and 960×572 geometry. It read the rendered status strip and sent an explicit local key event for each operator action. The records below omit the disposable peer identifiers.

### Windows to WSL

```powershell
& .\superconnect_windows_android_lab_tests.exe --run --test-window --host 127.0.0.1 --port 18996 --soak-seconds 30 --stop-file (Join-Path $run 'stop')
```

The Windows sender reached the Linux listener on `127.0.0.1:18996` through built-in WSL localhost forwarding. It captured only its own animated 640×360 WGC window. The operator matched the complete temporary desktop label printed by `PAIR_CHECK` against the Linux `PAIR` prompt and the displayed test-peer suffix, then sent Y to that prompt. The application reported an authenticated receiver.

| Measurement | Observation |
|---|---|
| Windows latest peer feedback | 30,008 ms span. Complete, submitted, decoder output and RenderCalled each 450. Last source ID 450. |
| Windows callback to feedback | 274 matched samples, zero unmatched. P50/P95/P99 histogram upper bounds 53/84/98 ms. Maximum 99,071 µs. |
| Linux local X11 calls | 451 separate render events for 451 distinct consecutive IDs 1 through 451. Physical presentation flag false on all 451. Last periodic sample observed 449. |
| Linux decoded to render call | 451 samples. Nearest-rank P50/P95/P99 11,892 / 14,230 / 15,907 µs. Maximum 17,028 µs. |
| Linux X11 render operation | Nearest-rank P50/P95/P99 10,560 / 12,641 / 14,211 µs. Maximum 15,127 µs. |
| Linux drawable readback | During the window from 1 to 29 seconds after approval, 62 of 62 samples had distinct hashes. Sampled every eighth pixel in each axis below the 32-row status strip. |
| Stop | Windows reported idle, capture stopped, encoder stopped, transport stopped and process exit 0. Linux displayed that the peer closed the TCP stream. |

The sender's feedback sample, the receiver's periodic summary and the receiver's individual render-call log are independent observations taken at different moments. The counters must remain distinct. The reverse test used the same Linux process and a different test peer.

### WSL to Windows

```powershell
& .\superconnect_windows_android_receiver_lab_tests.exe --run --port 18997 --expect-id $linuxPeer --approve-file (Join-Path $run 'approve') --soak-seconds 15
```

The Windows receiver bound only loopback. The WSL network mode was NAT. A single-use local relay reused the mobile team's transparent byte-copy code, with both listener and sink fixed to `127.0.0.1:18997` in their respective network namespaces. Its only path was WSL TCP → standard input/output → Windows loopback TCP. It accepted one client, closed the listener immediately and exited after the session. No protocol adaptation, authorization or record processing occurred in the relay.

The operator started the Linux sender with S. It captured its own 960×572 X11 application window. After the Windows receiver reported `PAIR_REQUEST matched=1` for the specific Linux process's ephemeral peer ID and a new consent path, the operator explicitly issued a separate approval.

```powershell
[System.IO.File]::WriteAllText((Join-Path $run 'approve'),'APPROVE',[System.Text.Encoding]::ASCII)
```

| Measurement | Observation |
|---|---|
| Authorization and video | Windows reported records active and view-only, one configuration at 960×572 with a requested rate of 30 fps. The first decoder output reported zero-copy. |
| Receiver counts | Complete 719, submitted 713, decoder output 713, RenderCalled 713, presented 0. The last periodic sender sample was 715 sent. |
| Time and recovery | First-to-last render-call span 33,429,243 µs. Maximum gap 313,080 µs. One recovery, one keyframe request, zero resets and zero recovery anchors. |
| Stop | Explicit Linux S stopped the source. Windows observed disconnect, reported PASS and exited 0. The transparent relay exited 0. Linux Q drained owned workers. |

The receiver observed six more complete units than submitted units. The logs alone do not establish a cause. The negotiated 30 fps is a configured target. These measurements cannot establish sustained 30 fps, zero frame loss, physical scan-out, optical latency, separate-device networking, real monitor permission, reconnection across process restarts, authenticated releases or hardware-encoder behavior.

## Private workstation records

Each job's raw log is `C:\5080lp-jobs\<job-id>\output.log`. Keep raw logs private because they can contain ephemeral identifiers and local paths.

| Role | Job ID |
|---|---|
| Linux build | `20261228-050223-sc-core-app-b36c51` |
| Linux private Xvfb session and consent timestamps | `20261228-050403-sc-core-x11-interop-1dcaf9` |
| Windows sender | `20261228-050434-sc-core-win-source-1-f5351e` |
| Windows receiver | `20261228-050522-sc-core-win-receiver-1-3eb968` |
| Single-use transparent relay | `20261228-050544-sc-core-loopback-9f0797` |

The WSL evidence directory is `$HOME/sc-product-core-20261228/interop-pr5-31a6e42`. Files include `case.py`, `inspect-x11.cpp`, `loopback.py`, `linux.log` and `drawables.txt`. The executable was built under `$HOME/sc-product-core-20261228/pr5-target/release`.

| Local record | SHA-256 |
|---|---|
| `linux.log` | `8a5985baa2711aa1170333999d78804235132dc60c9f67a816f51450484388c2` |
| `drawables.txt` | `27554234af25c6f92baf8bbe5bb250ddb67a7a641da894b5b10502e7c03386b0` |
| `loopback.py` | `e1e5122243159f53f662192c3f36feef5ea2526419ff32950f67f285d26804f3` |
