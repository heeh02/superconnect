# Mac companion submission pack

This directory defines the offline evidence contract for the notarized
`com.superconnect.mac` companion used by the Mac-to-Harmony product path. It contains no release
artifact, signer, public URL, notarization receipt, or readiness claim.

`template-v1.json` is intentionally `TEMPLATE`. Copy it beside the final content-addressed ZIP and
content-addressed update metadata outside Git, fill it only from real release evidence, then run:

```sh
python3 tools/check-mac-harmony-companion-submission.py \
  --pack /absolute/private/submission.json \
  --expected-source-sha "$EXPECTED_RELEASE_GIT_SHA" \
  --expected-signer-sha256 "$EXPECTED_DEVELOPER_ID_LEAF_SHA256" \
  --require-offline-ready
```

The checker requires an external source pin, recomputes the ZIP and update-metadata hashes and
sizes, requires an exact three-file private directory, re-extracts the ZIP, and reuses the fixed Mac
release verifier for bundle identity, Developer ID pinning, stapling and Gatekeeper. It performs no
upload or network probe. The download and update fields are intended immutable hash-addressed HTTPS
locations with a create-only/no-replace policy; their reachability and provider receipts remain
`NOT_EXECUTED`.

An `OFFLINE_READY` pack also includes one explicit rollback strategy. Restoring a previous build
references its intended immutable ZIP URL and SHA-256; withdrawing a broken first release retains
forensic evidence and does not replace an existing object. Privacy and support URLs must pass the
offline real-host syntax checks. `READY` is reserved for independent public/provider evidence and
is deliberately rejected by this checker.
