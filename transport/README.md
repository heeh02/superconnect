# superconnect-transport

A focused Rust TCP transport used by Linux Rust code and by the separately versioned opt-in C ABI
for native adapters. It owns socket effects only. Core remains the authority for authentication,
records, framing, sessions, capabilities and recovery decisions.

## Rust API

Add this crate as a sibling path dependency:

```toml
superconnect-transport = { path = "../transport" }
```

Use numeric `SocketAddr` values. `TcpStream::connect_numeric` takes a finite
`ConnectOptions::new(timeout)` and a clonable `CancelToken`. It creates one nonblocking socket,
starts one connection attempt and waits for readiness on that same socket. On Unix and Windows,
a readable or writable event wakes the dial immediately. The transport checks the pending socket
error before configuring the connection. Each wait is bounded by the remaining deadline and the
cancellation interval (25 ms by default). Connect and accept intervals are limited to 100 ms.

`TcpListener::bind` configures an explicit address policy and listens on the numeric endpoint.
`accept(&CancelToken)` wakes on readiness and checks cancellation at the configured interval
(10 ms by default). When binding to port zero, query `local_addr()` to obtain the chosen port.

Connected and accepted streams enable TCP_NODELAY by default. Streams are blocking by default and
support explicit read/write timeouts or `set_blocking(false)`. Windows sockets stay nonblocking
internally. Blocking calls try I/O immediately and wait only after `WouldBlock`. Bounded
readiness waits let shared shutdown interrupt a pending read or write. The default listener policy
uses SO_EXCLUSIVEADDRUSE on Windows and disables address reuse on other platforms. AllowReuse is
an explicit opt-in with platform-specific semantics.

A `TcpStream` clone is an owned shared handle to the same socket. Read calls serialize with other
read calls; write calls serialize with other write calls; one read and one write can proceed at the
same time. Calling `shutdown()` on any clone shuts down the shared connection and wakes blocked
socket I/O. `write_all_report` reports bytes and elapsed time through local socket-write completion;
it does not imply remote receipt or display.

Use `write_all_report` for serialized write-through under a platform's existing semantic scheduler.
Use `BoundedWriter` where a bounded asynchronous FIFO is needed:

- `try_submit(token, Vec<u8>)` transfers an accepted buffer to the writer and returns it unchanged
  on rejection. Tokens must be unique while outstanding.
- Accepted operations complete once, in FIFO order, as Written, Failed or Cancelled. Poll records
  contain the original token, accepted/written byte counts, queue wait, write duration and an OS
  error code when available.
- `QueueLimits` bounds both operation count and aggregate accepted bytes. Credits remain occupied
  through write completion until the matching completion is polled. That makes the completion queue
  bounded by max_items too.
- Accepted payload memory is zeroized after success, failure or cancellation. A terminal write
  error fails the remaining accepted queue in FIFO order. `shutdown()` rejects further submissions,
  cancels queued work, shuts down the shared connection to wake an in-flight write, and leaves the
  resulting completion records available for polling.

The writer sends buffers exactly as supplied. It does not frame, coalesce, parse or re-encrypt data.

## C ABI

`include/superconnect_transport.h` defines the separately versioned transport ABI. Native
callers continue to use the same C declarations. Rust code normally uses the safe types at the
crate root. Direct Rust calls to raw-pointer functions in `ffi` require an `unsafe` block and
the caller must uphold each function's `# Safety` contract.

Initialize every input and output struct with its `*_V1_INIT` macro. Use raw IPv4 or IPv6
address bytes, a host-order port and an IPv6 scope id. The ABI performs no DNS lookup.
Keep all storage aligned and valid throughout the call. Inputs must remain readable and
unchanged. Give each output exclusive storage disjoint from all other arguments.

Each nonempty buffer must contain the specified number of initialized bytes in one allocation.
A zero byte count permits a null buffer. Lengths above `isize::MAX` are rejected before accessing
the buffer. Reads fill caller-owned memory. The writer checks capacity, duplicate tokens and
terminal state before copying a submission. Accepted bytes enter bounded Rust ownership. The
writer retains no caller pointers or callbacks. Poll the writer for completion records.

Use only live opaque handles returned by this ABI. Release each at most once, after all calls
using it have returned. A cancel handle may be shared with one in-flight connect or accept.
Cancel it from another thread to stop the operation. Stream shutdown may run concurrently with
reads or writes to wake them. Writer shutdown is terminal and may run concurrently with submit
or poll. Freeing a writer shuts down the shared TCP stream and joins its worker.

The implementation checks required pointers for null, validates struct size, API version, flags
and endpoint fields, and guards exported calls against Rust panics. Free accepts null. The ABI
cannot validate an arbitrary non-null pointer supplied by a caller.

## Local verification

From the repository root on WSL/Linux:

```sh
cargo clippy --offline --locked --manifest-path transport/Cargo.toml --all-targets -- -D warnings
cargo test --offline --locked --manifest-path transport/Cargo.toml
bash transport/tests/abi-smoke.sh
```

These tests exercise local TCP accept/dial, default NODELAY and blocking behavior, FIFO byte
ordering, dual queue limits, terminal errors, shutdown waking blocked reads, cancellation of
accepted in-flight and queued writes, and buffer wiping. They do not stand in for native Windows
builds or actual casting consumers.
