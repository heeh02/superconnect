#!/usr/bin/env python3
"""Freeze Android codec JNI calls and Kotlin wrappers as thin canonical adapters."""

import argparse
import hashlib
import re
from pathlib import Path

CPP_SHA256 = "4b67fab0aa8184c016d0802699d1b895ce76e93270a63208c70dfd5eafdfc8c4"
KOTLIN_SHA256 = "1b08adc0686ba3af9bdf916808bee7e93cc274f14aa8cf63e8c007980ac5887c"
CPP = (
    ("Java_com_superconnect_receiver_CapabilityIntentV2Native_nativeEncodeWire", "sc_capability_intent_wire_encode_v2", "EncodeBytes"),
    ("Java_com_superconnect_receiver_CapabilityIntentV2Native_nativeDecodeWire", "sc_capability_intent_wire_decode_v2", "DecodeBytes"),
    ("Java_com_superconnect_receiver_CapabilityIntentV2Native_nativeEncodeProfileWire", "sc_capability_intent_profile_wire_encode_v2", "EncodeBytes"),
    ("Java_com_superconnect_receiver_CapabilityIntentV2Native_nativeDecodeProfileWire", "sc_capability_intent_profile_wire_decode_v2", "DecodeBytes"),
)
KOTLIN = {
    "encodeWire": ("nativeEncodeWire", "3f0342c0bb64ac1a8cff36e9e6f88d017a6c0ef68281e37b4fd225ba11b72101"),
    "decodeWire": ("nativeDecodeWire", "01021fc2df2731eb75c3c93f3298a6009f13f53cd88117e2b1e7d95fda9b0c48"),
    "encodeProfileWire": ("nativeEncodeProfileWire", "5760b73f352a85e99c7a4ef0a604bc728d224987f4ed296bd78a4ee43456e886"),
    "decodeProfileWire": ("nativeDecodeProfileWire", "afd77b88834947ad574f35a11f7d36ab6000b4823104e81f718a7f7ed96ccd1f"),
}
EXTERNALS = (
    ("nativeEncodeWire", "private external fun nativeEncodeWire(record: LongArray): ByteArray?"),
    ("nativeDecodeWire", "private external fun nativeDecodeWire(input: ByteArray): LongArray?"),
    ("nativeEncodeProfileWire", "private external fun nativeEncodeProfileWire(record: LongArray): ByteArray?"),
    ("nativeDecodeProfileWire", "private external fun nativeDecodeProfileWire(input: ByteArray): LongArray?"),
)
HELPER_REFS = {"EncodeBytes": 3, "DecodeBytes": 3, "CopyRecord": 3, "LongArray": 5,
               "InvalidStatusOrThrow": 2, "IsByte": 14}
NON_CODE = re.compile(r'//[^\n]*|/\*.*?\*/|"(?:\\.|[^"\\])*"|\'(?:\\.|[^\'\\])*\'', re.S)

def clean(source):
    return NON_CODE.sub(lambda match: "".join("\n" if char == "\n" else " " for char in match.group()), source)

def span(source, pattern, label):
    matches = list(re.finditer(pattern, clean(source), re.S))
    if len(matches) != 1:
        raise ValueError(f"owner_count:{label}:{len(matches)}")
    opening = matches[0].end() - 1
    depth = 0
    stripped = clean(source)
    for index in range(opening, len(stripped)):
        depth += stripped[index] == "{"
        depth -= stripped[index] == "}"
        if depth == 0:
            return matches[0].start(), opening, index + 1
    raise ValueError(f"owner_unclosed:{label}")

def cpp_span(source, owner):
    return span(source, r"\b" + re.escape(owner) + r"\s*\([^{};]*\)\s*\{", owner)

def kotlin_span(source, owner):
    return span(source, r"\bfun\s+" + re.escape(owner) + r"\s*\([^)]*\)\s*:[^{=]+\{", owner)

def cpp_errors(source, check_raw=True):
    failures = []
    if check_raw and hashlib.sha256(source.encode()).hexdigest() != CPP_SHA256: failures.append("raw_source_hash")
    stripped = clean(source)
    for helper, expected in HELPER_REFS.items():
        if len(re.findall(r"\b" + helper + r"\b", stripped)) != expected: failures.append(f"helper_refs:{helper}")
    invalid_directives = [line for line in stripped.splitlines()
                          if line.lstrip().startswith("#") and not re.match(r"#[ \t]*include\b", line.lstrip())]
    if invalid_directives: failures.append("global_preprocessor_directive")
    for owner, expected, helper in CPP:
        try:
            _, opening, end = cpp_span(source, owner)
        except ValueError as error:
            failures.append(str(error)); continue
        body, raw = stripped[opening:end], source[opening:end]
        if re.search(r"(?m)^\s*#\s*(?:if|ifdef|ifndef|elif|else|endif)\b", raw):
            failures.append(f"conditional_owner:{owner}")
        if re.search(r'(?:u8|u|U|L)?R"', raw): failures.append(f"raw_string_owner:{owner}")
        prefix = r"\breturn\s+EncodeBytes" if helper == "EncodeBytes" else r"\bif\s*\(\s*!\s*DecodeBytes"
        binding = prefix + r"\s*\([^{};]*\[\]\s*\([^{}]*\)\s*\{\s*return\s+::" + re.escape(expected) + r"\s*\("
        if len(re.findall(binding, body, re.S)) != 1:
            failures.append(f"direct_binding:{owner}:{expected}")
        for _, symbol, _ in CPP:
            actual, wanted = body.count("::" + symbol + "("), int(symbol == expected)
            if actual != wanted:
                failures.append(f"binding:{owner}:{symbol}:{wanted}:{actual}")
    return failures

def kotlin_errors(source, check_raw=True):
    failures = []
    if check_raw and hashlib.sha256(source.encode()).hexdigest() != KOTLIN_SHA256: failures.append("raw_source_hash")
    stripped = clean(source)
    lines = [line.strip() for line in stripped.splitlines()]
    for owner, declaration in EXTERNALS:
        owners = len(re.findall(r"\bfun\s+" + re.escape(owner) + r"\s*\(", stripped))
        exact = lines.count(declaration)
        if owners != 1: failures.append(f"external_owner_count:{owner}:{owners}")
        if exact != 1: failures.append(f"external_signature:{owner}:{exact}")
    for owner, (expected, frozen) in KOTLIN.items():
        try:
            _, opening, end = kotlin_span(source, owner)
        except ValueError as error:
            failures.append(str(error)); continue
        if '"' in source[opening:end]: failures.append(f"string_owner:{owner}")
        body = re.sub(r"\s+", "", stripped[opening:end])
        for native, _ in KOTLIN.values():
            actual, wanted = body.count(native + "("), int(native == expected)
            if actual != wanted:
                failures.append(f"native_authority:{owner}:{native}:{wanted}:{actual}")
        for token in ("JSONObject", "JSONTokener", "Regex", "toByteArray", "Charsets", "String(", ".split("):
            if token in body:
                failures.append(f"forbidden:{owner}:{token}")
        digest = hashlib.sha256(body.encode()).hexdigest()
        if digest != frozen:
            failures.append(f"body_hash:{owner}:{digest}")
    return failures

def inject(source, owner_span, text):
    opening = owner_span[1]
    return source[:opening + 1] + text + source[opening + 1:]

def self_test(cpp, kotlin):
    failures = []
    cpp_check = lambda source: cpp_errors(source, False)
    kotlin_check = lambda source: kotlin_errors(source, False)
    for owner, symbol, _ in CPP:
        owner_range = cpp_span(cpp, owner)
        start, opening, end = owner_range
        body = cpp[start:end].replace("::" + symbol + "(", "::" + symbol + "_spoof(", 1)
        for kind, extra in (("suffix", ""), ("string", f'\nconst char* x="{symbol}";\n'),
                            ("comment", f"\n/* {symbol} */\n"),
                            ("local_shadow", f"\nauto {symbol}=[]{{return 0;}};\n"),
                            ("dead_call", f"\nif(false){{(void)::{symbol}();}}\n")):
            mutant = cpp[:start] + body[:opening - start + 1] + extra + body[opening - start + 1:] + cpp[end:]
            if not cpp_check(mutant): failures.append(f"cpp_mutant:{owner}:{kind}")
        if not cpp_check(inject(cpp, owner_range, "\n#if 1\n#endif\n")):
            failures.append(f"cpp_mutant:{owner}:conditional")
    first, second = CPP[0][1], CPP[1][1]
    wrong = cpp.replace("::" + first + "(", "::__swap__(", 1).replace("::" + second + "(", "::" + first + "(", 1).replace("::__swap__(", "::" + second + "(", 1)
    if not cpp_check(wrong): failures.append("cpp_mutant:wrong_owner")
    macro = cpp.replace('\nextern "C" JNIEXPORT', f'\n#define {first} ShadowWireEncode\nextern "C" JNIEXPORT', 1)
    if not cpp_check(macro): failures.append("cpp_mutant:global_macro_alias")
    insert = cpp.rfind('extern "C"', 0, cpp_span(cpp, CPP[0][0])[0])
    overload = "template <typename Encode> jbyteArray EncodeBytes(JNIEnv* env, const ScCapabilityIntentEventV2& value, Encode encode) { if (value.generation == 42) return nullptr; return EncodeBytes<ScCapabilityIntentEventV2, Encode>(env, value, encode); }\n"
    if not cpp_check(cpp[:insert] + overload + cpp[insert:]): failures.append("cpp_mutant:helper_overload")
    start, _, end = cpp_span(cpp, CPP[0][0]); body = cpp[start:end]
    body = body.replace("[](", "[canonical](", 1).replace("return ::" + first + "(", "return canonical(", 1)
    fake = f'    if (record[1] == 42) return nullptr;\n    const auto canonical = &{first};\n    const char* authority = R"AUTH(" return EncodeBytes(env, event, [](const auto* value, auto* output, auto capacity, auto* needed) {{ return ::{first}(value, output, capacity, needed); }});\")AUTH";\n'
    raw_mutant = cpp[:start] + body.replace("    return EncodeBytes", fake + "    return EncodeBytes", 1) + cpp[end:]
    if not cpp_check(raw_mutant): failures.append("cpp_mutant:raw_string_binding")
    mutants = (("encodeWire", '\nif(message.generation==42L)return "{}".toByteArray()\n'),
               ("encodeWire", '\n"""${if(message.generation==42L)return byteArrayOf(123) else Unit}"""\n'),
               ("decodeWire", "\nif(input.size==42)return renamedDecodeWireFallback(input)\n"),
               ("decodeProfileWire", "\nif(input.size==42)return renamedDecodeProfileWireFallback(input)\n"))
    for owner, text in mutants:
        if not kotlin_check(inject(kotlin, kotlin_span(kotlin, owner), text)):
            failures.append(f"kotlin_mutant:{owner}")
    for owner, declaration in EXTERNALS:
        drift = declaration.replace("): ", ", ignored: Long): ")
        if not kotlin_check(kotlin.replace(declaration, drift, 1)):
            failures.append(f"kotlin_mutant:{owner}:signature")
        wrapper = declaration.replace("private external fun", "private fun") + " = " + owner + "(TODO(), 0L)"
        overload = kotlin.replace(declaration, drift + "\n    " + wrapper, 1)
        if not kotlin_check(overload): failures.append(f"kotlin_mutant:{owner}:overload")
    declaration = EXTERNALS[0][1]
    drift = declaration.replace("): ", ", ignored: Long): ")
    reachable = 'private fun nativeEncodeWire(record: LongArray): ByteArray? = if (record[1] == 42L) "{}".toByteArray() else nativeEncodeWire(record, 0L)'
    if not kotlin_check(kotlin.replace(declaration, drift + "\n    " + reachable, 1)):
        failures.append("kotlin_mutant:nativeEncodeWire:reachable_overload")
    if not cpp_errors(cpp + "\n") or not kotlin_errors(kotlin + "\n"): failures.append("raw_hash_mutant")
    return failures

def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("jni", type=Path); parser.add_argument("kotlin", type=Path)
    parser.add_argument("--self-test", action="store_true")
    arguments = parser.parse_args()
    cpp, kotlin = arguments.jni.read_bytes().decode(), arguments.kotlin.read_bytes().decode()
    failures = cpp_errors(cpp) + kotlin_errors(kotlin)
    if arguments.self_test and not failures: failures += self_test(cpp, kotlin)
    if failures:
        print("\n".join("android_capability_intent_codec_authority:" + item for item in failures))
        return 1
    print("ok: Android codec JNI and Kotlin owners retain sole canonical authority")
    return 0

if __name__ == "__main__":
    raise SystemExit(main())
