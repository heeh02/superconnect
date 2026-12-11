#!/usr/bin/env python3
"""Tests for deterministic, local-only gate toolchain discovery."""

from __future__ import annotations

import hashlib
import io
import os
import stat
import sys
import tempfile
import unittest
from contextlib import redirect_stderr
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
GATE_DIR = ROOT / "tools" / "gates"
if str(GATE_DIR) not in sys.path:
    sys.path.insert(0, str(GATE_DIR))

from gate_local_environment import (  # noqa: E402
    discover_local_environment,
    hydrate_local_environment,
)


class LocalGateEnvironmentTests(unittest.TestCase):
    def setUp(self) -> None:
        self.temporary = tempfile.TemporaryDirectory(prefix="sc-local-gate-env-")
        self.base = Path(self.temporary.name)
        self.repo = self.base / "repo"
        self.home = self.base / "home"
        self.applications = self.base / "Applications"
        self.repo.mkdir()
        self.home.mkdir()
        self.applications.mkdir()

    def tearDown(self) -> None:
        self.temporary.cleanup()

    @staticmethod
    def executable(path: Path) -> None:
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text("tool\n", encoding="utf-8")
        path.chmod(stat.S_IRUSR | stat.S_IWUSR | stat.S_IXUSR)

    def write_android_layout(self, *, json_bytes: bytes = b"verified-json") -> str:
        sdk = self.home / "Library" / "Android" / "sdk"
        for relative in (
            "platforms/android-35/android.jar",
            "build-tools/35.0.0/aapt2",
            "ndk/27.2.12479018/source.properties",
            "cmake/3.22.1/bin/cmake",
        ):
            candidate = sdk / relative
            candidate.parent.mkdir(parents=True, exist_ok=True)
            candidate.write_bytes(b"installed")

        studio = self.applications / "Android Studio.app" / "Contents"
        self.executable(studio / "jbr" / "Contents" / "Home" / "bin" / "java")
        self.executable(studio / "plugins" / "Kotlin" / "kotlinc" / "bin" / "kotlinc")

        deveco = self.applications / "DevEco-Studio.app" / "Contents"
        json_jar = deveco / "plugins" / "hvigor-support" / "lib" / "json-20240303.jar"
        json_jar.parent.mkdir(parents=True, exist_ok=True)
        json_jar.write_bytes(json_bytes)
        self.executable(deveco / "tools" / "hvigor" / "bin" / "hvigorw")
        (deveco / "jbr" / "Contents" / "Home").mkdir(parents=True)
        (deveco / "sdk").mkdir()

        digest = hashlib.sha256(json_bytes).hexdigest()
        metadata = self.repo / "android" / "gradle" / "verification-metadata.xml"
        metadata.parent.mkdir(parents=True)
        metadata.write_text(
            """<?xml version=\"1.0\" encoding=\"UTF-8\"?>
<verification-metadata xmlns=\"https://schema.gradle.org/dependency-verification\">
  <components>
    <component group=\"org.json\" name=\"json\" version=\"20240303\">
      <artifact name=\"json-20240303.jar\"><sha256 value=\"%s\"/></artifact>
    </component>
  </components>
</verification-metadata>
""" % digest,
            encoding="utf-8",
        )
        return digest

    def discover(self, environment: dict[str, str] | None = None) -> dict[str, str]:
        return discover_local_environment(
            self.repo,
            environment or {},
            platform_name="darwin",
            home=self.home,
            applications=self.applications,
        )

    def test_discovers_complete_android_and_deveco_toolchains(self) -> None:
        self.write_android_layout()

        discovered = self.discover()

        self.assertEqual(
            str(self.home / "Library" / "Android" / "sdk"),
            discovered["ANDROID_HOME"],
        )
        self.assertEqual(
            str(
                self.applications
                / "Android Studio.app"
                / "Contents"
                / "jbr"
                / "Contents"
                / "Home"
            ),
            discovered["JAVA_HOME"],
        )
        self.assertTrue(discovered["KOTLINC"].endswith("/kotlinc/bin/kotlinc"))
        self.assertTrue(discovered["SC_ANDROID_HOST_JSON_JAR"].endswith("json-20240303.jar"))
        self.assertEqual(
            str(self.applications / "DevEco-Studio.app" / "Contents"),
            discovered["SC_DEVECO_HOME"],
        )

    def test_preserves_every_explicit_environment_value(self) -> None:
        self.write_android_layout()
        explicit = {
            "ANDROID_HOME": "/explicit/sdk",
            "JAVA_HOME": "/explicit/java",
            "KOTLINC": "/explicit/kotlinc",
            "SC_ANDROID_HOST_JSON_JAR": "/explicit/json.jar",
            "SC_DEVECO_HOME": "/explicit/deveco",
        }

        self.assertEqual({}, self.discover(explicit))

    def test_hydration_mutates_only_missing_values_and_logs_no_paths(self) -> None:
        self.write_android_layout()
        environment = {"JAVA_HOME": "/explicit/java"}
        stderr = io.StringIO()

        with redirect_stderr(stderr):
            discovered = hydrate_local_environment(
                self.repo,
                environment,
                platform_name="darwin",
                home=self.home,
                applications=self.applications,
            )

        self.assertEqual("/explicit/java", environment["JAVA_HOME"])
        self.assertNotIn("JAVA_HOME", discovered)
        self.assertEqual(discovered["ANDROID_HOME"], environment["ANDROID_HOME"])
        self.assertIn("local-toolchain-discovery: ", stderr.getvalue())
        self.assertNotIn(str(self.base), stderr.getvalue())

    def test_refuses_json_jar_that_does_not_match_gradle_authority(self) -> None:
        self.write_android_layout(json_bytes=b"candidate")
        metadata = self.repo / "android" / "gradle" / "verification-metadata.xml"
        metadata.write_text(
            metadata.read_text(encoding="utf-8").replace(
                hashlib.sha256(b"candidate").hexdigest(),
                hashlib.sha256(b"authoritative").hexdigest(),
            ),
            encoding="utf-8",
        )

        discovered = self.discover()

        self.assertNotIn("SC_ANDROID_HOST_JSON_JAR", discovered)
        self.assertIn("ANDROID_HOME", discovered)

    def test_refuses_symlinked_executable(self) -> None:
        self.write_android_layout()
        kotlinc = (
            self.applications
            / "Android Studio.app"
            / "Contents"
            / "plugins"
            / "Kotlin"
            / "kotlinc"
            / "bin"
            / "kotlinc"
        )
        target = kotlinc.with_name("kotlinc-real")
        kotlinc.rename(target)
        kotlinc.symlink_to(target.name)

        self.assertNotIn("KOTLINC", self.discover())

    def test_non_darwin_host_does_not_guess_paths(self) -> None:
        self.write_android_layout()

        discovered = discover_local_environment(
            self.repo,
            {},
            platform_name="linux",
            home=self.home,
            applications=self.applications,
        )

        self.assertEqual({}, discovered)

    def test_discovery_implementation_has_no_network_or_process_launcher(self) -> None:
        source = (GATE_DIR / "gate_local_environment.py").read_text(encoding="utf-8")

        for forbidden in ("subprocess", "urllib", "requests", "socket", "workflow_dispatch"):
            self.assertNotIn(forbidden, source)


if __name__ == "__main__":
    unittest.main()
