#!/usr/bin/env python3
"""Hierarchy-aware parser for the aapt2 xmltree subset used by release gates."""

from __future__ import annotations

import re
from dataclasses import dataclass
from typing import Dict, Sequence


ELEMENT_RE = re.compile(r"^(\s*)E: ([A-Za-z0-9_.-]+)\b")
ATTRIBUTE_RE = re.compile(r"^(\s*)A: ([^=]+)=(.*)$")
ANDROID_ATTRIBUTE_RE = re.compile(
    r"^(?:android|http://schemas\.android\.com/apk/res/android):"
    r"([A-Za-z][A-Za-z0-9]*)(?:\([^)]*\))?$"
)


class Aapt2XmltreeError(ValueError):
    pass


@dataclass(frozen=True)
class Aapt2Element:
    identifier: int
    tag: str
    parent_identifier: int | None
    indent: int
    attributes: Dict[str, Sequence[str]]
    android_attributes: Dict[str, Sequence[str]]


@dataclass(frozen=True)
class Aapt2Document:
    nodes: Sequence[Aapt2Element]
    manifest_identifier: int
    application_identifier: int

    @property
    def manifest(self) -> Aapt2Element:
        return self.nodes[self.manifest_identifier]

    def application_children(self, tag: str) -> Sequence[Aapt2Element]:
        return tuple(
            node for node in self.nodes
            if node.tag == tag and node.parent_identifier == self.application_identifier
        )


def parse_document(text: str) -> Aapt2Document:
    mutable_nodes: list[dict] = []
    stack: list[int] = []
    for line in text.splitlines():
        element = ELEMENT_RE.match(line)
        if element is not None:
            indent = len(element.group(1))
            while stack and mutable_nodes[stack[-1]]["indent"] >= indent:
                stack.pop()
            parent_identifier = stack[-1] if stack else None
            if parent_identifier is not None:
                parent_indent = mutable_nodes[parent_identifier]["indent"]
                if indent != parent_indent + 4:
                    raise Aapt2XmltreeError("aapt2 element hierarchy has a non-direct indent")
            identifier = len(mutable_nodes)
            mutable_nodes.append({
                "identifier": identifier,
                "tag": element.group(2),
                "parent_identifier": parent_identifier,
                "indent": indent,
                "attributes": {},
                "android_attributes": {},
            })
            stack.append(identifier)
            continue

        attribute = ATTRIBUTE_RE.match(line)
        if attribute is None:
            continue
        if not stack:
            raise Aapt2XmltreeError("aapt2 attribute has no owning element")
        owner = mutable_nodes[stack[-1]]
        if len(attribute.group(1)) != owner["indent"] + 2:
            raise Aapt2XmltreeError(
                "aapt2 attribute is not a direct child of %s" % owner["tag"]
            )
        raw_name = attribute.group(2).strip()
        value = attribute.group(3).strip()
        plain_name = re.fullmatch(r"([A-Za-z][A-Za-z0-9]*)(?:\([^)]*\))?", raw_name)
        if plain_name is not None:
            owner["attributes"].setdefault(plain_name.group(1), []).append(value)
        android_name = ANDROID_ATTRIBUTE_RE.fullmatch(raw_name)
        if android_name is not None:
            owner["android_attributes"].setdefault(android_name.group(1), []).append(value)

    nodes = tuple(Aapt2Element(**node) for node in mutable_nodes)
    roots = [node for node in nodes if node.parent_identifier is None]
    if len(roots) != 1 or roots[0].tag != "manifest":
        raise Aapt2XmltreeError("aapt2 xmltree must contain one manifest root")
    manifest = roots[0]
    applications = [
        node for node in nodes
        if node.tag == "application" and node.parent_identifier == manifest.identifier
    ]
    if len(applications) != 1:
        raise Aapt2XmltreeError("manifest must contain one direct application")
    return Aapt2Document(nodes, manifest.identifier, applications[0].identifier)


def unique_quoted(attributes: Dict[str, Sequence[str]], name: str) -> str | None:
    values = attributes.get(name, ())
    if len(values) != 1:
        return None
    match = re.fullmatch(r'"([^\"]*)"(?:\s+\(Raw:.*\))?', values[0])
    return match.group(1) if match is not None else None
