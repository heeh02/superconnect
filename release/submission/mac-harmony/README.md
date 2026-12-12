# Mac source to HarmonyOS receiver submission workspace

This directory holds the reviewable, offline inputs for the first advertised Superconnect release
path. It never contains signing keys, certificates with private material, Store exports, raw device
identifiers, signed applications or screenshots from personal devices.

The three lanes are intentionally separate:

- `privacy-support/` generates and validates the public website, terms, privacy and support pages.
- `mac-companion/` binds a notarized, content-addressed Mac companion and its publication metadata.
- `harmony/` binds the HarmonyOS listing copy, permission worksheet, media authority and real-capture
  inventory.

All committed packs remain `TEMPLATE` or `BLOCKED`. A lane-local `OFFLINE_READY` result means only
that its offline inputs passed that lane's checker while external facts remain `NOT_EXECUTED`.
Offline checks alone cannot establish signing, installation, upgrade or store acceptance.

Run the template checks from the repository root:

```sh
python3 tools/tests/test_privacy_support_pack.py
python3 tools/check-privacy-support-pack.py \
  release/submission/mac-harmony/privacy-support/template
python3 tools/tests/test_mac_harmony_companion_submission.py
python3 tools/check-mac-harmony-companion-submission.py \
  --pack release/submission/mac-harmony/mac-companion/template-v1.json
python3 tools/tests/test_harmony_listing_submission.py
python3 tools/check-harmony-listing-submission.py \
  --pack release/submission/mac-harmony/harmony/template-v1.json
```

Private final materials must all bind the same reviewed source SHA and the exact signed artifact
hashes. See [release checks](../../../docs/RELEASING.md) before submitting the app.
