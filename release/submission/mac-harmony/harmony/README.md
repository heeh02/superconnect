# HarmonyOS listing submission pack

This directory is the offline, source-bound listing lane for the first advertised
Mac-source to HarmonyOS-receiver release. It contains templates, policy worksheets and preparation records: no
screenshots, signed App Pack, store listing ID, device receipt, purchase receipt, or readiness
claim is committed here.

The committed `template-v1.json` is intentionally `TEMPLATE`. Its media authority is intentionally
`BLOCKED`: on 2026-08-25 the current public Huawei release documentation confirmed that localized
introduction, features, and visual assets are part of the AppGallery release workflow, but the
exact current screenshot/icon quantity, pixel dimensions, formats, and size limits could not be
recovered from a publicly verifiable Huawei specification table. Third-party summaries were not
used as authority and no dimensions were guessed.

Validate the committed template:

```sh
python3 tools/check-harmony-listing-submission.py \
  --pack release/submission/mac-harmony/harmony/template-v1.json
```

Regenerate the claim-free blocked receipt after a reviewed change to the authority input:

```sh
python3 tools/harmony_media_authority_receipt.py blocked \
  --authority release/submission/mac-harmony/harmony/media-spec-authority-v1.json \
  --output release/submission/mac-harmony/harmony/media-spec-authority-receipt-v1.json \
  --replace
```

A private final pack may become `OFFLINE_READY` only after all of the following are available from
the same declared release source and artifact:

- an official Huawei media-specification input with a verifiable HTTPS source and exact rules;
- five real, unedited physical-device captures covering idle, pairing, connected, permission, and
  local-exit states;
- per-slot source/artifact/raw hashes and exact device/OS/orientation metadata;
- real public companion, privacy, and support URLs plus companion version and SHA-256;
- final review notes with no placeholders, personal addresses/identifiers, fabricated screens, or
  unverified product-direction and latency claims.

The checker now has a fail-closed `OFFLINE_READY` authority path, but a self-edited
`media-spec-authority-v1.json` still cannot turn `BLOCKED` into verified authority. A VERIFIED pack
must include `media-spec-authority-receipt-v1.json`, content-addressed local snapshots for every
official Huawei source, the exact authority-file hash, the canonical exact-specifications hash and
an immutable detached attestation from an independent human reviewer. The committed receipt remains
`BLOCKED` with no snapshots or review. The future final check must also consume fixed-source and
verified release-manifest evidence rather than treating matching command-line hashes as proof of a
clean source tree or signed App Pack.
Until those adapters exist, source and artifact hashes are machine-labelled `DECLARED`, local media
files may be `LOCAL_COMPLETE`, and capture provenance remains `NOT_EXECUTED`.

`OFFLINE_READY` is an offline listing-material state only. It does not alter
`qa/storefronts/commercial-v2.json`, does not make `submissionReady` true, and does not prove upload,
review acceptance, signing, device acceptance, purchase, install, or upgrade.
`READY` is reserved for the independent signed-device and Store evidence gates and is rejected by
this checker.

Official pages checked on 2026-08-25:

- <https://developer.huawei.com/consumer/en/appgallery/>
- <https://developer.huawei.com/consumer/en/doc/app/agc-help-releaseharmony-0000001933963166>
- <https://developer.huawei.com/consumer/en/doc/distribution/app/50104>
