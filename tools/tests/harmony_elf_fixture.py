#!/usr/bin/env python3
"""Minimal ELF64 little-endian AArch64 fixtures for Harmony release tests."""

from __future__ import annotations

import struct


def elf64_aarch64(*needed: str) -> bytes:
    strings = bytearray(b"\0")
    offsets = []
    for name in needed:
        offsets.append(len(strings))
        strings.extend(name.encode("ascii") + b"\0")

    header_size = 64
    program_header_size = 56
    program_header_count = 2
    dynamic_offset = 0x100
    string_offset = 0x200
    base_address = 0x1000
    dynamic_entries = [
        (5, base_address + string_offset),
        (10, len(strings)),
        *((1, offset) for offset in offsets),
        (0, 0),
    ]
    dynamic = b"".join(
        struct.pack("<qQ", tag, value) for tag, value in dynamic_entries
    )
    size = string_offset + len(strings)
    value = bytearray(size)
    identity = b"\x7fELF\x02\x01\x01" + b"\0" * 9
    value[:header_size] = struct.pack(
        "<16sHHIQQQIHHHHHH",
        identity,
        3,
        183,
        1,
        0,
        header_size,
        0,
        0,
        header_size,
        program_header_size,
        program_header_count,
        0,
        0,
        0,
    )
    value[header_size:header_size + program_header_size] = struct.pack(
        "<IIQQQQQQ",
        1,
        5,
        0,
        base_address,
        base_address,
        size,
        size,
        0x1000,
    )
    second = header_size + program_header_size
    value[second:second + program_header_size] = struct.pack(
        "<IIQQQQQQ",
        2,
        6,
        dynamic_offset,
        base_address + dynamic_offset,
        base_address + dynamic_offset,
        len(dynamic),
        len(dynamic),
        8,
    )
    value[dynamic_offset:dynamic_offset + len(dynamic)] = dynamic
    value[string_offset:string_offset + len(strings)] = strings
    return bytes(value)


__all__ = ["elf64_aarch64"]
