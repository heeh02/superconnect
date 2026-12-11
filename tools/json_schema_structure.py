#!/usr/bin/env python3
"""Validate the restricted Draft 2020-12 schema vocabulary used by Superconnect contracts."""

from __future__ import annotations

import argparse
import json
import re
import sys
from pathlib import Path
from typing import Any, Iterable, NoReturn


DRAFT = "https://json-schema.org/draft/2020-12/schema"
SCHEMA_KEYS = {
    "$comment",
    "$defs",
    "$id",
    "$ref",
    "$schema",
    "additionalProperties",
    "allOf",
    "const",
    "description",
    "else",
    "enum",
    "if",
    "items",
    "maxItems",
    "maxLength",
    "maximum",
    "minItems",
    "minLength",
    "minimum",
    "oneOf",
    "pattern",
    "prefixItems",
    "properties",
    "required",
    "then",
    "title",
    "type",
}
SCHEMA_TYPES = {"array", "boolean", "integer", "null", "number", "object", "string"}


class SchemaStructureError(RuntimeError):
    pass


def fail(code: str) -> NoReturn:
    raise SchemaStructureError(code)


def strict_object(pairs: Iterable[tuple[str, Any]]) -> dict[str, Any]:
    result: dict[str, Any] = {}
    for key, value in pairs:
        if key in result:
            fail("duplicate-key:" + key)
        result[key] = value
    return result


def load(path: Path) -> dict[str, Any]:
    try:
        value = json.loads(path.read_bytes(), object_pairs_hook=strict_object)
    except SchemaStructureError:
        raise
    except (OSError, UnicodeError, json.JSONDecodeError) as error:
        raise SchemaStructureError("json:" + path.as_posix()) from error
    if not isinstance(value, dict):
        fail("root-object:" + path.as_posix())
    return value


def resolve_ref(source: Path, root: dict[str, Any], value: str, owner: str) -> None:
    if value.startswith("#/$defs/"):
        name = value.removeprefix("#/$defs/")
        if not name or name not in root.get("$defs", {}):
            fail(owner + ":dangling-local-ref")
        return
    try:
        relative, fragment = value.split("#/$defs/", 1)
    except ValueError:
        fail(owner + ":unsupported-ref")
    if not relative or relative.startswith(("/", "http://", "https://")) or "/" in relative:
        fail(owner + ":unsafe-external-ref")
    target = source.with_name(relative)
    document = load(target)
    if fragment not in document.get("$defs", {}):
        fail(owner + ":dangling-external-ref")


def require_string(value: Any, owner: str) -> str:
    if not isinstance(value, str) or not value:
        fail(owner)
    return value


def walk(schema: Any, *, source: Path, root: dict[str, Any], owner: str) -> None:
    if isinstance(schema, bool):
        return
    if not isinstance(schema, dict):
        fail(owner + ":schema-object-or-boolean")
    unknown = sorted(set(schema) - SCHEMA_KEYS)
    if unknown:
        fail(owner + ":unknown-keyword:" + ",".join(unknown))

    schema_type = schema.get("type")
    if schema_type is not None and schema_type not in SCHEMA_TYPES:
        fail(owner + ":type")
    for key in ("$id", "$schema", "$comment", "title", "description"):
        if key in schema:
            require_string(schema[key], owner + ":" + key)
    if "$ref" in schema:
        resolve_ref(source, root, require_string(schema["$ref"], owner + ":$ref"), owner)
    if "pattern" in schema:
        pattern = require_string(schema["pattern"], owner + ":pattern")
        try:
            re.compile(pattern)
        except re.error as error:
            raise SchemaStructureError(owner + ":pattern-invalid") from error

    properties = schema.get("properties")
    if properties is not None:
        if not isinstance(properties, dict):
            fail(owner + ":properties")
        for name, child in properties.items():
            require_string(name, owner + ":property-name")
            walk(child, source=source, root=root, owner=f"{owner}.properties.{name}")
    definitions = schema.get("$defs")
    if definitions is not None:
        if not isinstance(definitions, dict) or not definitions:
            fail(owner + ":$defs")
        for name, child in definitions.items():
            require_string(name, owner + ":definition-name")
            walk(child, source=source, root=root, owner=f"{owner}.$defs.{name}")

    required = schema.get("required")
    if required is not None:
        if (
            not isinstance(required, list)
            or not required
            or any(not isinstance(item, str) or not item for item in required)
            or len(required) != len(set(required))
        ):
            fail(owner + ":required")
        if isinstance(properties, dict) and not set(required).issubset(properties):
            fail(owner + ":required-without-property")

    enum = schema.get("enum")
    if enum is not None:
        if not isinstance(enum, list) or not enum:
            fail(owner + ":enum")
        encoded = [json.dumps(item, sort_keys=True, separators=(",", ":")) for item in enum]
        if len(encoded) != len(set(encoded)):
            fail(owner + ":enum-duplicate")
    for key in ("minItems", "maxItems", "minLength", "maxLength", "minimum", "maximum"):
        if key in schema and (type(schema[key]) is not int or schema[key] < 0):
            fail(owner + ":" + key)
    if "minItems" in schema and "maxItems" in schema and schema["minItems"] > schema["maxItems"]:
        fail(owner + ":item-range")
    if "minLength" in schema and "maxLength" in schema and schema["minLength"] > schema["maxLength"]:
        fail(owner + ":length-range")

    for key in ("allOf", "oneOf", "prefixItems"):
        if key not in schema:
            continue
        values = schema[key]
        if not isinstance(values, list) or not values:
            fail(owner + ":" + key)
        for index, child in enumerate(values):
            walk(child, source=source, root=root, owner=f"{owner}.{key}[{index}]")
    for key in ("if", "then", "else", "items", "additionalProperties"):
        if key in schema:
            walk(schema[key], source=source, root=root, owner=f"{owner}.{key}")


def validate(path: Path) -> None:
    path = path.resolve()
    root = load(path)
    if root.get("$schema") != DRAFT:
        fail("draft:" + path.as_posix())
    if not require_string(root.get("$id"), "id:" + path.as_posix()).startswith("https://"):
        fail("id-scheme:" + path.as_posix())
    walk(root, source=path, root=root, owner=path.name)


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("schema", nargs="+", type=Path)
    args = parser.parse_args(argv)
    try:
        for path in args.schema:
            validate(path)
    except SchemaStructureError as error:
        print("json_schema_structure_invalid:" + str(error), file=sys.stderr)
        return 1
    print(f"json_schema_structure_valid count={len(args.schema)}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
