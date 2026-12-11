#!/usr/bin/env python3
"""Validate that every Mac SwiftPM graph requires the canonical Rust core."""
import copy
import json
import re, sys
from pathlib import Path
from mac_production_source_seal import production_source_seal, source_seal
from mac_record_route_authority import record_authority
from mac_session_control_route_authority import (
    route_spoof_candidates,
    session_control_route_authority,
    session_handle_control_body,
)
CODEC_CALLS = {"sc_capability_intent_wire_encode_v2": "encodeWire", "sc_capability_intent_wire_decode_v2": "decodeWire", "sc_capability_intent_profile_wire_encode_v2": "encodeProfileWire", "sc_capability_intent_profile_wire_decode_v2": "decodeProfileWire"}
CONTROL_CALLS = {"decode": ("PortableCapabilityIntentProfileWireCodec.decode(payload)", "PortableCapabilityIntentWireCodec.decode(payload)", "PortableCapabilityWireCodec.decode(payload)", "PortableSessionHelloWireCodec.decode(payload)"),
                 "encode": ("PortableCapabilityIntentProfileWireCodec.encodeData(message)", "PortableCapabilityIntentWireCodec.encodeData(message)", "PortableCapabilityWireCodec.encodeData(message)"),
                 "helloAck": ("PortableSessionHelloWireCodec.encode(message)",)}
CAPABILITY_CALLS = {"sc_capability_wire_encode_v1": ("encodeData", 2), "sc_capability_wire_decode_v1": ("decode", 1)}
def swift_code(source):
    code, offset, size = [], 0, len(source)
    while offset < size:
        if source.startswith("//", offset):
            offset = source.find("\n", offset + 2)
            if offset < 0:
                break
        elif source.startswith("/*", offset):
            depth, offset = 1, offset + 2
            while offset < size and depth:
                if source.startswith("/*", offset):
                    depth, offset = depth + 1, offset + 2
                elif source.startswith("*/", offset):
                    depth, offset = depth - 1, offset + 2
                else:
                    offset += 1
            if depth:
                raise SystemExit("mac_swift_lexer_unterminated_comment")
        else:
            hashes = 0
            while offset + hashes < size and source[offset + hashes] == "#":
                hashes += 1
            quote = offset + hashes
            if quote < size and source[quote] == '"':
                triple = source.startswith('\"\"\"', quote)
                delimiter = ('\"\"\"' if triple else '"') + "#" * hashes
                offset = quote + (3 if triple else 1)
                while offset < size and not source.startswith(delimiter, offset):
                    offset += 2 if not hashes and not triple and source[offset] == "\\" else 1
                if offset >= size:
                    raise SystemExit("mac_swift_lexer_unterminated_string")
                offset += len(delimiter)
            else:
                code.append(source[offset])
                offset += 1
    return "".join(code)
def lexer_self_test():
    fixture = 'a/* outer /* inner */ func hidden() {} */b// tail\nc"func string() {}"d"""func multi() {}"""e'
    if swift_code(fixture) != "ab\ncde":
        raise SystemExit("mac_swift_nested_comment_or_string_lexer_fixture_failed")
def owner_matches(source, name):
    return list(re.finditer(r"\bstatic\s+func\s+" + re.escape(name) + r"\s*\(", source))
def function_body(source, name):
    matches = owner_matches(source, name)
    if len(matches) != 1:
        return ""
    brace, depth = source.find("{", matches[0].end()), 1
    for offset in range(brace + 1, len(source)):
        depth += (source[offset] == "{") - (source[offset] == "}")
        if depth == 0:
            return source[brace + 1:offset]
    return ""
def inject_body(source, name, text):
    brace = source.find("{", owner_matches(source, name)[0].end())
    return source[:brace + 1] + text + source[brace + 1:]
def reject_fixture(check, candidate, message):
    try:
        check(candidate)
    except SystemExit:
        return
    raise SystemExit(message)
def codec_authority():
    root = Path(__file__).resolve().parent.parent
    adapter_path = root / "mac/Sources/SuperconnectCore/PortableCapabilityIntentFFICodec.swift"
    adapter = swift_code(adapter_path.read_text(encoding="utf-8"))
    control = swift_code((root / "mac/Sources/SuperconnectPrivateReverseSink/MacPrivateSessionControlWireCodec.swift").read_text(encoding="utf-8"))
    paths = list((root / "mac/Sources").rglob("*.swift"))
    other = swift_code("\n".join(path.read_text(encoding="utf-8") for path in paths if path != adapter_path))
    wire_path = root / "mac/Sources/SuperconnectCore/PortableCapabilityWireCodec.swift"
    wire = swift_code(wire_path.read_text(encoding="utf-8"))
    for forbidden in ("FlatIntentObjectParser", "IntentScalar", "FlatProfileObjectParser", "ProfileScalar"):
        if forbidden in adapter or forbidden in other:
            raise SystemExit(f"mac_legacy_capability_codec_present: {forbidden}")
    def validate_adapter(candidate):
        directives = re.findall(r"#(?:if|elseif|else|endif)\b[^\n]*", candidate)
        if directives:
            raise SystemExit("mac_capability_codec_conditional_authority_mismatch")
        for symbol, owner in CODEC_CALLS.items():
            call = re.compile(r"(?<![\w.])" + re.escape(symbol) + r"\s*\(")
            if symbol in other or candidate.count(symbol) != 1 or not call.search(function_body(candidate, owner)):
                raise SystemExit(f"mac_capability_codec_call_authority_mismatch: {symbol}")
    def validate_control(candidate):
        bodies = {owner: function_body(candidate, owner) for owner in CONTROL_CALLS}
        for owner, tokens in CONTROL_CALLS.items():
            body = bodies[owner]
            if re.search(r"#(?:if|elseif|else|endif)\b", body) or any(
                    candidate.count(token) != 1 or not re.search(
                        r"(?<![\w.])" + re.escape(token), body) for token in tokens):
                raise SystemExit("mac_capability_codec_control_owner_mismatch")
        decode = bodies["decode"]
        if "StrictSessionJSONObjectParser" not in decode or max(
                decode.index(token) for token in CONTROL_CALLS["decode"]
        ) > decode.index("StrictSessionJSONObjectParser"):
            raise SystemExit("mac_capability_codec_ingress_or_raw_outbound_missing")
    def validate_wire(candidate):
        if re.search(r"#(?:if|elseif|else|endif)\b|JSONSerialization|capabilityEnvelope", candidate): raise SystemExit("mac_capability_wire_conditional_or_json_authority")
        for symbol, (owner, count) in CAPABILITY_CALLS.items():
            body = function_body(candidate, owner)
            calls = len(re.findall(r"(?<![\w.])" + re.escape(symbol) + r"\s*\(", body))
            if candidate.count(symbol) != count or calls != count: raise SystemExit(f"mac_capability_wire_call_authority_mismatch: {symbol}")
            if any(symbol in swift_code(path.read_text(encoding="utf-8")) for path in paths if path != wire_path): raise SystemExit(f"mac_capability_wire_call_owner_mismatch: {symbol}")
    validate_adapter(adapter); validate_control(control); validate_wire(wire)
    for symbol, owner in CODEC_CALLS.items():
        removed = adapter.replace(symbol, "removed_call", 1)
        fixtures = (
            (swift_code(removed + f'\n// {symbol}(\nlet spoof = "{symbol}("'), "comment_string"),
            (inject_body(removed, owner, f"\n#if NEVER\n{symbol}()\n#endif\n"), "conditional"),
            (inject_body(removed, owner, f" #if NEVER\n{symbol}()\n; #endif\n"), "inline"),
            (removed.replace("enum PortableCapabilityIntentFFICodec {", f"enum PortableCapabilityIntentFFICodec {{\nstatic func {owner}Spoof() {{ {symbol}() }}", 1), "prefixed_owner"),
            (removed.replace("enum PortableCapabilityIntentFFICodec {", f"enum PortableCapabilityIntentFFICodec {{\nstatic func {owner}(_ spoof: Int) {{ {symbol}() }}", 1), "duplicate_owner"),
            (adapter.replace(symbol, "Shadow." + symbol, 1), "shadow"),
        )
        for candidate, kind in fixtures:
            reject_fixture(validate_adapter, candidate, f"mac_capability_codec_{kind}_spoof_failed: {symbol}")
    for owner, tokens in CONTROL_CALLS.items():
        for token in tokens:
            removed = control.replace(token, "removed_call", 1)
            fixtures = (
                (inject_body(removed, owner, f"\n#if NEVER\n{token}\n#endif\n"), "conditional"),
                (inject_body(removed, owner, f" #if NEVER\n{token}\n; #endif\n"), "inline"),
                (removed.replace("public enum MacPrivateSessionControlWireCodec {", f"public enum MacPrivateSessionControlWireCodec {{\nstatic func {owner}Spoof() {{ {token} }}", 1), "prefixed_owner"),
                (removed.replace("public enum MacPrivateSessionControlWireCodec {", f"public enum MacPrivateSessionControlWireCodec {{\nstatic func {owner}(_ spoof: Int) {{ {token} }}", 1), "duplicate_owner"),
                (control.replace(token, "Shadow." + token, 1), "shadow"),
                (removed + "\n" + token, "wrong_owner"),
            )
            for candidate, kind in fixtures:
                reject_fixture(validate_control, candidate, f"mac_capability_codec_control_{kind}_spoof_failed: {token}")
    for symbol, (owner, _) in CAPABILITY_CALLS.items():
        removed = wire.replace(symbol, "removed_call", 1)
        reject_fixture(validate_wire, removed + f'\n// {symbol}(\nlet spoof = "{symbol}("', f"mac_capability_wire_comment_spoof_failed: {symbol}")
        reject_fixture(validate_wire, inject_body(removed, owner, f"\n#if NEVER\n{symbol}()\n#endif\n"), f"mac_capability_wire_conditional_spoof_failed: {symbol}")
def adapter_authority():
    lexer_self_test()
    root = Path(__file__).resolve().parent.parent
    raw_sources, actual_seal = production_source_seal(root)
    # Regenerate with: python3 tools/mac_production_source_seal.py
    # Review the complete production diff before changing this value. The seal covers the active
    # Standard source/receiver, commercial grant, native lifecycle and discovery implementation.
    # Reviewed delta through 8ad4d004 from the 271587f4 SDK 1.3 baseline: Mac Direct injects its
    # native device identity, verifies online and cached SC-LICENSE-v2 through the SDK C ABI, and
    # projects only signed effective directions. Outbound v2 requires an endpoint-owned platform
    # fact, a matching authenticated self-report and the committed peer role. Generic TCP and all
    # inbound v2 receiver sessions stay unavailable until they gain a trustworthy platform binding.
    # The formal distribution entry also stops before signing/build while the key window and
    # successor remain inspection-only. Independent review found no P0-P2 issues; exact-SDK,
    # no-SDK and focused lifecycle suites passed on the clean candidate.
    expected_seal = "a31c7ceaa2bba23a0d4cc6f8e702d98f5fe57bad5faced81fd7e4eac7880fee8"
    added = {**raw_sources, "mac/Sources/RenamedSwiftFrameFallback.swift": b"enum RenamedSwiftFrameFallback {}"}
    changed = dict(raw_sources)
    session = "mac/Sources/SuperconnectCore/Session.swift"
    changed[session] = changed[session].replace(
        b"rustSession?.frameOutbound", b"RenamedSwiftFrameFallback.encode", 1)
    if actual_seal != expected_seal or any(
            source_seal(candidate) == expected_seal for candidate in (added, changed)):
        raise SystemExit("mac_swift_production_source_seal_mismatch")
    adapters = {
        "mac/Sources/SuperconnectCore/FrameCodec.swift": ("RustWireRuntime.", 10, "enum FrameCodec", True),
        "mac/Sources/SuperconnectCore/InputCodec.swift": ("RustWireRuntime.", 2, "enum InputCodec", True),
        "mac/Sources/SuperconnectCore/VideoFrameMeta.swift": ("RustWireRuntime.", 3, "enum VideoFrameMeta", True),
        "mac/Sources/SuperconnectCore/CollaborationIntentResolver.swift": ("sc_collaboration_intent_resolve_v1(", 1, "enum CollaborationIntentResolver", True),
        "mac/Sources/SuperconnectProducer/ProducerLifecycle.swift": ("PortableSourceLifecycleRuntime()", 1, "struct ProducerLifecycle", True),
        "mac/Sources/SuperconnectCore/CoreWireFFI.swift": ("sc_frame_", 8, "enum RustWireRuntime", True),
        "mac/Sources/SuperconnectCore/PortableSourceLifecycleRuntime.swift": ("sc_source_lifecycle_", 5, "class PortableSourceLifecycleRuntime", True),
    }
    all_code = {path: swift_code(path.read_text(encoding="utf-8"))
                for path in (root / "mac/Sources").rglob("*.swift")}
    shadow = re.compile(r"\b(?:func|let|var)\s+sc_(?:frame|input|video_meta|collaboration_intent_resolve|source_lifecycle|capability_wire|auth_wire|secure_connection)_")
    if any(shadow.search(code) for code in all_code.values()):
        raise SystemExit("mac_swift_core_abi_shadow_present")
    reject_fixture(lambda value: (_ for _ in ()).throw(SystemExit()) if shadow.search(value) else None,
                   "func sc_frame_decode_renamed() {}", "mac_swift_core_abi_shadow_fixture_accepted")
    for relative, (call, count, owner, no_directives) in adapters.items():
        path, code = root / relative, all_code[root / relative]
        if (no_directives and re.search(r"#(?:if|elseif|else|endif)\b", code)) \
                or code.count(call) != count:
            raise SystemExit(f"mac_rust_adapter_authority_mismatch: {relative}")
        owners = [candidate for candidate, candidate_code in all_code.items() if owner in candidate_code]
        if owners != [path]:
            raise SystemExit(f"mac_rust_adapter_owner_mismatch: {owner}")
def receiver_progress_wire_authority():
    root = Path(__file__).resolve().parent.parent
    sources = {path: swift_code(path.read_text(encoding="utf-8"))
               for path in (root / "mac/Sources").rglob("*.swift")}
    owner = root / "mac/Sources/SuperconnectCore/CoreWireFFI.swift"
    control = root / "mac/Sources/SuperconnectCore/Session+ControlEnvelope.swift"
    session = root / "mac/Sources/SuperconnectCore/Session.swift"
    model = root / "mac/Sources/SuperconnectCore/ReceiverProgress.swift"
    symbol = "sc_receiver_progress_wire_decode_v1"
    route = "ReceiverProgress(wirePayload: payload)"
    def valid(values):
        owners = [path for path, code in values.items() if symbol in code]
        route_owners = [path for path, code in values.items() if route in code]
        handle_body = session_handle_control_body(values, control)
        declarations = "\n".join(values.values())
        return handle_body is not None and owners == [owner] \
            and len(re.findall(r"\b" + symbol + r"\s*\(", values[owner])) == 1 \
            and route_owners == [control] and values[control].count(route) == 1 \
            and handle_body.count(route) == 1 \
            and "ReceiverProgress(controlObject:" not in declarations \
            and "JSONSerialization" not in values[model] \
            and re.search(r"\b(?:func|let|var)\s+" + symbol + r"\b", declarations) is None
    if not valid(sources):
        raise SystemExit("mac_receiver_progress_wire_authority_mismatch")
    removed = dict(sources)
    removed[owner] = removed[owner].replace(symbol, "renamed_receiver_progress_decode", 1)
    if valid(removed):
        raise SystemExit("mac_receiver_progress_wire_authority_mutation_failed")
    relocated = dict(sources)
    relocated[control] = relocated[control].replace(route, "removed_receiver_progress_route", 1)
    relocated[session] += "\n" + route
    if valid(relocated):
        raise SystemExit("mac_receiver_progress_route_owner_mutation_failed")
    for kind, candidate in route_spoof_candidates(sources, control, route):
        if valid(candidate):
            raise SystemExit(f"mac_receiver_progress_route_{kind}_mutation_failed")
def media_recovery_wire_authority():
    root = Path(__file__).resolve().parent.parent
    sources = {path: swift_code(path.read_text(encoding="utf-8"))
               for path in (root / "mac/Sources").rglob("*.swift")}
    owner = root / "mac/Sources/SuperconnectCore/CoreWireFFI.swift"
    control = root / "mac/Sources/SuperconnectCore/Session+ControlEnvelope.swift"
    session = root / "mac/Sources/SuperconnectCore/Session.swift"
    commands = root / "mac/Sources/SuperconnectCore/Session+Commands.swift"
    model = root / "mac/Sources/SuperconnectCore/MediaRecoveryControl.swift"
    receiver = root / "mac/Sources/SuperconnectPrivateReverseSink/MacPrivateReceiverMediaControlCodec.swift"
    route = "MediaRecoveryControl(wirePayload: payload)"
    expected = {"sc_media_recovery_wire_encode_v1": 2,
                "sc_media_recovery_wire_decode_v1": 1}
    def valid(values):
        declarations = "\n".join(values.values())
        handle_body = session_handle_control_body(values, control)
        if handle_body is None:
            return False
        for symbol, count in expected.items():
            owners = [path for path, code in values.items() if symbol in code]
            if owners != [owner] or len(re.findall(r"\b" + symbol + r"\s*\(", values[owner])) != count:
                return False
            if re.search(r"\b(?:func|let|var)\s+" + symbol + r"\b", declarations):
                return False
        route_owners = [path for path, code in values.items() if route in code]
        return route_owners == [control] and values[control].count(route) == 1 \
            and handle_body.count(route) == 1 \
            and values[commands].count("MediaRecoveryControl(type: .anchor, identity: identity).wirePayload") == 1 \
            and values[receiver].count("MediaRecoveryControl(wirePayload: payload, expected: .anchor)") == 1 \
            and "streamGenerationHi" not in values[model] and "CFGetTypeID" not in values[model]
    if not valid(sources):
        raise SystemExit("mac_media_recovery_wire_authority_mismatch")
    for symbol in expected:
        removed = dict(sources)
        removed[owner] = removed[owner].replace(symbol, "renamed_media_recovery_wire", 1)
        if valid(removed):
            raise SystemExit(f"mac_media_recovery_wire_authority_mutation_failed: {symbol}")
    relocated = dict(sources)
    relocated[control] = relocated[control].replace(route, "removed_media_recovery_route", 1)
    relocated[session] += "\n" + route
    if valid(relocated):
        raise SystemExit("mac_media_recovery_route_owner_mutation_failed")
    for kind, candidate in route_spoof_candidates(sources, control, route):
        if valid(candidate):
            raise SystemExit(f"mac_media_recovery_route_{kind}_mutation_failed")
codec_authority()
if sys.argv[1:] == ["--codec-only"]:
    print("ok: Mac capability codecs call six canonical Rust ABIs without Swift parser shadows")
    raise SystemExit(0)
adapter_authority()
record_authority(Path(__file__).resolve().parent.parent, swift_code)
receiver_progress_wire_authority()
media_recovery_wire_authority()
session_control_route_authority(Path(__file__).resolve().parent.parent, swift_code)
def targets_from_data(package, label, product_root=None):
    names = [target["name"] for target in package["targets"]]
    if len(names) != len(set(names)):
        raise SystemExit(f"{label}_duplicate_target_name")
    targets = {target["name"]: target for target in package["targets"]}
    if product_root is not None:
        products = [product for product in package.get("products", [])
                    if product.get("name") == product_root]
        if len(products) != 1 or "executable" not in products[0].get("type", {}) \
                or products[0].get("targets") != [product_root] \
                or targets.get(product_root, {}).get("type") != "executable":
            raise SystemExit(f"{label}_executable_product_root_mismatch")
    graph = {}
    for target in package["targets"]:
        dependencies = direct_dependencies(target)
        conditional = [name for name, condition in dependencies
                       if name in targets and condition is not None]
        if conditional:
            raise SystemExit(f"{label}_{target['name']}_conditional_internal_dependency")
        dependencies = [name for name, _ in dependencies]
        graph[target["name"]] = dependencies
    return targets, graph
def targets_from(path, label, product_root):
    with open(path, encoding="utf-8") as source:
        return targets_from_data(json.load(source), label, product_root)
def direct_dependencies(target):
    values = [next((dependency[key] for key in ("byName", "target", "product")
                    if key in dependency), None)
              for dependency in target.get("dependencies", [])]
    return [(value[0], value[1]) for value in values if value]
def closure(graph, root):
    if root not in graph:
        raise SystemExit(f"composition_root_missing: {root}")
    found = set()
    pending = [root]
    while pending:
        name = pending.pop()
        if name in found:
            continue
        found.add(name)
        pending.extend(dependency for dependency in graph.get(name, []) if dependency in graph)
    return found
def swift_defines(target):
    settings = [setting for setting in target.get("settings", [])
                if setting.get("tool") == "swift"]
    return [(setting["kind"]["define"]["_0"], setting.get("condition"))
            for setting in settings if "define" in setting.get("kind", {})]
def require_core_linker(label, core):
    settings = core.get("settings", [])
    library = [setting for setting in settings if setting.get("tool") == "linker"
               and setting.get("kind", {}).get("linkedLibrary", {}).get("_0")
               == "superconnect_core"]
    search = [setting for setting in settings if setting.get("tool") == "linker"
              and setting.get("kind", {}).get("unsafeFlags", {}).get("_0", [])[:1]
              == ["-L"]]
    if len(library) != 1 or library[0].get("condition") is not None:
        raise SystemExit(f"{label}_core_unconditional_rust_library_missing")
    if len(search) != 1 or search[0].get("condition") is not None \
            or len(search[0]["kind"]["unsafeFlags"]["_0"]) != 2:
        raise SystemExit(f"{label}_core_unconditional_rust_search_path_missing")
def producer_lifecycle_authority(tests_path, label):
    source = Path(tests_path).read_text(encoding="utf-8")
    if re.search(r"^\s*#(?:if|elseif|else|endif)\b|\\#*\(", source, re.M):
        raise SystemExit(f"{label}_conditional_product_test_present")
    code = swift_code(source)
    owners = list(re.finditer(
        r"\bfinal\s+class\s+ProducerLifecycleTests\s*:\s*XCTestCase\s*\{", code))
    if len(owners) != 1:
        raise SystemExit(f"{label}_product_test_owner_not_unique")
    start, depth = owners[0].end(), 1
    for end in range(start, len(code)):
        depth += (code[end] == "{") - (code[end] == "}")
        if depth == 0:
            break
    expected_tests = ["testStopSuppressesInterleavedCaptureHeartbeatAndEncoderCallbacks",
                      "testConcurrentAndRepeatedStopDrainsEncoderAndHeartbeatOnce",
                      "testOldGenerationCallbacksCannotMutateRestartedProducer"]
    if re.findall(r"^\s+func (test\w+)\s*\(", code[start:end], re.M) != expected_tests:
        raise SystemExit(f"{label}_product_tests_mismatch")
standard_path, standard_root = sys.argv[1:]
standard_targets, standard_graph = targets_from(standard_path, "standard", standard_root)
with open(standard_path, encoding="utf-8") as source:
    standard_package = json.load(source)
producer_lifecycle_authority(Path(__file__).resolve().parent.parent /
                             "mac/Tests/SuperconnectConsumerTests/ProducerLifecycleTests.swift",
                             "mac_source_lifecycle")
def reject_manifest(candidate, label):
    try:
        targets_from_data(candidate, label, standard_root)
    except SystemExit:
        return
    raise SystemExit(f"mac_source_closure_{label}_fixture_accepted")
duplicate = copy.deepcopy(standard_package)
duplicate["targets"].append(copy.deepcopy(duplicate["targets"][0]))
reject_manifest(duplicate, "duplicate_target")
conditional = copy.deepcopy(standard_package)
app = next(target for target in conditional["targets"] if target["name"] == standard_root)
edge = next(dependency for dependency in app["dependencies"]
            if dependency.get("byName", [None])[0] == "SuperconnectPrivateUdp")
edge["byName"][1] = {"platformNames": ["linux"]}
reject_manifest(conditional, "conditional_edge")
wrong_product = copy.deepcopy(standard_package)
product = next(item for item in wrong_product["products"] if item["name"] == standard_root)
product["targets"] = ["superconnect-app-standard-composition"]
reject_manifest(wrong_product, "wrong_product_target")
missing_target = copy.deepcopy(standard_package)
next(item for item in missing_target["products"]
     if item["name"] == standard_root)["targets"] = []
reject_manifest(missing_target, "missing_product_target")
standard = closure(standard_graph, standard_root)
root = Path(__file__).resolve().parent.parent
rust_guard_paths = [root / "mac/Package.swift"]
rust_guard_paths.extend((root / "mac/Sources").rglob("*.swift"))
rust_guard_paths.extend((root / "mac/Tests").rglob("*.swift"))
if any("SC_RUST_WIRE_ACTIVE" in path.read_text(encoding="utf-8")
       for path in rust_guard_paths):
    raise SystemExit("mac_redundant_rust_wire_active_guard_present")
legacy_product_tokens = ("SC_FREE_GUI_COMPOSITION", "SC_VIP_GUI_COMPOSITION",
                         "SC_DEV_ENTITLEMENT", "superconnect-app-free",
                         "superconnect-app-vip")
if any(token in path.read_text(encoding="utf-8")
       for path in rust_guard_paths for token in legacy_product_tokens):
    raise SystemExit("mac_legacy_product_or_entitlement_guard_present")
oracle_paths = (
    root / "mac/Sources/SuperconnectCore/Compatibility/SwiftWireCompatibilityOracle.swift",
    root / "mac/Sources/SuperconnectCore/Compatibility/CollaborationIntentCompatibilityOracle.swift",
    root / "mac/Sources/SuperconnectProducer/Compatibility/ProducerLifecycleCompatibilityOracle.swift",
    root / "mac/Tests/SuperconnectCoreTests/WireCompatibilityOracleTests.swift",
)
for path in oracle_paths:
    if path.exists():
        raise SystemExit(f"mac_swift_compatibility_oracle_present: {path}")

oracle_targets = {
    "SuperconnectSwiftWireCompatibilityOracle",
    "SuperconnectSwiftIntentCompatibilityOracle",
}
present_oracles = oracle_targets.intersection(standard_targets)
if present_oracles:
    raise SystemExit(f"standard_manifest_contains_oracle_targets: {sorted(present_oracles)}")
required_targets = (standard_root, "SuperconnectCore", "SuperconnectProducer", "SuperconnectCoreTests")
for target_name in required_targets:
    defines = swift_defines(standard_targets[target_name])
    if any(name == "SC_RUST_WIRE_ACTIVE" for name, _ in defines):
        raise SystemExit(f"standard_{target_name}_redundant_rust_wire_active_define")
    dependencies = direct_dependencies(standard_targets[target_name])
    if dependencies.count(("SuperconnectCoreFFI", None)) != 1:
        raise SystemExit(f"standard_{target_name}_missing_direct_core_ffi_dependency")
standard_defines = swift_defines(standard_targets[standard_root])
if standard_defines.count(("SC_STANDARD_GUI_COMPOSITION", None)) != 1:
    raise SystemExit("standard_product_marker_define_missing")
if standard_defines.count(("SC_MAC_PRIVATE_RECEIVER", None)) != 1:
    raise SystemExit("standard_receiver_composition_define_missing")
if "SuperconnectCoreFFI" not in standard:
    raise SystemExit("standard_product_closure_missing_core_ffi")
require_core_linker("standard", standard_targets["SuperconnectCore"])
expected_standard = {
    standard_root, "CGVirtualDisplayPrivate", "SuperconnectAppStandardComposition",
    "SuperconnectBaselineEntitlement", "SuperconnectCommercialFFI", "SuperconnectMacCommercial",
    "SuperconnectCore", "SuperconnectCoreFFI",
    "SuperconnectDesignSystem", "SuperconnectMacPlatform", "SuperconnectPrivateMirrorPrimary",
    "SuperconnectPrivateReverseSink", "SuperconnectPrivateUdp", "SuperconnectProducer",
}
runtime_target = "SuperconnectCommercialRuntimeFFI"
runtime_dependencies = direct_dependencies(standard_targets["SuperconnectMacCommercial"])
if runtime_target in standard_targets:
    runtime_definition = standard_targets[runtime_target]
    if runtime_definition.get("type") != "regular" \
            or runtime_definition.get("path") != "Sources/SuperconnectCommercialRuntimeFFI" \
            or runtime_definition.get("dependencies"):
        raise SystemExit("standard_commercial_runtime_target_definition_mismatch")
    if runtime_dependencies.count((runtime_target, None)) != 1:
        raise SystemExit("standard_commercial_runtime_dependency_mismatch")
    expected_standard.add(runtime_target)
elif runtime_target in {name for name, _ in runtime_dependencies}:
    raise SystemExit("standard_commercial_runtime_dependency_without_target")
if standard != expected_standard:
    raise SystemExit(f"standard_dependency_closure_mismatch: {sorted(standard)}")
if "SuperconnectPrivateReverseSink" not in standard:
    raise SystemExit("standard_product_closure_missing_secure_receiver")

print("ok: sole Standard Mac graph requires CoreFFI plus commercial verifier without local activation switches")
print("ok: all Swift wire, intent and source lifecycle compatibility oracles are absent")
print("ok: Standard includes source plus all-device-gated secure receiver composition")
