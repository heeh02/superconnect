#!/bin/zsh
set -euo pipefail

root=${0:A:h:h}
cd "$root"

python3 -m json.tool "$root/qa/contracts/release-manifest-v3.schema.json" >/dev/null
PYTHONDONTWRITEBYTECODE=1 python3 -m unittest \
  tools.tests.test_release_manifest_v3 tools.tests.test_mac_release_manifest_v3 \
  tools.tests.test_harmony_release_manifest_v3 \
  tools.tests.test_android_standard_release_inspector tools.tests.test_android_release_manifest_v3 \
  tools.tests.test_windows_release_receipt tools.tests.test_windows_release_manifest_v3 \
  tools.tests.test_ipados_release_manifest_v3
python3 "$root/tools/release_manifest_v3.py" --help >/dev/null
python3 "$root/tools/mac_release_manifest_v3.py" --help >/dev/null
python3 "$root/tools/harmony_release_manifest_v3.py" --help >/dev/null
python3 "$root/tools/android_release_manifest_v3.py" --help >/dev/null
python3 "$root/tools/windows_release_receipt.py" --help >/dev/null
python3 "$root/tools/windows_release_manifest_v3.py" --help >/dev/null
python3 "$root/tools/ipados_release_manifest_v3.py" --help >/dev/null

print 'release_manifest_v3_contract:PASS:28-68-one-time:legacy-price-schema-readable:price-observation-bound:666-excluded:publish-once'
