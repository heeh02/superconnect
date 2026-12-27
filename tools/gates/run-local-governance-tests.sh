#!/usr/bin/env bash
# Toolchain authority: release/TOOLCHAINS.lock.json
# Formal release acceptance remains local. This owned-machine gate preserves the governance and
# release-fixture coverage retained in the inert .github/workflows/ci.yml reference.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT"

python3 tools/check-free-source.py
python3 tools/tests/test_free_source.py
python3 tools/tests/test_gate_runner.py
python3 tools/tests/test_gate_runner_source_guard.py
python3 tools/tests/test_gate_runner_scope_evidence.py
python3 tools/tests/test_gate_independent_review.py
python3 tools/tests/test_gate_runner_receipt_forgery.py
python3 tools/tests/test_gate_runner_signed_evidence.py
python3 tools/tests/test_platform_capability_matrix.py
python3 tools/tests/test_windows_host_attestation.py
python3 tools/tests/test_no_transform_static_server.py
python3 tools/tests/test_signed_reinspection.py
python3 tools/tests/test_signed_android_reinspection.py
python3 tools/tests/test_signed_evidence_composer.py
python3 tools/tests/test_verify_mac_release_artifact.py
python3 tools/tests/test_core_ffi_build_inputs.py
python3 tools/tests/test_core_ffi_receipt.py
bash tools/tests/check-reproducible-toolchains-fixture.sh
bash tools/tests/check-private-push-boundary-fixture.sh
ruby tools/tests/check-ci-workflow-fixture.rb
bash tools/tests/check-platform-product-gate-fixture.sh
bash tools/tests/check-mac-server-archive-inputs-fixture.sh
bash tools/tests/check-core-archive-architecture-fixture.sh
bash tools/tests/check-module-size-fixture.sh
bash tools/tests/check-package-release-fixture.sh
zsh tools/tests/check-mac-release-identities-fixture.sh
zsh tools/tests/check-mac-notarized-companion-fixture.sh
python3 tools/tests/test_release_manifest.py
python3 tools/tests/test_release_manifest_v2.py
python3 tools/tests/test_release_source_provenance.py
python3 tools/tests/test_harmony_elf_dynamic.py
python3 tools/tests/test_harmony_release_signing_profile.py
python3 tools/tests/test_harmony_release_profile_generator.py
python3 tools/tests/test_harmony_release_secretio.py
python3 tools/tests/test_harmony_release_secret_framer.py
python3 tools/tests/test_harmony_release_workspace.py
python3 tools/tests/test_harmony_release_publisher.py
python3 tools/tests/test_harmony_release_receipt.py
python3 tools/tests/test_harmony_release_authority_graph.py
python3 tools/tests/test_harmony_release_postverify.py
python3 tools/tests/test_harmony_app_store_builder.py
python3 tools/tests/test_harmony_release_artifact.py
python3 tools/tests/test_harmony_release_manifest.py
python3 tools/tests/test_harmony_device_debug_builder.py
python3 tools/tests/test_harmony_device_debug_security.py
python3 tools/tests/test_harmony_device_debug_install.py
python3 tools/tests/test_mac_release_manifest.py
python3 tools/tests/test_ipados_release_identity.py
zsh tools/tests/check-ipados-app-store-fixture.sh
python3 tools/tests/test_device_evidence_validator.py
python3 tools/tests/test_android_device_evidence_v2.py
bash tools/tests/check-device-gate-android-fixture.sh
bash tools/tests/check-device-gate-harmony-fixture.sh
python3 tools/tests/test_privacy_support_pack.py
python3 tools/tests/test_cloudflare_static_deployment.py
python3 tools/tests/test_private_project_panel.py
python3 tools/tests/test_mac_harmony_companion_submission.py
python3 tools/tests/test_harmony_listing_submission.py
python3 tools/tests/test_harmony_media_authority_receipt.py
python3 tools/tests/test_android_core_abi_observer_contract.py
python3 tools/tests/test_android_dex_inspection.py
python3 tools/tests/test_android_core_abi_apk.py
python3 tools/tests/test_android_core_abi_collector.py
python3 tools/tests/test_harmony_core_abi_member.py
python3 tools/tests/test_harmony_core_abi_collector.py
bash tools/tests/check-mac-product-compositions-fixture.sh
zsh tools/tests/check-android-product-compositions-fixture.sh
bash android/tools/tests/check-release-signing-boundaries.sh
bash tools/tests/check-android-core-abi-observer-runtime.sh
zsh tools/tests/check-harmony-product-compositions-fixture.sh

printf 'local_governance_tests:PASS:github-runner-forbidden\n'
