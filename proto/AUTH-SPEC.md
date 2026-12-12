# SC-AUTH-v1 — Frozen Interface Contract (H4/M10 wireless trust)

The single source of truth all product platforms implement against. **Frozen** — do not change a field
name, byte order, label, or message shape without regenerating `proto/auth-vectors.json` and updating
all platforms together. Crypto golden vectors: `proto/auth-vectors.json` (independent python reference).

## 1. Crypto primitives (per `auth-vectors.json`)

- **HMAC** = HMAC-SHA256(secret, **UTF-8 bytes of** context-string). `proof` is base64.
- **ECDH** = **NIST P-256** (secp256r1). Private key = 32-byte big-endian scalar. Public key = x9.63
  **uncompressed** `0x04 ‖ X(32) ‖ Y(32)` = 65 bytes, base64 on the wire. Shared = 32-byte X coord.
- **KDF** = HKDF-SHA256(ikm = ECDH shared, salt = 16 random bytes, info = UTF-8 `"SC-PAIR-v1"`, L = 32).
- **AEAD** = AES-256-GCM, key = HKDF output, 12-byte nonce, AAD = UTF-8 `"SC-PAIR-v1"`,
  `encSecret` = ciphertext ‖ 16-byte tag (48 bytes for a 32-byte secret), base64.
- **secret** = 32 random bytes, the long-lived per-pair credential. Never on the wire in clear.

### `AuthCrypto` module interface (identical across platforms; Mac+Android done & KAT-verified)
```
hmac(secret: bytes, context: string) -> bytes
verify(proof: bytes, secret: bytes, context: string) -> bool        // constant-time
contextMac(macPeerId, tabletPeerId, nonceB64) -> "SC-AUTH-v1|{macPeerId}|{tabletPeerId}|{nonceB64}"
contextPad(macPeerId, tabletPeerId, macNonceB64) -> "SC-AUTH-v1|{tabletPeerId}|{macPeerId}|{macNonceB64}"
deriveEcdhKey(myScalar32: bytes, peerPubX963_65: bytes, salt16: bytes) -> key32   // P-256 ECDH + HKDF
seal(plaintext, key32, nonce12, aad) -> bytes      // AES-256-GCM, returns ct‖tag
open(encSecret, key32, nonce12, aad) -> bytes
newEphemeralKeyPair() -> (scalar32, pubX963_65)    // P-256
randomBytes(n) -> bytes ; newSecret() -> bytes32   // CSPRNG
```

### `SecretStore` module interface (per-pair secret persistence, secure store)
```
secret(for peerId: string) -> bytes?      // nil = not enrolled → caller must (re)pair
store(secret: bytes, for peerId: string)  // upsert, secure store
remove(for peerId: string)
```
Mac uses Keychain. Harmony uses `@ohos.security.asset` (Tag.SECRET).
Android uses its framework AndroidKeyStore AES-GCM wrapper in `SecretStore.kt`;
it does not use Jetpack EncryptedSharedPreferences. These are persistence adapters, not wire changes.

## 2. Handshake wire (additive JSON in the existing CONTROL channel — FrameCodec UNCHANGED)

`sc_auth_wire_encode_v1` and `sc_auth_wire_decode_v1` in the common Rust core are the sole
JSON codec authority for `auth`, `auth_ack`, and `pair_secret`. Android, HarmonyOS, macOS, and
Windows adapters map fixed records and raw bytes only; the iPadOS adapter must use the same ABI
before its first signed device build and must not introduce a platform codec.

New negotiation field `authVersion: 1` distinguishes upgraded peers. All fields are additive JSON keys;
a peer **MUST fail closed** if its counterpart lacks `authVersion` (refuse, never fall back to peerId
trust). TCP port forwarding (HDC or ADB) uses the same mutual authentication and encrypted
records as a LAN connection. A loopback address alone does not establish peer identity.

**Steady state (both sides hold `secret`):**
```
Mac → hello      { type:"hello", role:"mac", protocolVersion:2, authVersion:1, peerId, deviceName, caps }
Pad → hello_ack  { type:"hello_ack", role:"pad", protocolVersion:2, authVersion:1, peerId,
                   nonce:<b64 32B challenge>, needsPairing:false, caps }      // slot NOT claimed yet
Mac → auth       { type:"auth", proof:<b64 HMAC(secret, contextMac)>, macNonce:<b64 32B> }
Pad : verify proof; if OK → auth_ack + CLAIM SLOT + start video; else → error{auth_failed}, close
Pad → auth_ack   { type:"auth_ack", proof:<b64 HMAC(secret, contextPad)> }    // mutual auth
Mac : verify proof; if bad → fatal auth_failed
```

**Enrollment (unknown peer / no secret):**
```
Mac → hello      { …, ephPub:<b64 P-256 x963 65B> }                       // Mac has no secret for this tablet
Pad → hello_ack  { …, nonce, ephPub:<b64 65B>, needsPairing:true }        // raises 允许/拒绝; slot NOT claimed
       user taps 允许
Pad → pair_secret{ type:"pair_secret", encSecret:<b64 AEAD(ecdhKey, secret)>, salt:<b64 16B>, aeadNonce:<b64 12B> }
       (both derive ecdhKey = deriveEcdhKey(myScalar, peerEphPub, salt))
Mac : open encSecret → secret; persist (SecretStore) keyed by tabletPeerId
Mac → auth       { proof=HMAC(secret, contextMac), macNonce }             // proves it got the right secret
Pad : verify; persist secret keyed by macPeerId; auth_ack; CLAIM SLOT
       user taps 拒绝 → error{pairing_rejected} (existing path); no pair_secret sent
```

**Errors (existing `error` message, new reasons):** `auth_failed` (proof invalid → Mac fatal, no retry,
mirror pairing_rejected), `auth_required` (peer sent no authVersion / no secret & not enrolling → refuse).

**Migration:** forced re-pair — old plaintext-peerId "trusted" entries are display-history only; the first
post-upgrade connect from each takes the enrollment path (one 允许 tap). No silent grace.

## 3. Per-platform state-machine notes (the handshake is authored centrally, not in parallel)

- Slot/`onAuthenticated` (tablet) fires AFTER `auth` proof verifies, not at `hello_ack` (stronger anti-DoS).
- All HMAC compares constant-time. Nonces fresh per connection from a CSPRNG (no nonce DB needed).
- BLE token (M10): demoted to a non-authenticating discovery hint — it MUST NOT auto-trust anymore.
- Android wireless default flips ON → OFF (matches HarmonyOS privacy default).

## 4. Known residual risks (accepted for v1; hardening planned)

- **Active on-path MITM during ENROLLMENT.** Enrollment uses unauthenticated P-256 ECDH (TOFU). An
  attacker who is actively on-path *during the one 允许 tap* can key-substitute both ephemeral pubkeys,
  learn the minted secret, and become a fully-trusted relay (input + screen). Passive sniffers and ALL
  post-enrollment (steady-state) attacks are already defeated by the HMAC challenge-response + ECDH
  confidentiality. **Planned fix (next):** bind the ECDH transcript (hash of both ephPubs as each side
  saw them) into the auth proof context — a substituted key then fails the HMAC verify (turns a silent
  MITM into a hard auth_failed); and/or a Short Authentication String (SAS) shown on both ends at the
  prompt for the user to compare (closes the full relay MITM). Until then this narrow window is ACCEPTED.
- **Pre-auth socket admission (single-active slot).** The transport slot is taken at TCP accept (before
  auth), so an unauthenticated peer holding a socket can briefly lock out a real one (session_busy). The
  AUTH-gated slot (video/UI) is correct; an admission-layer idle/auth deadline is planned hardening.
- **On-device crypto KAT gate.** Harmony AuthCrypto (cryptoFramework) is device-only — it MUST pass an
  on-device KAT against auth-vectors.json (+ a live Mac↔tablet enroll+reconnect) before shipping.
