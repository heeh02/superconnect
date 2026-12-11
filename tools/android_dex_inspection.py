#!/usr/bin/env python3
"""Small fail-closed helpers for canonical Android DEX inspection."""

from __future__ import annotations

import os
import re
import subprocess
import sys
import tempfile
import zipfile
from collections import Counter
from pathlib import Path
from typing import NoReturn, Sequence


DEX_ENTRY = re.compile(r"^classes(?:([2-9][0-9]*))?\.dex$")
CLASS_DESCRIPTOR = re.compile(r"^L[A-Za-z0-9_$/-]+;$")
METHOD_NAME = re.compile(r"^[A-Za-z_$<>][A-Za-z0-9_$<>-]*$")


class AndroidDexInspectionError(Exception):
    def __init__(self, code: str, detail: str) -> None:
        super().__init__(detail)
        self.code = code
        self.detail = detail


def reject(code: str, detail: str) -> NoReturn:
    raise AndroidDexInspectionError(code, detail)


def canonical_dex_entries(archive: zipfile.ZipFile) -> Sequence[zipfile.ZipInfo]:
    counts = Counter(info.filename for info in archive.infolist())
    duplicate = sorted(name for name, count in counts.items() if count > 1)
    if duplicate:
        reject("dex-layout", "duplicate ZIP entry: %s" % duplicate[0])
    indexed: dict[int, zipfile.ZipInfo] = {}
    for info in archive.infolist():
        match = DEX_ENTRY.fullmatch(info.filename)
        if match is None:
            if info.filename.startswith("classes") and info.filename.endswith(".dex"):
                reject("dex-layout", "noncanonical DEX entry: %s" % info.filename)
            continue
        index = 1 if match.group(1) is None else int(match.group(1))
        indexed[index] = info
    if 1 not in indexed:
        reject("dex-layout", "missing canonical classes.dex")
    indices = sorted(indexed)
    if indices != list(range(1, len(indices) + 1)):
        reject("dex-layout", "DEX sequence is not contiguous")
    entries = [indexed[index] for index in indices]
    if any(
        info.flag_bits & 1 or info.file_size < 1 or info.file_size > 256 * 1024 * 1024
        for info in entries
    ):
        reject("dex", "invalid encrypted, empty, or oversized DEX entry")
    if sum(info.file_size for info in entries) > 512 * 1024 * 1024:
        reject("dex", "DEX total is too large")
    return entries


def parse_dexdump_all_strings(output: str) -> set[str]:
    values: list[str] = []
    indices: set[int] = set()
    for line in output.splitlines():
        row = re.fullmatch(r"\s*string\[([0-9A-Fa-f]+)\]\s+-\s+'(.*)'\s*", line)
        if row is None:
            if line.lstrip().startswith("string["):
                reject("dex-strings", "malformed dexdump string row")
            continue
        index = int(row.group(1), 16)
        if index in indices:
            reject("dex-strings", "duplicate dexdump string index")
        indices.add(index)
        if row.group(2) != "skipped (not printable)":
            values.append(row.group(2))
    if not indices:
        reject("dex-strings", "dexdump returned no strings")
    repeated = sorted(value for value, count in Counter(values).items() if count > 1)
    if repeated:
        reject("dex-strings", "string repeated: %s" % repeated[0])
    return set(values)


def parse_dexdump_strings(output: str, required: set[str]) -> set[str]:
    return parse_dexdump_all_strings(output) & required


def parse_dexdump_descriptors(output: str) -> set[str]:
    values: list[str] = []
    for line in output.splitlines():
        if "Class descriptor" not in line:
            continue
        match = re.fullmatch(r"\s*Class descriptor\s+:\s+'([^']+)'\s*", line)
        if match is None:
            reject("dex", "malformed class descriptor row")
        values.append(match.group(1))
    if not values:
        reject("dex", "dexdump returned no class descriptors")
    repeated = sorted(value for value, count in Counter(values).items() if count > 1)
    if repeated:
        reject("dex", "duplicate class descriptor: %s" % repeated[0])
    return set(values)


def parse_dexdump_class_methods(output: str) -> dict[str, set[str]]:
    """Return exact method ownership from ``dexdump -d`` output."""

    classes: dict[str, set[str]] = {}
    current: str | None = None
    method_section = False
    for line in output.splitlines():
        if "Class descriptor" in line:
            match = re.fullmatch(r"\s*Class descriptor\s+:\s+'([^']+)'\s*", line)
            if match is None or CLASS_DESCRIPTOR.fullmatch(match.group(1)) is None:
                reject("dex", "malformed class descriptor row")
            current = match.group(1)
            if current in classes:
                reject("dex", "duplicate class descriptor: %s" % current)
            classes[current] = set()
            method_section = False
            continue
        stripped = line.strip()
        if stripped in {"Direct methods    -", "Virtual methods   -"}:
            method_section = True
            continue
        if (
            stripped.startswith("Class #")
            or stripped.startswith("Static fields")
            or stripped.startswith("Instance fields")
            or stripped.startswith("source_file_idx")
        ):
            method_section = False
            continue
        if method_section and line.lstrip().startswith("name"):
            match = re.fullmatch(r"\s*name\s+:\s+'([^']+)'\s*", line)
            if match is None or METHOD_NAME.fullmatch(match.group(1)) is None:
                reject("dex", "malformed method name row")
            if current is None:
                reject("dex", "method without class descriptor")
            classes[current].add(match.group(1))
    if not classes:
        reject("dex", "dexdump returned no classes")
    return classes


def inspect_apk_class_methods(apk: Path, dexdump: Path) -> dict[str, set[str]]:
    """Inspect canonical APK DEX entries with one explicit local build-tools binary."""

    if dexdump.is_symlink() or not dexdump.is_file() or not os.access(dexdump, os.X_OK):
        reject("dexdump", "missing or unsafe dexdump")
    combined: dict[str, set[str]] = {}
    try:
        with zipfile.ZipFile(apk, "r") as archive, tempfile.TemporaryDirectory(
            prefix="sc-dexdump-"
        ) as raw:
            for info in canonical_dex_entries(archive):
                destination = Path(raw) / info.filename
                destination.write_bytes(archive.read(info))
                result = subprocess.run(
                    [str(dexdump), "-d", str(destination)],
                    stdout=subprocess.PIPE,
                    stderr=subprocess.PIPE,
                    check=False,
                    timeout=120,
                )
                if result.returncode != 0:
                    reject("dexdump", "dexdump failed for %s" % info.filename)
                if len(result.stdout) > 256 * 1024 * 1024:
                    reject("dexdump", "dexdump output is too large")
                parsed = parse_dexdump_class_methods(
                    result.stdout.decode("utf-8", errors="surrogateescape")
                )
                duplicate = sorted(set(combined) & set(parsed))
                if duplicate:
                    reject("dex", "duplicate class descriptor: %s" % duplicate[0])
                combined.update(parsed)
    except AndroidDexInspectionError:
        raise
    except (OSError, RuntimeError, subprocess.TimeoutExpired, zipfile.BadZipFile) as error:
        reject("dexdump", str(error))
    return combined


def inspect_apk_strings(apk: Path, dexdump: Path) -> set[str]:
    """Return canonical DEX string-table values, never raw binary ``strings`` output."""

    if dexdump.is_symlink() or not dexdump.is_file() or not os.access(dexdump, os.X_OK):
        reject("dexdump", "missing or unsafe dexdump")
    combined: set[str] = set()
    try:
        with zipfile.ZipFile(apk, "r") as archive, tempfile.TemporaryDirectory(
            prefix="sc-dexdump-strings-"
        ) as raw:
            for info in canonical_dex_entries(archive):
                destination = Path(raw) / info.filename
                destination.write_bytes(archive.read(info))
                result = subprocess.run(
                    [str(dexdump), "-s", str(destination)],
                    stdout=subprocess.PIPE,
                    stderr=subprocess.PIPE,
                    check=False,
                    timeout=120,
                )
                if result.returncode != 0 or len(result.stdout) > 256 * 1024 * 1024:
                    reject("dexdump", "dexdump failed for %s" % info.filename)
                combined.update(parse_dexdump_all_strings(
                    result.stdout.decode("utf-8", errors="surrogateescape")
                ))
    except AndroidDexInspectionError:
        raise
    except (OSError, RuntimeError, subprocess.TimeoutExpired, zipfile.BadZipFile) as error:
        reject("dexdump", str(error))
    return combined


def main(argv: Sequence[str]) -> int:
    listing = len(argv) == 2 and argv[0] == "list-dex"
    string_list = len(argv) == 3 and argv[0] == "list-strings"
    class_method = len(argv) == 5 and argv[0] == "require-class-method"
    if not listing and not string_list and not class_method:
        print(
            "usage: android_dex_inspection.py list-dex <apk> | "
            "list-strings <apk> <dexdump> | "
            "require-class-method <apk> <dexdump> <descriptor> <method>",
            file=sys.stderr,
        )
        return 64
    try:
        if listing:
            with zipfile.ZipFile(Path(argv[1]), "r") as archive:
                entries = canonical_dex_entries(archive)
        elif string_list:
            strings = inspect_apk_strings(Path(argv[1]), Path(argv[2]))
        else:
            descriptor, method = argv[3], argv[4]
            if CLASS_DESCRIPTOR.fullmatch(descriptor) is None or METHOD_NAME.fullmatch(method) is None:
                reject("class-method", "invalid descriptor or method")
            classes = inspect_apk_class_methods(Path(argv[1]), Path(argv[2]))
            if descriptor not in classes:
                reject("class-method", "missing class descriptor: %s" % descriptor)
            if method not in classes[descriptor]:
                reject("class-method", "missing method on %s: %s" % (descriptor, method))
    except AndroidDexInspectionError as error:
        print("android_dex_invalid code=%s detail=%s" % (error.code, error.detail),
              file=sys.stderr)
        return 1
    except (OSError, zipfile.BadZipFile, RuntimeError) as error:
        print("android_dex_invalid code=apk-archive detail=%s" % error, file=sys.stderr)
        return 1
    if listing:
        for entry in entries:
            print(entry.filename)
    elif string_list:
        for value in sorted(strings):
            if value and all(0x20 <= ord(character) <= 0x7e for character in value):
                print(value)
    else:
        print("android_dex_class_method_valid descriptor=%s method=%s" % (descriptor, method))
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
