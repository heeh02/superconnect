#!/usr/bin/env python3
"""Execute the production enterBackground bodies against transparent host effects."""

from __future__ import annotations

import os
import argparse
from pathlib import Path
import platform
import plistlib
import subprocess
import tempfile
import textwrap


ROOT = Path(__file__).resolve().parents[2]
SOURCE = Path("ipados/App/SuperconnectIPadApp.swift")


def source_text(path: Path) -> str:
    return path.read_text(encoding="utf-8")


def enter_background_body(source: str) -> str:
    marker = "    func enterBackground() {"
    start = source.index(marker)
    opening = source.index("{", start)
    depth = 0
    for offset in range(opening, len(source)):
        if source[offset] == "{":
            depth += 1
        elif source[offset] == "}":
            depth -= 1
            if depth == 0:
                return textwrap.dedent(source[opening + 1 : offset]).strip()
    raise RuntimeError("enterBackground body is unterminated")


def harness(body: str) -> str:
    return textwrap.dedent(
        f"""
        import Foundation

        final class SourceComposition {{
            var stops = 0
            func stop() {{ stops += 1 }}
        }}

        final class Owner {{
            var isBackgrounded = false
            var receiverSuspends = 0
            var sourceComposition: SourceComposition? = SourceComposition()
            func suspendReceiver() {{ receiverSuspends += 1 }}
            func enterBackground() {{
        {textwrap.indent(body, '        ')}
            }}
        }}

        @main
        @MainActor
        enum LifecycleCheck {{
            static func main() {{
                let owner = Owner()
                owner.enterBackground()
                precondition(owner.isBackgrounded)
                precondition(owner.sourceComposition?.stops == 0)
                precondition(owner.receiverSuspends == 1)
                print("ipados_background_lifecycle_ok source_stops=0 receiver_suspends=1")
            }}
        }}
        """
    )


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument(
        "--source-file",
        type=Path,
        default=ROOT / SOURCE,
        help="production Swift file containing enterBackground (for external RED fixtures)",
    )
    arguments = parser.parse_args()
    source_file = arguments.source_file.resolve()
    if not source_file.is_file():
        print(f"NOT_EXECUTED: source file not found: {source_file}")
        return 77
    with (ROOT / "ipados/App/Info.plist").open("rb") as handle:
        info = plistlib.load(handle)
    if "screen-capture" not in info.get("UIBackgroundModes", []):
        print("RED: Info.plist is missing UIBackgroundModes=screen-capture")
        return 1

    developer = Path(
        os.environ.get("DEVELOPER_DIR", "/Applications/Xcode-beta.app/Contents/Developer")
    )
    swiftc = developer / "Toolchains/XcodeDefault.xctoolchain/usr/bin/swiftc"
    sdk = developer / "Platforms/MacOSX.platform/Developer/SDKs/MacOSX27.0.sdk"
    host_arch = platform.machine()
    if host_arch not in {"arm64", "x86_64"}:
        print(f"NOT_EXECUTED: unsupported host architecture: {host_arch}")
        return 77
    if not swiftc.is_file() or not os.access(swiftc, os.X_OK) or not sdk.is_dir():
        print("NOT_EXECUTED: host Swift 6 toolchain unavailable")
        return 77

    body = enter_background_body(source_text(source_file))
    with tempfile.TemporaryDirectory(prefix="sc-ipados-background-") as directory:
        root = Path(directory)
        source = root / "LifecycleCheck.swift"
        output = root / "check"
        source.write_text(harness(body), encoding="utf-8")
        compile_result = subprocess.run(
            [
                str(swiftc),
                "-swift-version",
                "6",
                "-warnings-as-errors",
                "-strict-concurrency=complete",
                "-parse-as-library",
                "-target",
                f"{host_arch}-apple-macos13.0",
                "-sdk",
                str(sdk),
                str(source),
                "-o",
                str(output),
            ],
            text=True,
            capture_output=True,
        )
        if compile_result.returncode != 0:
            print(compile_result.stdout, end="")
            print(compile_result.stderr, end="")
            return compile_result.returncode
        run_result = subprocess.run([str(output)], text=True, capture_output=True)
        print(run_result.stdout, end="")
        print(run_result.stderr, end="")
        return run_result.returncode


if __name__ == "__main__":
    raise SystemExit(main())
