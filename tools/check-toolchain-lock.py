#!/usr/bin/env python3
"""Fail closed when active build declarations drift from TOOLCHAINS.lock.json."""

from __future__ import annotations

import hashlib
import json
import os
import re
import stat
import sys
import xml.etree.ElementTree as ET
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
LOCK_PATH = ROOT / "release" / "TOOLCHAINS.lock.json"


def fail(message: str) -> None:
    print(f"toolchain_lock: {message}", file=sys.stderr)
    raise SystemExit(1)


def read(path: str) -> str:
    candidate = ROOT / path
    if not candidate.is_file() or candidate.is_symlink():
        fail(f"missing-or-unsafe:{path}")
    return candidate.read_text(encoding="utf-8")


def require(condition: bool, message: str) -> None:
    if not condition:
        fail(message)


def file_sha256(path: str) -> str:
    return hashlib.sha256((ROOT / path).read_bytes()).hexdigest()


def file_mode(path: str) -> int:
    return stat.S_IMODE(os.stat(ROOT / path, follow_symlinks=False).st_mode)


def validate_product_workflow(workflow: str, action_pins: dict[str, str]) -> None:
    """Check the deliberately narrow public build recipe, independently of release acceptance."""
    active = "\n".join(line for line in workflow.splitlines() if not line.lstrip().startswith("#"))
    permissions = re.search(r"^permissions:\n((?:[ \t]+[^\n]*\n|\n)*)", active, re.MULTILINE)
    require(permissions is not None and permissions.group(1).strip() == "contents: read",
            "product-ci-read-only-permissions-required")
    require(not re.search(r"^[ \t]+permissions:", active, re.MULTILINE),
            "product-ci-job-permissions-override")
    require(not re.search(r"\b(?:write-all|pull_request_target|self-hosted|secrets)\b|continue-on-error:", active),
            "product-ci-privileged-or-ignored-failure-path")
    require(not re.search(r"^\s+(?:contents|actions|id-token|packages|deployments):\s*write\b", active, re.MULTILINE),
            "product-ci-write-permission-forbidden")
    runners = re.findall(r"^[ \t]+runs-on:[ \t]*(.+)$", active, re.MULTILINE)
    require(runners == ["ubuntu-24.04", "windows-2022", "${{ matrix.runner }}", "ubuntu-24.04"] and
            re.findall(r"^[ \t]+runner:[ \t]*(.+)$", active, re.MULTILINE) == ["[macos-15, macos-15-intel]"],
            "product-ci-runner-allowlist")
    triggers = re.search(r"^on:\n(.*?)(?=^[A-Za-z][A-Za-z-]*:|\Z)", active, re.MULTILINE | re.DOTALL)
    require(triggers is not None and
            re.findall(r"^  ([A-Za-z_]+):", triggers.group(1), re.MULTILINE) == ["push", "pull_request", "workflow_dispatch"],
            "product-ci-trigger-allowlist")
    require(re.search(r"^on:\n  push:\n    branches: \[main, 'codex/product-\*'\]\n"
                      r"  pull_request:\n    branches: \[main\]\n  workflow_dispatch:\s*\n", active, re.MULTILINE) is not None,
            "product-ci-event-scope")
    used_actions = re.findall(r"^\s*-?\s*uses:\s*([^\s#]+)", active, re.MULTILINE)
    require(bool(used_actions), "product-ci-actions-missing")
    for action in used_actions:
        require(re.fullmatch(r"[^@]+@[0-9a-f]{40}", action) is not None,
                f"product-ci-action-not-pinned:{action}")
        name, digest = action.rsplit("@", 1)
        require(action_pins.get(name) == digest, f"product-ci-action-lock-drift:{name}")
    checkouts = sum(action.startswith("actions/checkout@") for action in used_actions)
    require(checkouts == 4 and active.count("persist-credentials: false") == checkouts,
            "product-ci-checkout-credentials")
    require("-latest" not in active and "install stable" not in active,
            "product-ci-moving-toolchain")
    require(active.count("timeout-minutes:") == 4, "product-ci-job-timeouts")
    for command in (
        "cargo test --locked --manifest-path core/Cargo.toml --all-features",
        "cargo test --locked --manifest-path transport/Cargo.toml --all-features",
        "bash transport/tests/abi-smoke.sh",
        "cargo test --locked --manifest-path linux/Cargo.toml --no-default-features --lib",
        "ctest --test-dir build/windows -C Release --output-on-failure --timeout 240",
        "bash mac/test-core-active.sh",
        "--dependency-verification strict",
        ":app:testStandardDebugUnitTest",
        ":app:assembleStandardDebug",
    ):
        require(command in active, f"product-ci-missing-consumer:{command}")


def discover_entrypoints() -> set[str]:
    """Discover convention-bound build/release entrypoints instead of trusting a hand list."""
    paths = {
        ".github/workflows/ci.yml",
        ".github/workflows/product-ci.yml",
        "tools/gates/gate_local_environment.py",
        "tools/core_ffi_receipt.py",
        "tools/build-harmony-release.py",
        "tools/windows_release_receipt.py",
        "windows/CMakeLists.txt",
    }
    for platform in ("android", "harmony", "ipados", "mac", "windows"):
        for candidate in (ROOT / platform).glob("build*"):
            if (candidate.is_file() and not candidate.is_symlink() and
                    candidate.suffix in {".sh", ".ps1"}):
                paths.add(candidate.relative_to(ROOT).as_posix())
    for pattern in ("build*.sh", "package*.sh", "gate*.sh"):
        for candidate in (ROOT / "tools").glob(pattern):
            if candidate.is_file() and not candidate.is_symlink():
                paths.add(candidate.relative_to(ROOT).as_posix())
    for candidate in (ROOT / "tools" / "gates").iterdir():
        if (candidate.is_file() and not candidate.is_symlink() and
                (candidate.name.startswith("run") or candidate.name == "runner.py")):
            paths.add(candidate.relative_to(ROOT).as_posix())
    return paths


def main() -> None:
    try:
        lock = json.loads(read("release/TOOLCHAINS.lock.json"))
    except (json.JSONDecodeError, UnicodeDecodeError) as error:
        fail(f"invalid-json:{error}")
    require(set(lock) == {"schemaVersion", "authority", "aggregate", "components", "entrypoints"},
            "top-level-fields")
    require(lock["schemaVersion"] == 1, "schema-version")
    require(lock["authority"] == "release/TOOLCHAINS.lock.json", "authority")
    require(lock["aggregate"].get("reproducibility") == "PARTIAL", "aggregate-reproducibility")
    require(lock["aggregate"].get("releaseGateStatus") == "NOT_EXECUTED", "aggregate-gate")

    components = lock["components"]
    required = {
        "rust", "ripgrep", "jdk", "gradle", "androidSdk", "androidNdk", "androidCmake",
        "androidStudioManualBuilder", "kotlinCli", "xcode", "deveco", "msvc", "githubActions",
        "githubRunnerImages",
        "harmonyHdcMacX8664",
    }
    require(set(components) == required, "component-set")
    for name in ("androidStudioManualBuilder", "kotlinCli", "xcode", "deveco", "msvc"):
        component = components[name]
        require(component.get("status") == "EXTERNAL", f"{name}-must-be-external")
        require(component.get("version") is None, f"{name}-must-not-fake-version-pin")
        require(component.get("releaseGateStatus") == "NOT_EXECUTED",
                f"{name}-must-be-not-executed")
    github_actions = components["githubActions"]
    require(github_actions.get("status") == "PINNED" and
            github_actions.get("execution") == "PUBLIC_BUILD_TEST_ONLY" and
            github_actions.get("authority") == ".github/workflows/product-ci.yml",
            "github-actions-public-build-policy")
    runner_images = components["githubRunnerImages"]
    require(runner_images.get("status") == "EXTERNAL" and
            runner_images.get("execution") == "BUILD_TEST_ONLY" and
            runner_images.get("releaseGateStatus") == "NOT_EXECUTED",
            "github-runner-images-must-not-claim-release-acceptance")

    rust = components["rust"]
    require(rust.get("status") == "PINNED" and rust.get("version") == "1.97.1",
            "rust-pin")
    require(rust.get("requiredComponents") ==
            ["rustfmt", "clippy", "llvm-tools-preview"],
            "rust-component-pin")
    require(rust.get("llvmToolsVersion") == "22.1.6-rust-1.97.1-stable",
            "rust-llvm-tools-version-pin")
    toolchain = read("rust-toolchain.toml")
    require(re.search(r'^channel = "1\.97\.1"$', toolchain, re.MULTILINE) is not None,
            "rust-toolchain-toml-drift")
    require(re.search(
        r'^components = \["rustfmt", "clippy", "llvm-tools-preview"\]$',
        toolchain, re.MULTILINE) is not None,
        "rust-toolchain-components-drift")

    ripgrep = components["ripgrep"]
    require(ripgrep == {
        "status": "PINNED",
        "version": "14.1.1",
        "releaseBaseUrl": "https://github.com/BurntSushi/ripgrep/releases/download/14.1.1",
        "assets": {
            "aarch64-apple-darwin": {
                "name": "ripgrep-14.1.1-aarch64-apple-darwin.tar.gz",
                "archiveSha256": "24ad76777745fbff131c8fbc466742b011f925bfa4fffa2ded6def23b5b937be",
                "binarySha256": "0e0cb83f5195f1f51bb8feef1fff5b0b171e82bd1db6bd35deee701a3e7102f8",
            },
            "x86_64-apple-darwin": {
                "name": "ripgrep-14.1.1-x86_64-apple-darwin.tar.gz",
                "archiveSha256": "fc87e78f7cb3fea12d69072e7ef3b21509754717b746368fd40d88963630e2b3",
                "binarySha256": "923dcc25cab57d33f4e7dd0476d4b74a554401a38817e246a8d6101dcd51c50f",
            },
        },
        "authority": "release/TOOLCHAINS.lock.json",
        "installer": "tools/install-pinned-ripgrep.sh",
    }, "ripgrep-pin")
    ripgrep_installer = read("tools/install-pinned-ripgrep.sh")
    for token in ("pinned_ripgrep_archive_sha256_mismatch",
                  "pinned_ripgrep_binary_sha256_mismatch", "releaseBaseUrl"):
        require(token in ripgrep_installer, f"ripgrep-installer-contract:{token}")

    gradle = components["gradle"]
    properties = read("android/gradle/wrapper/gradle-wrapper.properties")
    expected_distribution = gradle["distributionUrl"].replace(":", r"\:", 1)
    require(f"distributionUrl={expected_distribution}" in properties, "gradle-url-drift")
    require(f"distributionSha256Sum={gradle['distributionSha256']}" in properties,
            "gradle-distribution-hash-drift")
    require(file_sha256("android/gradle/wrapper/gradle-wrapper.jar") ==
            gradle["wrapperJarSha256"], "gradle-wrapper-jar-drift")
    verification = gradle["dependencyVerification"]
    require(verification.get("status") == "BOOTSTRAPPED_REVIEW_REQUIRED",
            "gradle-verification-bootstrap-status")
    require(verification.get("releaseGateStatus") == "NOT_EXECUTED",
            "gradle-verification-review-status")
    verification_path = verification.get("path")
    require(verification_path == "android/gradle/verification-metadata.xml",
            "gradle-verification-path")
    require(file_sha256(verification_path) == verification.get("sha256"),
            "gradle-verification-metadata-drift")
    try:
        verification_root = ET.parse(ROOT / verification_path).getroot()
    except ET.ParseError as error:
        fail(f"gradle-verification-invalid-xml:{error}")
    namespace = {"v": "https://schema.gradle.org/dependency-verification"}
    sha256_nodes = verification_root.findall(".//v:sha256", namespace)
    require(len(sha256_nodes) >= 400, "gradle-verification-graph-incomplete")
    for algorithm in ("sha1", "sha512", "md5", "pgp"):
        require(not verification_root.findall(f".//v:{algorithm}", namespace),
                f"gradle-verification-unexpected-algorithm:{algorithm}")
    verify_metadata = verification_root.find("v:configuration/v:verify-metadata", namespace)
    require(verify_metadata is not None and verify_metadata.text == "true",
            "gradle-metadata-verification-disabled")
    expected_modes = {
        "android/gradlew": 0o755,
        "android/gradlew.bat": 0o644,
        "android/gradle/wrapper/gradle-wrapper.jar": 0o644,
        "android/gradle/wrapper/gradle-wrapper.properties": 0o644,
    }
    for path, mode in expected_modes.items():
        require(file_mode(path) == mode, f"mode-drift:{path}:{file_mode(path):o}")
    attributes = read(".gitattributes")
    require("*.jar binary" in attributes, "gradle-wrapper-jar-must-be-binary")
    require("*.bat text eol=crlf" in attributes, "gradlew-bat-must-be-crlf")
    gradlew_bat = (ROOT / "android/gradlew.bat").read_bytes()
    require(b"\n" in gradlew_bat and gradlew_bat.count(b"\n") == gradlew_bat.count(b"\r\n"),
            "gradlew-bat-line-endings")

    workflow = read(".github/workflows/ci.yml")
    require(re.search(r"^on: \[\]$", workflow, re.MULTILINE) is not None,
            "github-actions-must-have-zero-triggers")
    for trigger in ("push", "pull_request", "workflow_dispatch", "schedule"):
        require(re.search(rf"^\s{{2}}{trigger}:\s*", workflow, re.MULTILINE) is None,
                f"github-actions-trigger-forbidden:{trigger}")
    action_pins = components["githubActions"]["actions"]
    used_actions = re.findall(r"^\s*-?\s*uses:\s*([^\s#]+)", workflow, re.MULTILINE)
    require(used_actions, "github-actions-missing")
    for action in used_actions:
        if action.startswith("./"):
            continue
        require(re.fullmatch(r"[^@]+@[0-9a-f]{40}", action) is not None,
                f"github-action-not-commit-pinned:{action}")
        name, digest = action.rsplit("@", 1)
        require(action_pins.get(name) == digest, f"github-action-lock-drift:{name}")
    require(set(action_pins) == {action.rsplit("@", 1)[0] for action in used_actions},
            "github-action-set-drift")
    product_workflow = read(".github/workflows/product-ci.yml")
    validate_product_workflow(product_workflow, action_pins)
    require(runner_images.get("labels") == ["macos-15", "macos-15-intel", "ubuntu-24.04", "windows-2022"],
            "github-runner-labels-drift")
    require("-latest" not in workflow, "github-runner-latest-label-forbidden")
    for label in runner_images["labels"]:
        require(label in workflow + product_workflow, f"github-runner-label-missing:{label}")
    require(workflow.count('test -n "${ImageOS:-}" && test -n "${ImageVersion:-}"') == 4,
            "github-runner-image-receipt-count")
    require(workflow.count("runner_image os=%s version=%s") == 8,
            "github-runner-image-receipt-log-count")
    apple_wrapper = read("tools/with-apple-toolchain.sh")
    require(
        apple_wrapper.index('export DEVELOPER_DIR="$developer_dir"')
        < apple_wrapper.index("unset SDKROOT")
        < apple_wrapper.index('exec "$@"'),
        "apple-wrapper-must-clear-inherited-sdkroot",
    )
    require("./android/gradlew --no-daemon --dependency-verification strict -p android" in workflow,
            "ci-must-use-strict-checked-in-gradle-wrapper")
    require(workflow.count('tools/install-pinned-ripgrep.sh "$RG_ROOT"') == 2 and
            workflow.count('printf \'%s\\n\' "$RG_ROOT" >> "$GITHUB_PATH"') == 2 and
            "brew install ripgrep" not in workflow,
            "ci-pinned-ripgrep-provisioning")
    require(workflow.count("rustup toolchain install 1.97.1 --profile minimal") == 4,
            "ci-must-install-pinned-rust-before-use")
    require(sum(
        "rustup toolchain install 1.97.1 --profile minimal" in line
        and "llvm-tools-preview" in line
        for line in workflow.splitlines()
    ) == 4, "ci-must-install-pinned-rust-llvm-tools")
    require(re.search(r"- name: Authoritative integration receipt\n\s+if: always\(\)", workflow)
            is not None, "ci-authoritative-receipt-must-run-after-prior-failure")
    require('cmake -S windows -B build/windows -G "Visual Studio 17 2022" -A x64' in workflow,
            "windows-generator-must-match-msvc-lock")
    require("cargo +1.97.1 clippy --locked" in workflow and
            "cargo +1.97.1 test --locked" in workflow,
            "ci-cargo-lockfile-enforcement-missing")

    gate_manifest = json.loads(read("qa/gates/release-v1.json"))
    for gate in gate_manifest.get("gates", []):
        argv = gate.get("argv", [])
        if len(argv) >= 3 and argv[1:3] in (["cargo", "test"], ["cargo", "clippy"]):
            require("--locked" in argv, f"gate-cargo-lockfile-enforcement:{gate.get('id')}")
    build_core = read("tools/build-core-ffi.sh")
    require(re.search(r"build\s+--locked\s+--manifest-path", build_core) is not None,
            "core-ffi-build-must-use-locked-dependencies")
    receipt_tools = "\n".join(read(path) for path in (
        "tools/core_ffi_receipt.py",
        "tools/core_ffi_receipt_common.py",
        "tools/core_ffi_manifest_validator.py",
        "tools/core_ffi_archive_validator.py",
    ))
    require("SC_CORE_NM_BIN" not in receipt_tools and
            'LLVM_TOOLS_VERSION = "22.1.6-rust-1.97.1-stable"' in receipt_tools and
            '"lib/rustlib"' in receipt_tools and
            '"llvm-nm.exe" if platform_name == "nt" else "llvm-nm"' in receipt_tools and
            "windows_git_bash_candidates" in receipt_tools and "GNU bash" in receipt_tools,
            "core-receipt-must-use-pinned-rust-llvm-nm")
    build_input_tool = read("tools/core_ffi_build_inputs.py")
    require("hash-object" in build_input_tool and "check-attr" in build_input_tool and
            "source-index-hidden-paths" in build_input_tool,
            "core-build-input-content-identity-missing")
    require("git -C \"$ROOT\" archive --format=tar HEAD" in build_core and
            "SC_CORE_FFI_BUILD_INPUT_SHA256" in build_core and
            "core_ffi_ambient_build_control_forbidden" in build_core,
            "core-builder-clean-snapshot-binding-missing")
    ipad_core_builder = read("ipados/build-core-archives.sh")
    harmony_packager = read("tools/package-release-app.sh")
    for path, content in (("ipados/build-core-archives.sh", ipad_core_builder),
                          ("tools/package-release-app.sh", harmony_packager)):
        require("export SC_CORE_CARGO_BIN" not in content and
                'SC_CORE_CARGO_BIN="$' not in content,
                f"formal-core-tool-override-forbidden:{path}")
    manual_builder = read("android/build-apk.sh")
    require("android_manual_release_retired" in manual_builder,
            "android-manual-release-path-still-active")
    ipad_builder = read("ipados/build-app-store.sh")
    require("SC_IPADOS_CORE_RECEIPT" in ipad_builder and
            "core_ffi_receipt.py" in ipad_builder and "--require-clean" in ipad_builder,
            "ipados-core-archive-provenance-missing")

    android_expectations = {
        "android/app/build.gradle.kts": (
            "compileSdk = 35", "targetSdk = 35", 'ndkVersion = "27.2.12479018"'),
        "android/core-wire/build.gradle.kts": (
            'ndkVersion = "27.2.12479018"', 'version = "3.22.1"'),
        ".github/workflows/ci.yml": (
            '"platforms;android-35"', '"build-tools;35.0.0"',
            '"ndk;27.2.12479018"', '"cmake;3.22.1"'),
        "android/build-apk.sh": (
            'build-tools/35.0.0', 'platforms/android-35/android.jar',
            'ndk/27.2.12479018', 'cmake/3.22.1/bin/cmake',
            '--dependency-verification strict', ':app:assembleStandardDebug'),
    }
    for path, needles in android_expectations.items():
        content = read(path)
        for needle in needles:
            require(needle in content, f"android-toolchain-drift:{path}:{needle}")

    hdc = components["harmonyHdcMacX8664"]
    hdc_source = read("tools/fetch-hdc-macos-x86_64.sh")
    require(f'ARCHIVE_SHA256="{hdc["archiveSha256"]}"' in hdc_source, "hdc-archive-drift")
    require(f'HDC_SHA256="{hdc["binarySha256"]}"' in hdc_source, "hdc-binary-drift")

    active_rust_sources = [
        *sorted((ROOT / "tools").glob("*.sh")),
        *sorted((ROOT / "ipados").glob("*.sh")),
        ROOT / "ipados" / "README.md",
        ROOT / "windows" / "CMakeLists.txt",
        ROOT / ".github" / "workflows" / "ci.yml",
        ROOT / ".github" / "workflows" / "product-ci.yml",
    ]
    moving_patterns = (
        re.compile(r"\+stable(?:\b|-)") ,
        re.compile(r"--toolchain(?:=|\s+)stable(?:\b|-)") ,
        re.compile(r"rustup\s+toolchain\s+install\s+stable\b"),
    )
    for path in active_rust_sources:
        content = path.read_text(encoding="utf-8")
        for pattern in moving_patterns:
            require(pattern.search(content) is None,
                    f"moving-rust-reference:{path.relative_to(ROOT)}:{pattern.pattern}")

    entrypoints = lock["entrypoints"]
    require(len(entrypoints) == len(set(entrypoints)), "duplicate-entrypoint")
    require(set(entrypoints) == discover_entrypoints(), "entrypoint-discovery-drift")
    for path in entrypoints:
        content = read(path)
        require("TOOLCHAINS.lock.json" in content or "rust-toolchain.toml" in content or
                "check-reproducible-toolchains-fixture.sh" in content,
                f"entrypoint-does-not-reference-authority:{path}")

    print("PASS: toolchain lock, wrapper bytes, action commits and active entrypoints")


if __name__ == "__main__":
    main()
