#!/bin/zsh
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"
export PYTHONDONTWRITEBYTECODE=1

python3 - <<'PY'
try:
    from jsonschema import Draft202012Validator
except (ImportError, AttributeError) as error:
    raise SystemExit(
        "release_manifest_direct_v4_requires_jsonschema_draft_2020_12: %s" % error
    )
PY

"$root/tools/gates/run" list >/dev/null
python3 -m json.tool \
  "$root/qa/contracts/direct-artifact-inspection-v1.schema.json" >/dev/null
python3 -m json.tool \
  "$root/qa/contracts/release-manifest-direct-v4.schema.json" >/dev/null
python3 -m unittest \
  tools.tests.test_release_manifest_direct_v4 \
  tools.tests.test_direct_release_v4_inspection \
  tools.tests.test_direct_release_v4_schema \
  tools.tests.test_direct_update_feed_v1
python3 "$root/tools/release_manifest_direct_v4.py" --help >/dev/null
python3 "$root/tools/direct_update_feed_v1.py" --help >/dev/null

# The additive profile keeps the Store v3 CLI and its independent retired-tier negatives callable.
python3 "$root/tools/release_manifest_v3.py" --help >/dev/null
python3 -m unittest \
  tools.tests.test_release_manifest_v3.ReleaseManifestV3Tests.test_periodic_consumable_and_custom_service_fields_fail_closed \
  tools.tests.test_mac_release_manifest_v3.MacReleaseManifestV3Tests.test_cli_rejects_retired_or_duplicate_options

print 'release_manifest_direct_v4_contract:PASS:standalone-standard:sdk13-source-only:mac-android-release-hold:windows-x64:native-inspector-snapshotted:durable-advancing-feeds'
