#!/usr/bin/env python3
"""Read one exact Harmony product's compatible SDK API from build-profile.json5."""

from __future__ import annotations

import json
import re
import sys
from pathlib import Path
from typing import Any, NoReturn, Sequence


SDK_RE = re.compile(r"^[0-9]+(?:\.[0-9]+)*\(([1-9][0-9]*)\)$")
MAX_PROFILE_BYTES = 4 * 1024 * 1024


class ProductProfileError(Exception):
    pass


def reject(detail: str) -> NoReturn:
    raise ProductProfileError(detail)


def _strip_comments(raw: str) -> str:
    output: list[str] = []
    index = 0
    quote = ""
    escaped = False
    while index < len(raw):
        character = raw[index]
        following = raw[index + 1] if index + 1 < len(raw) else ""
        if quote:
            output.append(character)
            if escaped:
                escaped = False
            elif character == "\\":
                escaped = True
            elif character == quote:
                quote = ""
            index += 1
            continue
        if character in ('"', "'"):
            if character == "'":
                reject("single-quoted JSON5 strings are not accepted in release profiles")
            quote = character
            output.append(character)
            index += 1
            continue
        if character == "/" and following == "/":
            index += 2
            while index < len(raw) and raw[index] not in "\r\n":
                index += 1
            continue
        if character == "/" and following == "*":
            end = raw.find("*/", index + 2)
            if end < 0:
                reject("unterminated block comment")
            output.extend("\n" for value in raw[index:end + 2] if value == "\n")
            index = end + 2
            continue
        output.append(character)
        index += 1
    if quote:
        reject("unterminated string")
    return "".join(output)


def _strip_trailing_commas(raw: str) -> str:
    output: list[str] = []
    index = 0
    quote = False
    escaped = False
    while index < len(raw):
        character = raw[index]
        if quote:
            output.append(character)
            if escaped:
                escaped = False
            elif character == "\\":
                escaped = True
            elif character == '"':
                quote = False
            index += 1
            continue
        if character == '"':
            quote = True
            output.append(character)
            index += 1
            continue
        if character == ",":
            lookahead = index + 1
            while lookahead < len(raw) and raw[lookahead].isspace():
                lookahead += 1
            if lookahead < len(raw) and raw[lookahead] in "}]":
                index += 1
                continue
        output.append(character)
        index += 1
    return "".join(output)


def _unique_object(pairs: Sequence[tuple[str, Any]]) -> dict[str, Any]:
    result: dict[str, Any] = {}
    for key, value in pairs:
        if key in result:
            reject("duplicate JSON key: %s" % key)
        result[key] = value
    return result


def compatible_api(profile_path: Path, product_name: str) -> str:
    if product_name != "default":
        reject("product must be exactly default")
    if profile_path.is_symlink() or not profile_path.is_file():
        reject("build profile must be a regular non-symlink file")
    if profile_path.stat().st_size < 1 or profile_path.stat().st_size > MAX_PROFILE_BYTES:
        reject("build profile size is invalid")
    try:
        raw = profile_path.read_text(encoding="utf-8")
        document = json.loads(
            _strip_trailing_commas(_strip_comments(raw)),
            object_pairs_hook=_unique_object,
        )
    except ProductProfileError:
        raise
    except (OSError, UnicodeError, json.JSONDecodeError) as error:
        reject("invalid build profile: %s" % error)
    app = document.get("app") if isinstance(document, dict) else None
    products = app.get("products") if isinstance(app, dict) else None
    if not isinstance(products, list):
        reject("app.products must be an array")
    names: list[str] = []
    for product in products:
        if not isinstance(product, dict):
            reject("every app.products entry must be an object")
        name = product.get("name")
        if not isinstance(name, str) or not name or name != name.strip():
            reject("every app.products entry must have one exact name")
        if name in names:
            reject("duplicate product name: %s" % name)
        names.append(name)
    matches = [
        product for product in products if product.get("name") == product_name
    ]
    if len(matches) != 1:
        reject("product %s must occur exactly once" % product_name)
    compatible = matches[0].get("compatibleSdkVersion")
    match = SDK_RE.fullmatch(compatible) if isinstance(compatible, str) else None
    if match is None:
        reject("product %s compatibleSdkVersion is invalid" % product_name)
    return match.group(1)


def main(argv: Sequence[str]) -> int:
    if len(argv) != 2:
        print("usage: harmony_product_profile.py BUILD_PROFILE PRODUCT", file=sys.stderr)
        return 64
    try:
        value = compatible_api(Path(argv[0]), argv[1])
    except ProductProfileError as error:
        print("harmony_product_profile_invalid: %s" % error, file=sys.stderr)
        return 1
    print(value)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
