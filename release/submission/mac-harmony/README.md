# Mac source to HarmonyOS receiver submission workspace

This directory holds the reviewable, offline inputs for the first advertised Superconnect release
path. It never contains signing keys, certificates with private material, Store exports, raw device
identifiers, signed applications, screenshots from personal devices, or purchase receipts.

The three lanes are intentionally separate:

- `privacy-support/` generates and validates the static public product/pricing, Terms,
  Refund/Cancellation, Privacy, Support and account-deletion content.
- `mac-companion/` binds a notarized, content-addressed Mac companion and its publication metadata.
- `harmony/` binds the HarmonyOS listing copy, permission worksheet, media authority and real-capture
  inventory.

All committed packs remain `TEMPLATE` or `BLOCKED`. A lane-local `OFFLINE_READY` result means only
that its offline inputs passed that lane's checker while external facts remain `NOT_EXECUTED`.
Offline tools cannot produce `READY`. They do not change `qa/storefronts/commercial-v2.json`, and they
are not signing, device, public reachability, Store upload, purchase, installation or upgrade
evidence.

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
hashes. Only after the authoritative release, signed-device and Store evidence gates pass may the
corresponding pending items in `qa/storefronts/commercial-v2.json` be replaced with a private evidence
dossier path. See `docs/RELEASING.md`, `docs/STORE-MEDIA-CHECKLIST.md` and
`docs/FORMAL_LAUNCH_PLAN.md` for the governing sequence.
