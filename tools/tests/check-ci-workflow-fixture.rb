#!/usr/bin/env ruby
# frozen_string_literal: true

require "yaml"

root = File.expand_path("../..", __dir__)
workflow_path = File.join(root, ".github/workflows/ci.yml")
local_gate_path = File.join(root, "tools/gates/run-local-governance-tests.sh")
rust_toolchain_path = File.join(root, "rust-toolchain.toml")
workflow = YAML.load_file(workflow_path)
workflow_lines = File.readlines(workflow_path, chomp: true)
local_gate_lines = File.readlines(local_gate_path, chomp: true)
action_pins = {
  "actions/checkout" => "11d5960a326750d5838078e36cf38b85af677262",
  "actions/setup-java" => "cf277c60eb25467037889841efdb72551f06f6c3",
  "actions/upload-artifact" => "ea165f8d65b6e75b540449e92b4886f43607fa02",
  "gradle/actions/setup-gradle" => "748248ddd2a24f49513d8f472f81c3a07d4d50e1"
}

def fail_gate(message)
  warn "ci_workflow_fixture: #{message}"
  exit 1
end

def require_gate(condition, message)
  fail_gate(message) unless condition
end

def job_runs(job)
  Array(job["steps"]).map { |step| step["run"] }.compact.join("\n")
end

def canonical_workflow?(workflow)
  %w[env defaults].none? { |key| workflow.key?(key) }
end

def canonical_step?(job, commands)
  return false if %w[env defaults if strategy continue-on-error container].any? { |key| job.key?(key) }
  steps = Array(job["steps"])
  owners = steps.select do |step|
    commands.any? { |command| step["run"].to_s.lines.map(&:strip).include?(command) }
  end
  return false unless owners.length == 1
  owner = owners[0]
  return false unless (owner.keys - %w[name run]).empty?
  lines = owner["run"].to_s.lines.map(&:strip).reject(&:empty?)
  invocations = steps.flat_map { |step| step["run"].to_s.lines.map(&:strip) }.select do |line|
    line.match?(/\bswift\s+(?:build|test)\b/) || line.include?("mac/test-core-active.sh")
  end
  expected_invocations = commands.select do |line|
    line.match?(/\bswift\s+(?:build|test)\b/) || line.include?("mac/test-core-active.sh")
  end
  lines == commands && invocations == expected_invocations
end

setup_java_lines = workflow_lines.count do |line|
  line.sub(/\s+#.*$/, "").strip ==
    "uses: actions/setup-java@#{action_pins.fetch("actions/setup-java")}"
end
require_gate(setup_java_lines == 1,
             "pinned actions/setup-java must appear exactly once, found #{setup_java_lines}")
rust_toolchain = File.read(rust_toolchain_path)
require_gate(rust_toolchain.match?(/^channel = "1\.97\.1"$/),
             "rust-toolchain.toml does not pin 1.97.1")
require_gate(!File.read(workflow_path).match?(/(?:\+stable|--toolchain stable|install stable)/),
             "CI contains a moving Rust stable reference")
require_gate(!File.read(workflow_path).include?("-latest"),
             "CI contains a moving GitHub runner label")
require_gate(workflow_lines.count { |line| line.strip == 'tools/install-pinned-ripgrep.sh "$RG_ROOT"' } == 2,
             "CI must install the pinned ripgrep exactly once in each macOS contract job")
require_gate(workflow_lines.count { |line| line.strip == 'printf \'%s\\n\' "$RG_ROOT" >> "$GITHUB_PATH"' } == 2,
             "CI must publish only the two verified ripgrep directories")
require_gate(!File.read(workflow_path).include?("brew install ripgrep"),
             "CI must not install moving Homebrew ripgrep")
require_gate(workflow_lines.count { |line| line.include?('test -n "${ImageOS:-}"') } == 4,
             "every CI job must record ImageOS and ImageVersion")
require_gate(canonical_workflow?(workflow), "workflow-level env/defaults can alter the Mac graph")
%w[env defaults].each { |key| require_gate(!canonical_workflow?(workflow.merge(key => {})),
                                            "workflow #{key} fixture was accepted") }

triggers = workflow["on"] || workflow[true]
require_gate(triggers.is_a?(Array) && triggers.empty?,
             "GitHub workflow must remain a zero-trigger local reference")
%w[push pull_request workflow_dispatch schedule].each do |event|
  require_gate(workflow_lines.none? { |line| line.match?(/^\s{2}#{Regexp.escape(event)}:/) },
               "forbidden GitHub runner trigger is present: #{event}")
end
workflow_test_commands = workflow_lines.map(&:strip).select do |line|
  line.match?(/\A(?:python3|bash|zsh|ruby)\s+\S*tests\/\S+/)
end
require_gate(!workflow_test_commands.empty?, "inert workflow test reference is empty")
workflow_test_commands.each do |command|
  count = local_gate_lines.count { |line| line.strip == command }
  require_gate(count == 1,
               "local governance gate must execute exactly once: #{command}, found #{count}")
end
source_contract_commands = ["python3 tools/check-standard-storefronts.py"]
source_contract_commands.each do |command|
  workflow_count = workflow_lines.count { |line| line.strip == command }
  local_count = local_gate_lines.count { |line| line.strip == command }
  require_gate(workflow_count == 1 && local_count == 1,
               "source contract must execute exactly once in inert reference and local gate: #{command}")
end

jobs = workflow["jobs"]
require_gate(jobs.is_a?(Hash), "jobs map is missing")
%w[core-ffi-targets conformance-and-tests windows-receiver].each do |name|
  require_gate(jobs.key?(name), "existing job #{name} was removed")
end

core = jobs["core-contracts"]
require_gate(core.is_a?(Hash), "core-contracts job is missing")
require_gate(core["runs-on"] == "macos-15", "core-contracts must use macos-15")
core_runs = job_runs(core)
release_test_commands = [
  "zsh tools/tests/check-mac-notarized-companion-fixture.sh",
  "python3 tools/tests/test_harmony_elf_dynamic.py",
  "python3 tools/tests/test_harmony_release_signing_profile.py",
  "python3 tools/tests/test_harmony_release_profile_generator.py",
  "python3 tools/tests/test_harmony_release_secretio.py",
  "python3 tools/tests/test_harmony_release_secret_framer.py",
  "python3 tools/tests/test_harmony_release_workspace.py",
  "python3 tools/tests/test_harmony_release_publisher.py",
  "python3 tools/tests/test_harmony_release_receipt.py",
  "python3 tools/tests/test_harmony_release_authority_graph.py",
  "python3 tools/tests/test_harmony_release_postverify.py",
  "python3 tools/tests/test_harmony_app_store_builder.py",
  "python3 tools/tests/test_harmony_release_artifact.py",
  "python3 tools/tests/test_harmony_release_manifest.py",
  "python3 tools/tests/test_harmony_device_debug_builder.py",
  "python3 tools/tests/test_harmony_device_debug_security.py",
  "python3 tools/tests/test_harmony_device_debug_install.py",
  "python3 tools/tests/test_mac_release_manifest.py",
  "python3 tools/tests/test_ipados_release_identity.py",
  "zsh tools/tests/check-ipados-app-store-fixture.sh"
]
mobile_observer_test_commands = [
  "python3 tools/tests/test_android_core_abi_observer_contract.py",
  "python3 tools/tests/test_android_core_abi_apk.py",
  "python3 tools/tests/test_android_core_abi_collector.py",
  "python3 tools/tests/test_harmony_core_abi_member.py",
  "python3 tools/tests/test_harmony_core_abi_collector.py"
]
gate_runner_test_commands = [
  "python3 tools/tests/test_gate_runner.py",
  "python3 tools/tests/test_gate_runner_source_guard.py",
  "python3 tools/tests/test_gate_runner_scope_evidence.py",
  "python3 tools/tests/test_gate_independent_review.py",
  "python3 tools/tests/test_gate_runner_receipt_forgery.py",
  "python3 tools/tests/test_gate_runner_signed_evidence.py",
  "python3 tools/tests/test_signed_reinspection.py",
  "python3 tools/tests/test_verify_mac_release_artifact.py"
]
submission_test_commands = [
  "python3 tools/tests/test_privacy_support_pack.py",
  "python3 tools/check-privacy-support-pack.py release/submission/mac-harmony/privacy-support/template",
  "python3 tools/tests/test_mac_harmony_companion_submission.py",
  "python3 tools/check-mac-harmony-companion-submission.py --pack release/submission/mac-harmony/mac-companion/template-v1.json",
  "python3 tools/tests/test_harmony_listing_submission.py",
  "python3 tools/check-harmony-listing-submission.py --pack release/submission/mac-harmony/harmony/template-v1.json"
]
(release_test_commands + mobile_observer_test_commands + gate_runner_test_commands + submission_test_commands).each do |command|
  exact_lines = workflow_lines.count { |line| line.strip == command }
  require_gate(exact_lines == 1,
               "CI must contain exactly one exact #{command}, found #{exact_lines}")
end
[
  "cargo +1.97.1 fmt --manifest-path core/Cargo.toml -- --check",
  "cargo +1.97.1 clippy --locked --manifest-path core/Cargo.toml --all-targets --all-features -- -D warnings",
  "cargo +1.97.1 test --locked --manifest-path core/Cargo.toml --all-features",
  "zsh tools/check-core-layout.sh",
  "zsh tools/check-core-abi.sh",
  "zsh tools/check-core-abi-product-behavior.sh",
  "bash tools/tests/check-core-archive-architecture-fixture.sh",
  *gate_runner_test_commands,
  "python3 tools/tests/test_core_ffi_receipt.py",
  "bash tools/tests/check-reproducible-toolchains-fixture.sh",
  "tools/gates/run list",
  "ruby tools/tests/check-ci-workflow-fixture.rb",
  "python3 tools/tests/test_release_manifest.py",
  "python3 tools/tests/test_release_manifest_v2.py",
  "python3 tools/tests/test_release_source_provenance.py",
  *release_test_commands,
  *mobile_observer_test_commands,
  *submission_test_commands,
  "python3 tools/tests/test_device_evidence_validator.py",
  "python3 tools/tests/test_android_device_evidence_v2.py",
  "python3 tools/tests/test_storefront_evidence.py",
  "python3 tools/tests/test_storefront_evidence_identity.py",
  "python3 tools/tests/test_standard_storefront_claims.py",
  "bash tools/tests/check-device-gate-android-fixture.sh",
  "bash tools/tests/check-device-gate-harmony-fixture.sh"
].each do |command|
  require_gate(core_runs.include?(command), "core-contracts omits #{command}")
end

conformance_runs = job_runs(jobs["conformance-and-tests"])
conformance_checkout = Array(jobs["conformance-and-tests"]["steps"]).find do |step|
  step["uses"] == "actions/checkout@#{action_pins.fetch("actions/checkout")}"
end
require_gate(!conformance_checkout.nil? &&
             conformance_checkout.fetch("with", {})["fetch-depth"] == 2,
             "formal PR/push checkout must retain the exact first parent for git diff --check")
[
  "tools/gates/run formal",
  '--acceptance-target integration',
  "tools/gates/run verify",
  "--expected-target integration",
  'actions/upload-artifact@ea165f8d65b6e75b540449e92b4886f43607fa02'
].each do |contract|
  source = contract.start_with?("actions/") ? workflow_lines.join("\n") : conformance_runs
  require_gate(source.include?(contract), "CI omits authoritative gate receipt contract: #{contract}")
end
authoritative_receipt = Array(jobs["conformance-and-tests"]["steps"]).find do |step|
  step["name"] == "Authoritative integration receipt"
end
require_gate(!authoritative_receipt.nil?, "authoritative integration receipt step is missing")
require_gate(authoritative_receipt["if"] == "always()",
             "authoritative integration receipt must run after any prior failure")
receipt_run = authoritative_receipt["run"].to_s
require_gate(!receipt_run.include?('test -x "$KOTLINC"') &&
             !receipt_run.include?('test -f "$SC_ANDROID_HOST_JSON_JAR"'),
             "authoritative receipt must not preflight-exit before recording missing tools")
require_gate(receipt_run.include?("command -v kotlinc 2>/dev/null || true") &&
             receipt_run.include?("-print -quit 2>/dev/null || true"),
             "authoritative receipt dependency discovery must remain non-fatal")
require_gate(conformance_runs.scan("rustup toolchain install 1.97.1 --profile minimal").length == 1,
             "conformance job must explicitly install the pinned Rust toolchain once")

%w[
  tools/android_release_manifest.py
  tools/android_release_artifact.py
  tools/android_release_features.py
  tools/release_pair_binding.py
  tools/tests/test_android_release_manifest.py
  tools/tests/test_android_release_features.py
  tools/tests/test_release_pair_binding.py
].each do |retired|
  require_gate(!File.exist?(File.join(root, retired)),
               "retired Android Free/VIP release path restored: #{retired}")
end

mac = jobs["conformance-and-tests"]
require_gate(mac["runs-on"] == "macos-15", "conformance job must stay on macos-15")
mac_runs = job_runs(mac)
mac_core_commands = [
  'export SC_MAC_CORE_FFI_LIBRARY_PATH="$(tools/build-mac-core-ffi.sh --host)"',
  "tools/with-apple-toolchain.sh xcrun swift build --package-path mac",
  "tools/with-apple-toolchain.sh xcrun swift test --package-path mac",
  "zsh tools/check-ipados-canonical-runtime.sh"
]
mac_core_commands.each do |command|
  exact_lines = workflow_lines.count { |line| line.strip == command }
  require_gate(exact_lines == 1,
               "CI must contain exactly one exact #{command}, found #{exact_lines}")
end
require_gate(canonical_step?(mac, mac_core_commands),
             "Mac Core build/test commands must be one ordered contiguous step")
fixtures = {
  "moved" => {"steps" => []},
  "split" => {"steps" => [{"run" => mac_core_commands[0]}, {"run" => mac_core_commands.drop(1).join("\n")}]},
  "reordered" => {"steps" => [{"run" => mac_core_commands.values_at(1, 0, 2).join("\n")}]},
  "inactive" => {"steps" => [{"if" => false, "run" => mac_core_commands.join("\n")}]},
  "wrapped" => {"steps" => [{"run" => (["if false; then"] + mac_core_commands + ["fi"]).join("\n")}]},
  "job_continue" => {"continue-on-error" => true, "steps" => [{"run" => mac_core_commands.join("\n")}]},
  "job_strategy" => {"strategy" => {"matrix" => {"repeat" => [1, 2]}}, "steps" => [{"run" => mac_core_commands.join("\n")}]},
  "job_env" => {"env" => {"SC_MAC_GUI_COMPOSITION" => "free"}, "steps" => [{"run" => mac_core_commands.join("\n")}]},
  "step_env" => {"steps" => [{"env" => {"SC_MAC_GUI_COMPOSITION" => "free"}, "run" => mac_core_commands.join("\n")}]},
  "suffixed_duplicate" => {"steps" => [{"run" => mac_core_commands.join("\n")},
      {"run" => "tools/with-apple-toolchain.sh xcrun swift test --package-path mac --filter Foo"}]},
  "equals_path" => {"steps" => [{"run" => mac_core_commands.join("\n")}, {"run" => "swift test --package-path=mac"}]},
  "cd_mac" => {"steps" => [{"run" => mac_core_commands.join("\n")}, {"run" => "cd mac && swift test"}]}
}
fixtures.each { |name, fixture| require_gate(!canonical_step?(fixture, mac_core_commands),
                                              "Mac Core #{name} fixture was accepted") }
require_gate(!mac_runs.include?("bash mac/test-core-active.sh") &&
             !mac_runs.include?("SC_MAC_RUST_WIRE_ACTIVE") &&
             !mac_runs.include?("test-core-shadow.sh"),
             "Mac CI retains a second or opt-in Rust Core graph")
observer_runtime = "bash tools/tests/check-android-core-abi-observer-runtime.sh"
observer_runtime_lines = workflow_lines.count { |line| line.strip == observer_runtime }
require_gate(observer_runtime_lines == 1,
             "CI must contain the Android observer host runtime exactly once, found #{observer_runtime_lines}")
require_gate(mac_runs.include?(observer_runtime),
             "Android observer host runtime gate is missing from the macOS job")
require_gate(mac_runs.include?("zsh tools/tests/check-harmony-product-compositions-fixture.sh"),
             "Harmony standard artifact fixture is missing")
require_gate(mac_runs.include?("bash tools/tests/check-mac-product-compositions-fixture.sh"),
             "Mac Standard composition negative fixture is missing")
require_gate(mac_runs.include?("bash tools/check-mac-optical-watermark.sh"),
             "Mac pre-encode optical watermark gate is missing")
require_gate(mac_runs.include?("bash tools/check-harmony-core-bridge.sh"),
             "Harmony active Rust Core host bridge gate is missing")
require_gate(mac_runs.include?("bash tools/check-android-wire-active.sh"),
             "Android active JNI parity gate is missing")
require_gate(mac_runs.include?("bash tools/check-android-auth-active.sh"),
             "Android active auth JNI parity gate is missing")
require_gate(mac_runs.include?("bash tools/check-android-admission-active.sh"),
             "Android active admission JNI parity gate is missing")
require_gate(mac_runs.include?("bash tools/check-android-session-active.sh"),
             "Android active session JNI trace gate is missing")
require_gate(mac_runs.include?("bash tools/check-android-capability-active.sh"),
             "Android active capability JNI trace gate is missing")
require_gate(mac_runs.include?("bash tools/check-android-intent-v2-active.sh"),
             "Android capability intent v2 active gate is missing")
require_gate(mac_runs.include?("bash tools/check-android-receiver-presentation-active.sh"),
             "Android receiver presentation active gate is missing")
require_gate(mac_runs.include?("bash tools/check-android-standard-source-session-active.sh"),
             "Android Standard source session active gate is missing")
require_gate(mac_runs.include?("bash tools/check-android-recovery-native-boundary.sh"),
             "Android Standard recovery native boundary gate is missing")
require_gate(mac_runs.include?("bash tools/check-android-ui-status.sh"),
             "Android typed receiver UI status gate is missing")
require_gate(mac_runs.include?(":app:assembleStandardDebug"),
             "Android Standard Rust-active product build is missing")
%w[assembleFree assembleVip app-free-debug.apk app-vip-debug.apk].each do |retired|
  require_gate(!mac_runs.include?(retired), "Android CI retains retired tier build #{retired}")
end
require_gate(mac_runs.include?("zsh tools/check-android-product-compositions.sh"),
             "Android product native-symbol gate is missing")
require_gate(mac_runs.include?("bash android/tools/tests/check-release-signing-boundaries.sh"),
             "Android release-signing fail-closed boundary gate is missing")
require_gate(mac_runs.include?('ANDROID_BUILD_TOOLS="$ANDROID_HOME/build-tools/35.0.0"'),
             "Android product gate does not pin build-tools 35.0.0")
require_gate(mac_runs.include?(
               "./android/gradlew --no-daemon --dependency-verification strict -p android"),
             "Android CI does not use the checked-in Gradle wrapper")
require_gate(!mac_runs.match?(/(^|\s)gradle\s+--no-daemon/),
             "Android CI retains a global Gradle entry point")
require_gate(mac_runs.include?('SC_ANDROID_AAPT2="$ANDROID_BUILD_TOOLS/aapt2"'),
             "Android final manifest gate has no explicit aapt2")
require_gate(mac_runs.include?('SC_ANDROID_DEXDUMP="$ANDROID_BUILD_TOOLS/dexdump"'),
             "Android final DEX gate has no explicit dexdump")

local_gate = Array(mac["steps"]).find do |step|
  step["name"] == "Declare required SDK local gates (not executed in GitHub CI)"
end
require_gate(!local_gate.nil?, "SDK local-only gate declaration is missing")
local_gate_run = local_gate["run"].to_s
require_gate(local_gate_run.include?("tools/gate-platform-products.sh --full --list"),
             "Harmony declaration does not validate the local gate inventory")
require_gate(local_gate_run.include?("harmony-hap"),
             "Harmony declaration does not identify harmony-hap")
require_gate(local_gate_run.include?("ipados-adapter"),
             "iPadOS declaration does not identify ipados-adapter")
require_gate(local_gate_run.include?("real Standard HAP"),
             "Harmony declaration does not require the one standard artifact")
require_gate(local_gate_run.include?("iPadOS 27 adapter"),
             "iPadOS declaration does not require the current SDK adapter gate")

windows = jobs["windows-receiver"]
require_gate(windows["runs-on"] == "windows-2022", "Windows job must stay on windows-2022")
windows_runs = job_runs(windows)
require_gate(windows_runs.include?('cmake -S windows -B build/windows -G "Visual Studio 17 2022" -A x64'),
             "Windows CI generator differs from the VS17 toolchain contract")
require_gate(!windows_runs.include?("SUPERCONNECT_REQUIRE_RUST_CORE"),
             "Windows CI retains the redundant Rust requirement option")
require_gate(!windows_runs.include?("windows-cpp-fallback") &&
             !windows_runs.include?("SUPERCONNECT_ENABLE_RUST_CORE=OFF"),
             "Windows CI retains a Rust-off compatibility graph")
require_gate(windows_runs.include?("windows/tests/sign_ci_artifacts.ps1"),
             "Windows CI does not sign the physical Standard product")
require_gate(windows_runs.include?("windows/tests/check_core_abi_observer_products.ps1"),
             "Windows CI does not execute the product Core ABI observer")
require_gate(windows_runs.include?("tools/core_abi_behavior_evidence.py"),
             "Windows product Core ABI observer is not checked by the Python/vector oracle")
require_gate(windows_runs.include?("--superconnect-core-abi-observe-v1") ||
             File.read(File.join(root, "windows", "tests",
                                 "check_core_abi_observer_products.ps1")).include?(
                                   "--superconnect-core-abi-observe-v1"),
             "Windows product Core ABI hidden command is not frozen")
require_gate(windows_runs.include?("windows/tests/check_product_artifacts.ps1"),
             "Windows signed Standard artifact contract is missing")
require_gate(windows_runs.include?("windows/tests/build_store_msix_fixture.ps1"),
             "Windows CI does not build and verify the Standard MSIX")
require_gate(windows_runs.include?("Superconnect.Standard.CI.msix"),
             "Windows CI does not retain one explicit Standard MSIX output")
require_gate(windows_runs.include?("ExpectedSignerThumbprint"),
             "Windows release gate does not pin the Authenticode signer")
require_gate(windows_runs.include?("build/windows/Release/superconnect.exe"),
             "Windows Standard executable identity is not gated")
require_gate(windows_runs.include?("build/windows/Release/superconnect.map"),
             "Windows Standard artifact gate does not consume its trusted-build link map")
%w[superconnect_free superconnect_vip FreeExe VipExe FreeMap VipMap].each do |retired|
  require_gate(!windows_runs.include?(retired), "Windows CI retains retired tier token #{retired}")
end
require_gate(windows_runs.include?("ctest --test-dir build/windows -C Release --output-on-failure"),
             "Windows portable CMake tests are missing")
windows_cmake = File.read(File.join(root, "windows", "CMakeLists.txt"))
artifact_test = windows_cmake[/add_test\(\s*NAME superconnect_windows_product_artifacts.*?\n\s*\)/m]
require_gate(artifact_test&.include?("-StandardExe") && artifact_test.include?("-StandardMap"),
             "Windows Standard artifact test does not consume the final EXE and link map")
require_gate(!artifact_test.include?("RemovedCodeEvidenceOnly"),
             "Windows production artifact test can bypass full inspection")
require_gate(windows_cmake.include?("superconnect_windows_removed_code_link_map_fixture"),
             "Windows removed-code map negative fixture is not registered")

ci_execution_runs = jobs.values.flat_map do |job|
  Array(job["steps"]).reject { |step| step.equal?(local_gate) }.map { |step| step["run"] }.compact
end.join("\n")
core_behavior_gate = "zsh tools/check-core-abi-product-behavior.sh"
core_behavior_lines = workflow_lines.count { |line| line.strip == core_behavior_gate }
require_gate(core_behavior_lines == 1,
             "CI must contain the shared Core ABI behavior gate exactly once, found #{core_behavior_lines}")
core_behavior_script = File.read(File.join(root, "tools", "check-core-abi-product-behavior.sh"))
mobile_common_tests = %w[
  tools.tests.test_mobile_core_abi_evidence_io
  tools.tests.test_mobile_core_abi_product_behavior
]
mobile_common_tests.each do |test|
  require_gate(core_behavior_script.scan(test).length == 1,
               "shared Core ABI behavior gate must run #{test} exactly once")
end
require_gate(!ci_execution_runs.include?("test_mobile_core_abi_evidence_io"),
             "CI must reach shared mobile evidence I/O only through its common gate")
require_gate(!ci_execution_runs.include?("collect-android-core-abi-v1.py"),
             "GitHub CI must not run the Android device collector")
require_gate(!ci_execution_runs.include?("collect-harmony-core-abi-member-v1.py"),
             "GitHub CI must not run the Harmony device collector")
require_gate(!ci_execution_runs.include?("assembleHap"),
             "DevEco assembleHap must remain a required local gate, not a GitHub CI claim")

allowed_actions = action_pins.map { |name, digest| "#{name}@#{digest}" }
used_actions = jobs.values.flat_map do |job|
  Array(job["steps"]).map { |step| step["uses"] }.compact
end.uniq
unpinned_actions = used_actions.reject { |action| action.match?(/@[0-9a-f]{40}\z/) }
require_gate(unpinned_actions.empty?,
             "actions must use immutable full commit SHA: #{unpinned_actions.join(", ")}")
unknown_actions = used_actions - allowed_actions
require_gate(unknown_actions.empty?, "unknown actions added: #{unknown_actions.join(", ")}")

puts "PASS: CI workflow triggers and portable product gates"
