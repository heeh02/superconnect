#!/usr/bin/env python3
"""Deterministic Android flavor-manifest merge and final APK identity checks.

Compare the Standard package with the permissions and components in its source
manifests. Conflicting overlays and enabled internal services fail closed.
"""

from __future__ import annotations

import argparse
import copy
import re
import sys
import xml.etree.ElementTree as ET
from pathlib import Path

from android_aapt2_xmltree import Aapt2XmltreeError, parse_document, unique_quoted
from android_dex_inspection import AndroidDexInspectionError, parse_dexdump_descriptors


ANDROID_URI = "http://schemas.android.com/apk/res/android"
ANDROID_NAME = f"{{{ANDROID_URI}}}name"
COMPONENT_TAGS = frozenset(("activity", "service", "receiver", "provider"))
TOP_LEVEL_TAGS = frozenset(("uses-permission", "application"))


class ManifestContractError(ValueError):
    pass


def reject(code: str, detail: str) -> None:
    raise ManifestContractError(f"{code}: {detail}")


def local_name(tag: str) -> str:
    return tag.rsplit("}", 1)[-1]


def parse_manifest(path: Path, role: str) -> ET.Element:
    try:
        root = ET.parse(path).getroot()
    except (OSError, ET.ParseError) as error:
        reject("manifest_parse", f"{role}={path}: {error}")
    if local_name(root.tag) != "manifest":
        reject("manifest_root", f"{role} root must be manifest")
    return root


def require_fqcn(name: str, location: str) -> None:
    parts = name.split(".")
    if name.startswith(".") or len(parts) < 2 or any(not part for part in parts):
        reject("component_not_fqcn", f"{location}={name}")


def application(root: ET.Element, role: str, required: bool) -> ET.Element | None:
    matches = [child for child in root if local_name(child.tag) == "application"]
    if len(matches) > 1:
        reject("application_duplicate", role)
    if required and not matches:
        reject("application_missing", role)
    return matches[0] if matches else None


def validate_source(root: ET.Element, role: str, overlay: bool) -> None:
    if overlay and "package" in root.attrib:
        reject("overlay_package_forbidden", f"{role} owns no application identity")
    if role == "main" and "package" in root.attrib:
        reject("main_package_forbidden", "applicationId owns the final package")
    permission_names: set[str] = set()
    for child in root:
        tag = local_name(child.tag)
        if tag not in TOP_LEVEL_TAGS:
            reject("top_level_unsupported", f"{role}/{tag}")
        if tag == "uses-permission":
            name = child.get(ANDROID_NAME, "")
            if not name:
                reject("permission_name_missing", f"{role}/uses-permission")
            if name in permission_names:
                reject("permission_duplicate", f"{role}/{name}")
            permission_names.add(name)
    app = application(root, role, required=not overlay)
    if app is None:
        return
    if overlay and set(app.attrib) - {ANDROID_NAME}:
        reject("overlay_application_attributes", role)
    if overlay and ANDROID_NAME in app.attrib:
        require_fqcn(app.attrib[ANDROID_NAME], f"{role}/application")
    component_keys: set[tuple[str, str]] = set()
    for child in app:
        tag = local_name(child.tag)
        if overlay and tag not in COMPONENT_TAGS:
            reject("overlay_application_child_unsupported", f"{role}/{tag}")
        if tag in COMPONENT_TAGS:
            name = child.get(ANDROID_NAME, "")
            if not name:
                reject("component_name_missing", f"{role}/{tag}")
            require_fqcn(name, f"{role}/{tag}")
            key = (tag, name)
            if key in component_keys:
                reject("component_duplicate", f"{role}/{tag}={name}")
            component_keys.add(key)


def merge_manifests(main_path: Path, overlay_path: Path, package: str) -> ET.Element:
    require_fqcn(package, "package")
    main = parse_manifest(main_path, "main")
    overlay = parse_manifest(overlay_path, "overlay")
    validate_source(main, "main", overlay=False)
    validate_source(overlay, "overlay", overlay=True)

    merged = copy.deepcopy(main)
    merged.set("package", package)
    merged_app = application(merged, "merged", required=True)
    assert merged_app is not None

    permission_by_name = {
        child.get(ANDROID_NAME): child
        for child in merged
        if local_name(child.tag) == "uses-permission"
    }
    component_by_key = {
        (local_name(child.tag), child.get(ANDROID_NAME)): child
        for child in merged_app
        if local_name(child.tag) in COMPONENT_TAGS
    }

    for child in overlay:
        tag = local_name(child.tag)
        if tag == "uses-permission":
            name = child.get(ANDROID_NAME, "")
            if not name:
                reject("permission_name_missing", "overlay/uses-permission")
            existing = permission_by_name.get(name)
            if existing is not None:
                if existing.attrib != child.attrib or list(child):
                    reject("permission_conflict", name)
                continue
            copied = copy.deepcopy(child)
            merged.insert(list(merged).index(merged_app), copied)
            permission_by_name[name] = copied
            continue

        overlay_app = child
        overlay_application_name = overlay_app.get(ANDROID_NAME)
        if overlay_application_name is not None:
            if merged_app.get(ANDROID_NAME) is not None:
                reject("application_name_conflict", overlay_application_name)
            merged_app.set(ANDROID_NAME, overlay_application_name)
        for component in overlay_app:
            key = (local_name(component.tag), component.get(ANDROID_NAME))
            if key in component_by_key:
                reject("component_conflict", f"{key[0]}={key[1]}")
            copied = copy.deepcopy(component)
            merged_app.append(copied)
            component_by_key[key] = copied

    validate_source(merged, "merged", overlay=False)
    return merged


def write_manifest(root: ET.Element, output: Path) -> None:
    ET.register_namespace("android", ANDROID_URI)
    output.parent.mkdir(parents=True, exist_ok=True)
    ET.ElementTree(root).write(output, encoding="utf-8", xml_declaration=True)


def expected_contract(root: ET.Element) -> tuple[str, set[str], set[tuple[str, str]]]:
    package = root.get("package", "")
    permissions = {
        child.get(ANDROID_NAME, "")
        for child in root
        if local_name(child.tag) == "uses-permission"
    }
    app = application(root, "expected", required=True)
    assert app is not None
    components = {
        (local_name(child.tag), child.get(ANDROID_NAME, ""))
        for child in app
        if local_name(child.tag) in COMPONENT_TAGS
    }
    application_name = app.get(ANDROID_NAME)
    if application_name:
        components.add(("application", application_name))
    return package, permissions, components


def parse_xmltree(text: str) -> tuple[str, set[tuple[str, str]]]:
    try:
        document = parse_document(text)
    except Aapt2XmltreeError as error:
        reject("artifact_xmltree_hierarchy", str(error))
    package = unique_quoted(document.manifest.attributes, "package")
    if not package:
        reject("artifact_package_missing", "aapt2 xmltree")

    components: set[tuple[str, str]] = set()
    application_node = document.nodes[document.application_identifier]
    if application_node.android_attributes.get("allowBackup") != ["false"]:
        reject("artifact_pairing_backup", "pairing data must stay on the device")
    application_name = unique_quoted(application_node.android_attributes, "name")
    if "name" in application_node.android_attributes:
        if not application_name:
            reject("artifact_component_name_missing", "application")
        require_fqcn(application_name, "artifact/application")
        components.add(("application", application_name))
    for tag in sorted(COMPONENT_TAGS):
        for node in document.application_children(tag):
            name = unique_quoted(node.android_attributes, "name")
            if not name:
                reject("artifact_component_name_missing", tag)
            require_fqcn(name, f"artifact/{tag}")
            attributes = node.android_attributes
            if tag == "service" and name == "com.superconnect.receiver.StandardControlAccessibilityService":
                if (attributes.get("enabled") != ["false"] or
                        unique_quoted(attributes, "permission") != "android.permission.BIND_ACCESSIBILITY_SERVICE"):
                    reject("artifact_internal_control_service", "Standard cannot enable gesture injection")
            if tag == "service" and name == "com.superconnect.receiver.StandardMediaProjectionService":
                if (attributes.get("exported") != ["false"] or
                        attributes.get("stopWithTask") != ["true"] or
                        attributes.get("foregroundServiceType") != ["0x00000020"]):
                    reject("artifact_projection_service", "unexpected screen-sharing service policy")
            component = (tag, name)
            if component in components:
                reject("artifact_component_duplicate", f"{tag}={name}")
            components.add(component)
    return package, components


def verify_artifact(
    expected_path: Path,
    packagename_path: Path,
    xmltree_path: Path,
    permissions_path: Path,
    dexdump_path: Path,
) -> None:
    expected = parse_manifest(expected_path, "expected")
    validate_source(expected, "expected", overlay=False)
    expected_package, expected_permissions, expected_components = expected_contract(expected)

    packagename = packagename_path.read_text(encoding="utf-8").strip()
    xmltree_package, artifact_components = parse_xmltree(
        xmltree_path.read_text(encoding="utf-8")
    )
    permission_text = permissions_path.read_text(encoding="utf-8")
    permission_package = re.search(r"^package: ([^\s]+)$", permission_text, re.MULTILINE)
    artifact_permissions = set(
        re.findall(r"^uses-permission: name='([^']+)'$", permission_text, re.MULTILINE)
    )

    observed_packages = {packagename, xmltree_package}
    if permission_package is not None:
        observed_packages.add(permission_package.group(1))
    if observed_packages != {expected_package}:
        reject(
            "artifact_package_mismatch",
            f"expected={expected_package} observed={sorted(observed_packages)}",
        )
    if artifact_permissions != expected_permissions:
        reject(
            "artifact_permissions_mismatch",
            f"expected={sorted(expected_permissions)} observed={sorted(artifact_permissions)}",
        )
    if artifact_components != expected_components:
        reject(
            "artifact_components_mismatch",
            f"expected={sorted(expected_components)} observed={sorted(artifact_components)}",
        )

    try:
        descriptors = parse_dexdump_descriptors(
            dexdump_path.read_text(encoding="utf-8")
        )
    except AndroidDexInspectionError as error:
        reject("artifact_dexdump", error.detail)
    for tag, name in sorted(artifact_components):
        descriptor = "L" + name.replace(".", "/") + ";"
        if descriptor not in descriptors:
            reject("artifact_component_missing_dex", f"{tag}={name} descriptor={descriptor}")

    print(
        "ok: Android manifest artifact "
        f"package={expected_package} permissions={len(expected_permissions)} "
        f"components={len(expected_components)} dex-bound=true"
    )


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser()
    subparsers = parser.add_subparsers(dest="command", required=True)

    merge = subparsers.add_parser("merge")
    merge.add_argument("--main", required=True, type=Path)
    merge.add_argument("--overlay", required=True, type=Path)
    merge.add_argument("--package", required=True)
    merge.add_argument("--output", required=True, type=Path)

    verify = subparsers.add_parser("verify-artifact")
    verify.add_argument("--expected", required=True, type=Path)
    verify.add_argument("--packagename", required=True, type=Path)
    verify.add_argument("--xmltree", required=True, type=Path)
    verify.add_argument("--permissions", required=True, type=Path)
    verify.add_argument("--dexdump", required=True, type=Path)
    return parser


def main() -> int:
    arguments = build_parser().parse_args()
    try:
        if arguments.command == "merge":
            merged = merge_manifests(arguments.main, arguments.overlay, arguments.package)
            write_manifest(merged, arguments.output)
        else:
            verify_artifact(
                arguments.expected,
                arguments.packagename,
                arguments.xmltree,
                arguments.permissions,
                arguments.dexdump,
            )
    except ManifestContractError as error:
        print(f"android_manifest_contract_invalid: {error}", file=sys.stderr)
        return 1
    except OSError as error:
        print(f"android_manifest_contract_io: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
