# Connection identity and admission

Current source references: Mac `DeviceStore`, `ConnectionPolicy`, `ConnectionCoordinator`;
Rust `core/src/admission.rs` and listener/session owners; Harmony
`TcpAdmissionAdapter`/`TcpClientSocketOwner`. This is a current design reference, not old device
evidence or a complete cross-platform concurrency proof.

A discovered card, a network address and an authenticated peer identity are different values.
Wireless mDNS/BLE/manual observations can describe the same peer. Mac `DeviceStore` groups current
wireless observations by peer key or host/port, while wired identity remains a different namespace.
Known authenticated peer identity reconciles duplicates after handshake.

A receiver preserves its active owner according to canonical admission policy. Rejecting a second
connection must not overwrite the active socket, decoder or input slot. Separate physical
receivers have independent sessions; do not introduce one global app lock that prevents them.

Mac pre-connect admission is a best-effort native identity check; it cannot establish trust from
an IP. The existing host-only conflict key may conservatively reject distinct peers behind one
address. That limitation needs a concrete scenario before changing identity semantics.
Fresh discovery/recovery must not silently reuse an old endpoint after invalidation.

A rejected duplicate, a recoverable network failure and revoked authorization are different typed
facts. GUI projection cannot turn rejection into a global disconnected state that disables another
healthy connection. See [ARCHITECTURE.md](ARCHITECTURE.md) for lifecycle boundaries and
[CONNECTION-RELIABILITY.md](CONNECTION-RELIABILITY.md) for device verification.
