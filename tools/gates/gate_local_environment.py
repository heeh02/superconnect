"""Discover installed local gate toolchains without network or process execution.

The gate manifest intentionally treats platform SDKs as external inputs. On macOS, the supported
IDE layouts are deterministic enough to discover when the caller did not provide an explicit
environment. Discovery only fills missing values, validates required files, and content-checks the
host ``org.json`` jar against Gradle's checked-in verification authority.

Toolchain authority: ``release/TOOLCHAINS.lock.json``.
"""

from __future__ import annotations

import hashlib
import os
import platform
import sys
import xml.etree.ElementTree as ET
from collections.abc import Mapping, MutableMapping
from pathlib import Path


ANDROID_ENVIRONMENT_KEYS = (
    "ANDROID_HOME",
    "JAVA_HOME",
    "KOTLINC",
    "SC_ANDROID_HOST_JSON_JAR",
)
GRADLE_NAMESPACE = {"v": "https://schema.gradle.org/dependency-verification"}
JSON_COMPONENT = ("org.json", "json", "20240303", "json-20240303.jar")


def _safe_file(path: Path, *, executable: bool = False) -> bool:
    try:
        if path.is_symlink() or not path.is_file():
            return False
        return not executable or os.access(path, os.X_OK)
    except OSError:
        return False


def _safe_dir(path: Path) -> bool:
    try:
        return not path.is_symlink() and path.is_dir()
    except OSError:
        return False


def _file_sha256(path: Path) -> str | None:
    if not _safe_file(path):
        return None
    digest = hashlib.sha256()
    try:
        with path.open("rb") as source:
            for chunk in iter(lambda: source.read(1024 * 1024), b""):
                digest.update(chunk)
    except OSError:
        return None
    return digest.hexdigest()


def _expected_json_jar_sha256(root: Path) -> str | None:
    authority = root / "android" / "gradle" / "verification-metadata.xml"
    if not _safe_file(authority):
        return None
    try:
        document = ET.parse(authority).getroot()
    except (OSError, ET.ParseError):
        return None
    group, name, version, artifact_name = JSON_COMPONENT
    matches: list[str] = []
    for component in document.findall("v:components/v:component", GRADLE_NAMESPACE):
        if (
            component.get("group"),
            component.get("name"),
            component.get("version"),
        ) != (group, name, version):
            continue
        for artifact in component.findall("v:artifact", GRADLE_NAMESPACE):
            if artifact.get("name") != artifact_name:
                continue
            hashes = artifact.findall("v:sha256", GRADLE_NAMESPACE)
            if len(hashes) == 1:
                value = hashes[0].get("value", "")
                if len(value) == 64 and all(character in "0123456789abcdef" for character in value):
                    matches.append(value)
    return matches[0] if len(matches) == 1 else None


def _android_sdk(home: Path) -> Path | None:
    candidate = home / "Library" / "Android" / "sdk"
    required = (
        candidate / "platforms" / "android-35" / "android.jar",
        candidate / "build-tools" / "35.0.0" / "aapt2",
        candidate / "ndk" / "27.2.12479018" / "source.properties",
        candidate / "cmake" / "3.22.1" / "bin" / "cmake",
    )
    if _safe_dir(candidate) and all(_safe_file(path) for path in required):
        return candidate
    return None


def _verified_json_jar(
    root: Path,
    environment: Mapping[str, str],
    home: Path,
    applications: Path,
) -> Path | None:
    expected = _expected_json_jar_sha256(root)
    if expected is None:
        return None
    gradle_home = Path(environment.get("GRADLE_USER_HOME") or home / ".gradle")
    cache_root = (
        gradle_home
        / "caches"
        / "modules-2"
        / "files-2.1"
        / "org.json"
        / "json"
        / "20240303"
    )
    candidates = sorted(cache_root.glob("*/json-20240303.jar")) if _safe_dir(cache_root) else []
    candidates.extend(
        (
            applications
            / "Android Studio.app"
            / "Contents"
            / "plugins"
            / "grazie"
            / "lib"
            / "org.json-json.jar",
            applications
            / "DevEco-Studio.app"
            / "Contents"
            / "plugins"
            / "hvigor-support"
            / "lib"
            / "json-20240303.jar",
            applications
            / "DevEco-Studio.app"
            / "Contents"
            / "plugins"
            / "openharmony"
            / "lib"
            / "json-20240303.jar",
        )
    )
    for candidate in candidates:
        if _file_sha256(candidate) == expected:
            return candidate
    return None


def _deveco_home(applications: Path) -> Path | None:
    candidate = applications / "DevEco-Studio.app" / "Contents"
    if not _safe_dir(candidate):
        return None
    if not _safe_file(candidate / "tools" / "hvigor" / "bin" / "hvigorw", executable=True):
        return None
    if not _safe_dir(candidate / "jbr" / "Contents" / "Home"):
        return None
    if not _safe_dir(candidate / "sdk"):
        return None
    return candidate


def discover_local_environment(
    root: Path,
    environment: Mapping[str, str],
    *,
    platform_name: str | None = None,
    home: Path | None = None,
    applications: Path = Path("/Applications"),
) -> dict[str, str]:
    """Return safe values for missing local gate variables without mutating the caller."""

    if (platform_name or platform.system().lower()) != "darwin":
        return {}
    local_home = home or Path.home()
    discovered: dict[str, str] = {}

    if not environment.get("ANDROID_HOME"):
        sdk = _android_sdk(local_home)
        if sdk is not None:
            discovered["ANDROID_HOME"] = str(sdk)

    studio = applications / "Android Studio.app" / "Contents"
    if not environment.get("JAVA_HOME"):
        java_home = studio / "jbr" / "Contents" / "Home"
        if _safe_dir(java_home) and _safe_file(java_home / "bin" / "java", executable=True):
            discovered["JAVA_HOME"] = str(java_home)

    if not environment.get("KOTLINC"):
        kotlinc = studio / "plugins" / "Kotlin" / "kotlinc" / "bin" / "kotlinc"
        if _safe_file(kotlinc, executable=True):
            discovered["KOTLINC"] = str(kotlinc)

    if not environment.get("SC_ANDROID_HOST_JSON_JAR"):
        json_jar = _verified_json_jar(root, environment, local_home, applications)
        if json_jar is not None:
            discovered["SC_ANDROID_HOST_JSON_JAR"] = str(json_jar)

    if not environment.get("SC_DEVECO_HOME"):
        deveco = _deveco_home(applications)
        if deveco is not None:
            discovered["SC_DEVECO_HOME"] = str(deveco)

    return discovered


def hydrate_local_environment(
    root: Path,
    environment: MutableMapping[str, str] | None = None,
    *,
    platform_name: str | None = None,
    home: Path | None = None,
    applications: Path = Path("/Applications"),
) -> dict[str, str]:
    """Fill missing local variables and report only non-sensitive variable names."""

    target = environment if environment is not None else os.environ
    discovered = discover_local_environment(
        root,
        target,
        platform_name=platform_name,
        home=home,
        applications=applications,
    )
    target.update(discovered)
    if discovered:
        print(
            "local-toolchain-discovery: " + ",".join(sorted(discovered)),
            file=sys.stderr,
        )
    return discovered
