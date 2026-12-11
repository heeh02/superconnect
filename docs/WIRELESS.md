# Wireless discovery and transport

The current design uses native discovery and transport effects around the same Rust secure session.
Platform support is recorded in `architecture/platform-effect-matrix-v1.json`.

Mac discovery adapters include Bonjour/mDNS, optional BLE and manual IP. Native HDC/ADB tunnels
handle connected devices separately. BLE advertisements and network addresses are discovery hints,
not proof of identity and not video transport.

Pairing uses the current `../proto/AUTH-SPEC.md` contract and platform secure stores.
A stored peer ID alone does not authenticate a device. LAN media/control/input pass through
SC-RECORD after activation. Any trusted-local exception is explicit connection configuration;
adapters must not infer it merely from a convenient address.

Keep listener lifetime, announced endpoint, network path and active session separate.
On endpoint/path loss, remove stale availability and follow canonical recovery. Resolver failures
must not permanently suppress a still-present peer. Peer approval and persistent secret ownership
are native effects with completion, cancellation and cleanup.

Wireless setup is reachable from disconnected UI. Unconfigured or unauthorized state may show
setup information but cannot start a casting session. Fullscreen transitions do not restart
discovery/transport. Optional Bluetooth activation remains user-triggered.

Do not rewrite system routing, DNS or proxy configuration to make discovery appear successful.
Use manual IP as an explicit user path where multicast discovery is unavailable.
Mac/Harmony optional UDP video has separate availability/recovery semantics; see
[LOWLATENCY.md](LOWLATENCY.md).

Validate native listener/discovery and secure-session fixtures, then test actual devices with the
same signed artifact. Current host compatibility is not a Wi-Fi reliability or latency guarantee.
