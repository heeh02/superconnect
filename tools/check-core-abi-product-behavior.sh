#!/bin/zsh
# Run the portable mobile Core ABI evidence-contract and shared publication regressions.
set -euo pipefail

ROOT="${0:A:h:h}"
WORK="$(/usr/bin/mktemp -d "${TMPDIR:-/tmp}/sc-core-product-behavior.XXXXXX")"
trap '/bin/rm -rf -- "$WORK"' EXIT
cd "$ROOT"

PYTHONPYCACHEPREFIX="$WORK/pycache" /usr/bin/python3 -m py_compile \
  tools/core_abi_product_paths.py \
  tools/core_abi_product_posix.py \
  tools/core_abi_product_publish.py \
  tools/json_schema_structure.py \
  tools/mobile_core_abi_product_behavior.py \
  tools/tests/test_core_abi_product_publish.py \
  tools/tests/test_mobile_core_abi_evidence_io.py \
  tools/tests/test_mobile_core_abi_product_behavior.py \
  tools/tests/test_json_schema_structure.py

PYTHONDONTWRITEBYTECODE=1 /usr/bin/python3 tools/json_schema_structure.py \
  qa/contracts/mobile-core-abi-product-behavior-v2.schema.json

PYTHONDONTWRITEBYTECODE=1 /usr/bin/python3 -m unittest -v \
  tools.tests.test_core_abi_product_publish \
  tools.tests.test_mobile_core_abi_evidence_io \
  tools.tests.test_mobile_core_abi_product_behavior \
  tools.tests.test_json_schema_structure

print -- 'ok: mobile Core ABI evidence-contract and shared publication regressions'
