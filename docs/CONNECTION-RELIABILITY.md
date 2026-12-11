# Connection and recovery acceptance

Use current code and a recorded source/artifact pair. This runbook does not certify a historical
build or every supported device.

Connection recovery refreshes discovery/path state, dials a fresh endpoint and creates a new
authenticated session. Media recovery requests a reliable IDR/anchor and observes acceptance/output.
Keep these lifetimes separate; restarting a UI view is not recovery.

Current owners include Mac `MacConnectionRecoveryDriver`, `DeviceStore.refreshEndpoint` and
`HostMediaRecoveryController`; Android `StandardSourceConnectionRecoveryOwner`; and each
receiver's progress/media owner. Read `architecture/portable-contracts-v1.json` for partial
platform adoption. Recovery WIP is not integrated until real consumers and build registration pass.

For an actual source/receiver pair, exercise:

1. Initial discovery, explicit connection/approval, record activation and first visible frame.
2. USB disconnect/reconnect, peer app restart and Wi-Fi endpoint/path changes where supported.
3. Missing peer: UI stays honest, cancellation works, no stale address fallback.
4. Decoder error or lost video dependency: request an anchor and resume on a new valid frame.
5. Preview/fullscreen and foreground/background transitions with correct resource ownership.
6. Grant loss/stop: held input releases, capture and transport stop, late callbacks stay detached.
7. Sustained use, repeated reconnect and measured recovery duration.

Report platform/OS, artifact hash/signer, source SHA, workload and raw logs; redact device IDs.
Distinguish queued writes, local network processing, decode submission, decoder output and visible
presentation. Native compilation and portable CTest do not certify Windows/Harmony/iPad hardware.

Use [ONDEVICE.md](ONDEVICE.md), platform READMEs and [RELEASING.md](RELEASING.md) for exact
build/sign/install entry points. Do not restore old test counts or old Free/VIP commands as
current acceptance. Only implemented/negotiated codec and refresh capabilities may be exercised.
