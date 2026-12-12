#!/usr/bin/env python3
"""Reject retired purchase SDKs and activation routes in native app inputs."""

from pathlib import Path
import re
import sys

ROOT = Path(__file__).resolve().parents[1]
SURFACES = (
    "android/app/src/main", "android/app/src/standard", "android/app/build.gradle.kts",
    "android/core-wire/src/main", "android/gradle/verification-metadata.xml",
    "mac/Sources", "mac/Package.swift", "mac/app", "windows/src", "windows/CMakeLists.txt",
    "harmony/entry/src/main", "harmony/entry/src/standard", "harmony/entry/oh-package.json5",
    "ipados/App", "ipados/Sources", "ipados/SuperconnectIPad.xcodeproj/project.pbxproj",
    "linux/src", "linux/native",
)
INPUTS = {
    ".c", ".cpp", ".cc", ".h", ".hpp", ".swift", ".plist", ".ets", ".kt", ".kts", ".ts",
    ".xml", ".json", ".json5", ".txt", ".pbxproj", ".rs", ".rc", ".cmake", ".toml",
}
REMOVED = re.compile(
    r"sc_commercial_|superconnect[_-]commercial|commercial[_./-](?:sdk|license|runtime|ffi)|commercialplatform|"
    r"commercial(?:access|grant|activation|device|license|runtime)|"
    r"com[.]huawei[.]hms[:.]iap|billingclient|iapkit|import +storekit|"
    r"allDeviceAuthorized|SC-LICENSE-v[0-9]|/v1/(?:grants|store/verify|account/email)|"
    r"commercial[.]geminihe[.]org|激活后可|恢复购买|购买授权",
    re.IGNORECASE,
)


def violations(root: Path):
    for relative in ("commercial", "services/licensing"):
        if (root / relative).exists() and any(p.is_file() for p in (root / relative).rglob("*")
                                               if "target" not in p.parts):
            yield relative
    for item in SURFACES:
        folder = root / item
        if not folder.exists():
            yield f"missing {item}"
            continue
        for path in (sorted(folder.rglob("*")) if folder.is_dir() else [folder]):
            if path.suffix not in INPUTS or not path.is_file():
                continue
            if REMOVED.search(path.name) or REMOVED.search(path.read_text(encoding="utf-8-sig")):
                yield path.relative_to(root).as_posix()


def main() -> int:
    issues = list(violations(ROOT))
    if issues:
        print("Free build source violations", *issues, sep="\n", file=sys.stderr)
        return 1
    print("Free app inputs checked for all six platforms")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
