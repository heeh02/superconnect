#!/usr/bin/env python3
"""Generate portable CONTROL kind constants from the single protocol manifest."""

from __future__ import annotations

import argparse
import json
import re
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
SOURCE = ROOT / "proto/control-envelope-types-v1.json"
SAFE_UPPER_CAMEL = re.compile(r"[A-Z][A-Za-z0-9]{0,63}\Z")
SAFE_WIRE_TOKEN = re.compile(r"[a-z][a-z0-9_]{0,63}\Z")
# C enum constants and Kotlin/ArkTS bitwise integers must remain positive on every target.
MAX_PORTABLE_BIT = 30


def upper_camel_to_upper_snake(value: str) -> str:
    result: list[str] = []
    for index, character in enumerate(value):
        if character.isupper() and index and (not value[index - 1].isupper()):
            result.append("_")
        result.append(character.upper())
    return "".join(result).replace("_V_2", "_V2")


def fail(message: str) -> None:
    raise SystemExit(message)


def safe_identifier(value: object, label: str) -> str:
    if not isinstance(value, str) or SAFE_UPPER_CAMEL.fullmatch(value) is None:
        fail(f"{label} is not a safe UpperCamel identifier")
    generated = upper_camel_to_upper_snake(value)
    if re.fullmatch(r"[A-Z][A-Z0-9_]*", generated) is None:
        fail(f"{label} does not generate a safe constant identifier")
    return value


def safe_wire_token(value: object, label: str) -> str:
    if not isinstance(value, str) or SAFE_WIRE_TOKEN.fullmatch(value) is None:
        fail(f"{label} is not a safe wire token")
    return value


def require_list(document: dict, name: str, *, nonempty: bool = True) -> list:
    value = document.get(name)
    if not isinstance(value, list) or nonempty and not value:
        fail(f"control envelope {name} missing")
    return value


def validate_fields(document: dict, source: str) -> None:
    entries = require_list(document, source)
    bits: list[int] = []
    names: list[str] = []
    generated: list[str] = []
    for item in entries:
        if not isinstance(item, dict):
            fail(f"{source} entry must be an object")
        bit = item.get("bit")
        if type(bit) is not int or not 0 <= bit <= MAX_PORTABLE_BIT:
            fail(f"{source} bit must be in range 0..30")
        name = safe_identifier(item.get("name"), f"{source} name")
        bits.append(bit)
        names.append(name)
        generated.append(upper_camel_to_upper_snake(name))
    if len(set(bits)) != len(bits):
        fail(f"{source} bits must be unique")
    if len(set(names)) != len(names) or len(set(generated)) != len(generated):
        fail(f"{source} names must generate unique identifiers")


def load(source: Path = SOURCE) -> dict:
    raw = source.read_bytes()
    document = json.loads(raw)
    if not isinstance(document, dict):
        fail("control envelope manifest must be an object")
    if document.get("schemaVersion") != 1:
        fail("unsupported control envelope manifest")

    types = require_list(document, "types")
    kinds: list[int] = []
    names: list[str] = []
    generated: list[str] = []
    wires: list[str] = []
    for item in types:
        if not isinstance(item, dict):
            fail("control type entry must be an object")
        kind = item.get("kind")
        if type(kind) is not int:
            fail("control type kind must be an integer")
        name = safe_identifier(item.get("name"), "control type name")
        wire = safe_wire_token(item.get("wireType"), "control type wireType")
        kinds.append(kind)
        names.append(name)
        generated.append(upper_camel_to_upper_snake(name))
        wires.append(wire)
    if kinds != list(range(1, len(types) + 1)):
        fail("control envelope kinds must be contiguous from one")
    if len(set(names)) != len(names) or len(set(generated)) != len(generated):
        fail("control type names must generate unique identifiers")
    if len(set(wires)) != len(wires):
        fail("active control wire types must be unique")

    legacy_values = require_list(document, "legacyWireTypes", nonempty=False)
    legacy = [
        safe_wire_token(value, "legacy control wire type") for value in legacy_values
    ]
    if len(set(legacy)) != len(legacy):
        fail("legacy control wire types must be unique")
    if set(wires) & set(legacy):
        fail("active and legacy control wire types overlap")

    for source_name in ("eventFields", "capsFields", "capsValues"):
        validate_fields(document, source_name)

    reasons = require_list(document, "errorReasons")
    reason_kinds: list[int] = []
    reason_names: list[str] = []
    reason_generated: list[str] = []
    reason_wires: list[str] = []
    for item in reasons:
        if not isinstance(item, dict):
            fail("control error reason entry must be an object")
        kind = item.get("kind")
        if type(kind) is not int or not 1 <= kind <= 2_147_483_647:
            fail("control error reason kind must be in range 1..2147483647")
        name = safe_identifier(item.get("name"), "control error reason name")
        if upper_camel_to_upper_snake(name) == "UNKNOWN":
            fail("control error reason name Unknown is reserved")
        wire = safe_wire_token(item.get("wire"), "control error reason wire")
        reason_kinds.append(kind)
        reason_names.append(name)
        reason_generated.append(upper_camel_to_upper_snake(name))
        reason_wires.append(wire)
    for label, values in (
        ("kind", reason_kinds),
        ("name", reason_names),
        ("wire", reason_wires),
    ):
        if len(set(values)) != len(values):
            fail(f"control error reason {label}s must be unique")
    if len(set(reason_generated)) != len(reason_generated):
        fail("control error reason names must generate unique identifiers")
    return document


def c_header(document: dict) -> str:
    lines = [
        "#pragma once",
        "",
        "/* Automatically generated by tools/generate-control-envelope-bindings.py. */",
        "enum {",
    ]
    for item in document["types"]:
        lines.append(f"    SC_CONTROL_KIND_{upper_camel_to_upper_snake(item['name'])}_V1 = {item['kind']},")
    lines += ["};"]
    for source, prefix in [("eventFields", "SC_CONTROL_ENVELOPE_FIELD"),
                           ("capsFields", "SC_CONTROL_CAPS_FIELD"),
                           ("capsValues", "SC_CONTROL_CAPS_VALUE")]:
        lines += ["", "enum {"]
        for item in document[source]:
            lines.append(f"    {prefix}_{upper_camel_to_upper_snake(item['name'])}_V1 = 1U << {item['bit']},")
        lines += ["};"]
    lines += ["", "enum {", "    SC_CONTROL_ERROR_REASON_UNKNOWN_V1 = 0,"]
    for item in document["errorReasons"]:
        lines.append(f"    SC_CONTROL_ERROR_REASON_{upper_camel_to_upper_snake(item['name'])}_V1 = {item['kind']},")
    lines += ["};", ""]
    return "\n".join(lines)


def rust(document: dict) -> str:
    def pair(wire: str, constant: str) -> list[str]:
        single = f'    ("{wire}", {constant}),'
        # Match rustfmt's stable tuple-array layout so generated Rust is both reproducible and
        # accepted by `cargo fmt --check` without a second mutating pass.
        if len(single) <= 66:
            return [single]
        return ["    (", f'        "{wire}",', f"        {constant},", "    ),"]

    lines = [
        "// Automatically generated by tools/generate-control-envelope-bindings.py.",
        "",
    ]
    for item in document["types"]:
        constant = upper_camel_to_upper_snake(item["name"])
        lines.append(f"pub const SC_CONTROL_KIND_{constant}_V1: u32 = {item['kind']};")
    for source, prefix in [("eventFields", "SC_CONTROL_ENVELOPE_FIELD"),
                           ("capsFields", "SC_CONTROL_CAPS_FIELD"),
                           ("capsValues", "SC_CONTROL_CAPS_VALUE")]:
        lines.append("")
        for item in document[source]:
            lines.append(f"pub const {prefix}_{upper_camel_to_upper_snake(item['name'])}_V1: u32 = 1 << {item['bit']};")
    lines += ["", "pub const SC_CONTROL_ERROR_REASON_UNKNOWN_V1: u32 = 0;"]
    for item in document["errorReasons"]:
        constant = upper_camel_to_upper_snake(item["name"])
        lines.append(f"pub const SC_CONTROL_ERROR_REASON_{constant}_V1: u32 = {item['kind']};")
    lines += ["", "pub const CONTROL_WIRE_TYPES_V1: &[(&str, u32)] = &["]
    for item in document["types"]:
        constant = upper_camel_to_upper_snake(item["name"])
        lines += pair(item["wireType"], f"SC_CONTROL_KIND_{constant}_V1")
    lines += ["];"]
    legacy = ", ".join(repr(value).replace("'", '"') for value in document["legacyWireTypes"])
    lines += [f"pub const CONTROL_LEGACY_WIRE_TYPES_V1: &[&str] = &[{legacy}];", "", "pub const CONTROL_ERROR_REASONS_V1: &[(&str, u32)] = &["]
    for item in document["errorReasons"]:
        constant = upper_camel_to_upper_snake(item["name"])
        lines += pair(item["wire"], f"SC_CONTROL_ERROR_REASON_{constant}_V1")
    lines += ["];"]
    return "\n".join(lines) + "\n"


def kotlin(document: dict) -> str:
    lines = [
        "package com.superconnect.receiver",
        "",
        "// Automatically generated by tools/generate-control-envelope-bindings.py.",
        "internal object ControlEnvelopeKind {",
    ]
    for item in document["types"]:
        lines.append(f"    const val {item['name']}: Int = {item['kind']}")
    lines += ["}"]
    for source, name in [("eventFields", "ControlEnvelopeField"),
                         ("capsFields", "ControlCapsField"),
                         ("capsValues", "ControlCapsValue")]:
        lines += ["", f"internal object {name} {{"]
        for item in document[source]:
            lines.append(f"    const val {item['name']}: Int = 1 shl {item['bit']}")
        lines += ["}"]
    lines += ["", "internal object ControlEnvelopeErrorReason {", "    const val Unknown: Int = 0"]
    for item in document["errorReasons"]:
        lines.append(f"    const val {item['name']}: Int = {item['kind']}")
    lines += ["}", ""]
    return "\n".join(lines)


def arkts(document: dict) -> str:
    lines = [
        "// Automatically generated by tools/generate-control-envelope-bindings.py.",
        "export enum ControlEnvelopeKind {",
    ]
    for item in document["types"]:
        lines.append(f"  {item['name']} = {item['kind']},")
    lines += ["}"]
    for source, name in [("eventFields", "ControlEnvelopeField"),
                         ("capsFields", "ControlCapsField"),
                         ("capsValues", "ControlCapsValue")]:
        lines += ["", f"export enum {name} {{"]
        for item in document[source]:
            lines.append(f"  {item['name']} = 1 << {item['bit']},")
        lines += ["}"]
    lines += ["", "export enum ControlEnvelopeErrorReason {", "  Unknown = 0,"]
    for item in document["errorReasons"]:
        lines.append(f"  {item['name']} = {item['kind']},")
    lines += ["}", ""]
    return "\n".join(lines)


OUTPUTS = {
    ROOT / "core/include/superconnect_control_envelope_types_v1.h": c_header,
    ROOT / "core/src/control_envelope_types_generated.rs": rust,
    ROOT / "android/app/src/main/kotlin/com/superconnect/receiver/ControlEnvelopeKinds.generated.kt": kotlin,
    ROOT / "harmony/entry/src/main/ets/session/ControlEnvelopeKinds.generated.ets": arkts,
}


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--check", action="store_true")
    parser.add_argument("--source", type=Path, default=SOURCE)
    args = parser.parse_args()
    document = load(args.source)
    stale: list[str] = []
    for path, renderer in OUTPUTS.items():
        rendered = renderer(document).encode()
        if args.check:
            if not path.is_file() or path.read_bytes() != rendered:
                stale.append(str(path.relative_to(ROOT)))
        else:
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(rendered)
    if stale:
        raise SystemExit("stale control envelope bindings: " + ", ".join(stale))
    print(f"control_envelope_bindings_ok outputs={len(OUTPUTS)} types={len(document['types'])}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
