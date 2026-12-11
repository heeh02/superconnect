# Commercial licensing

This directory owns commercial authorization code and contracts. It is deliberately separate from
`core/` and `proto/`.

- `rust/` verifies a signed, device-bound SC-LICENSE-v1 grant and exposes a small C ABI.
- `include/` contains the public ABI header.
- `sdk/` pins the independent Direct Runtime SDK source and public C header; its generated native
  packages stay in ignored build output, separate from the local SC-LICENSE verifier.
- `SC-LICENSE-SPEC.md` fixes the token and fail-closed rules.
- `DEVICE-PROOF-SPEC.md` fixes the P-256 device possession proof.
- `LICENSE-SERVICE-HTTP-SPEC.md` fixes the authenticated, account-free application DTOs while
  keeping the concrete HTTP/account/Store adapters explicitly out of this directory.

The verifier knows only `supporter` and `all-device` grants. It never receives a price, Store
product identifier, receipt, account password or casting protocol message. Store purchase effects
and secure token storage remain platform adapters; transaction validation and signing remain in
`services/licensing/`.
