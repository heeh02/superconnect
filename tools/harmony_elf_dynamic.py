#!/usr/bin/env python3
"""Bounded ELF64 AArch64 DT_NEEDED parsing for final Harmony members."""

from __future__ import annotations

import struct
from pathlib import Path
from typing import BinaryIO, FrozenSet


ELF_HEADER_SIZE = 64
PROGRAM_HEADER_SIZE = 56
DYNAMIC_ENTRY_SIZE = 16
MAX_PROGRAM_HEADERS = 128
MAX_DYNAMIC_BYTES = 4 * 1024 * 1024
MAX_STRING_TABLE_BYTES = 16 * 1024 * 1024
PT_LOAD = 1
PT_DYNAMIC = 2
DT_NULL = 0
DT_NEEDED = 1
DT_STRTAB = 5
DT_STRSZ = 10


class HarmonyElfError(Exception):
    pass


def _invalid(detail: str) -> None:
    raise HarmonyElfError(detail)


def _bounded(offset: int, size: int, total: int, label: str) -> None:
    if offset < 0 or size < 0 or offset > total or size > total - offset:
        _invalid("%s exceeds the exact native member" % label)


def _read_at(source: BinaryIO, offset: int, size: int, total: int, label: str) -> bytes:
    _bounded(offset, size, total, label)
    try:
        source.seek(offset)
        value = source.read(size)
    except OSError as error:
        _invalid("%s read failed: %s" % (label, error))
    if len(value) != size:
        _invalid("%s is truncated" % label)
    return value


def _program_headers(source: BinaryIO, header: bytes, total: int):
    values = struct.unpack("<16sHHIQQQIHHHHHH", header)
    identity = values[0]
    if identity[:7] != b"\x7fELF\x02\x01\x01" or any(identity[7:]):
        _invalid("native member is not canonical ELF64 little-endian")
    elf_type, machine, version = values[1:4]
    program_offset = values[5]
    header_size, program_size, program_count = values[8:11]
    if (elf_type, machine, version) != (3, 183, 1):
        _invalid("native member must be AArch64 ET_DYN")
    if (
        header_size != ELF_HEADER_SIZE
        or program_size != PROGRAM_HEADER_SIZE
        or program_count < 1
        or program_count > MAX_PROGRAM_HEADERS
    ):
        _invalid("ELF program header description is invalid")
    table_size = program_size * program_count
    raw = _read_at(source, program_offset, table_size, total, "program header table")
    result = []
    for index in range(program_count):
        item = struct.unpack_from("<IIQQQQQQ", raw, index * program_size)
        segment_type, _flags, offset, address, _physical, file_size, memory_size, _align = item
        _bounded(offset, file_size, total, "program segment")
        if file_size > memory_size:
            _invalid("program segment file size exceeds memory size")
        result.append((segment_type, offset, address, file_size))
    return result


def _dynamic_values(source: BinaryIO, segment, total: int):
    _segment_type, offset, _address, size = segment
    if (
        size < DYNAMIC_ENTRY_SIZE
        or size > MAX_DYNAMIC_BYTES
        or size % DYNAMIC_ENTRY_SIZE != 0
    ):
        _invalid("PT_DYNAMIC size is invalid")
    raw = _read_at(source, offset, size, total, "PT_DYNAMIC")
    string_address = None
    string_size = None
    needed = []
    terminated = False
    for cursor in range(0, len(raw), DYNAMIC_ENTRY_SIZE):
        tag, value = struct.unpack_from("<qQ", raw, cursor)
        if terminated:
            if tag != DT_NULL or value != 0:
                _invalid("PT_DYNAMIC contains data after DT_NULL")
            continue
        if tag == DT_NULL:
            if value != 0:
                _invalid("DT_NULL value must be zero")
            terminated = True
        elif tag == DT_NEEDED:
            needed.append(value)
            if len(needed) > 1024:
                _invalid("too many DT_NEEDED entries")
        elif tag == DT_STRTAB:
            if string_address is not None:
                _invalid("duplicate DT_STRTAB")
            string_address = value
        elif tag == DT_STRSZ:
            if string_size is not None:
                _invalid("duplicate DT_STRSZ")
            string_size = value
    if not terminated or string_address is None or string_size is None:
        _invalid("PT_DYNAMIC omitted its string table or terminator")
    if string_size < 1 or string_size > MAX_STRING_TABLE_BYTES:
        _invalid("dynamic string table size is invalid")
    return string_address, string_size, needed


def _mapped_offset(loads, address: int, size: int, label: str) -> int:
    matches = []
    for _segment_type, offset, virtual, file_size in loads:
        if address >= virtual:
            relative = address - virtual
            if relative <= file_size and size <= file_size - relative:
                matches.append(offset + relative)
    if len(matches) != 1:
        _invalid("%s does not map to exactly one file-backed PT_LOAD" % label)
    return matches[0]


def needed_libraries(path: Path) -> FrozenSet[str]:
    candidate = Path(path)
    try:
        if candidate.is_symlink() or not candidate.is_file():
            _invalid("native member must be one regular non-symlink file")
        total = candidate.stat().st_size
        with candidate.open("rb") as source:
            header = _read_at(source, 0, ELF_HEADER_SIZE, total, "ELF header")
            segments = _program_headers(source, header, total)
            loads = [item for item in segments if item[0] == PT_LOAD]
            dynamics = [item for item in segments if item[0] == PT_DYNAMIC]
            if not loads or len(dynamics) != 1:
                _invalid("ELF requires file-backed PT_LOAD and one PT_DYNAMIC")
            dynamic = dynamics[0]
            if _mapped_offset(
                loads, dynamic[2], dynamic[3], "PT_DYNAMIC"
            ) != dynamic[1]:
                _invalid("PT_DYNAMIC file and virtual mappings disagree")
            address, size, offsets = _dynamic_values(source, dynamic, total)
            table_offset = _mapped_offset(loads, address, size, "DT_STRTAB")
            strings = _read_at(source, table_offset, size, total, "dynamic string table")
    except HarmonyElfError:
        raise
    except OSError as error:
        _invalid(str(error))
    if strings[0] != 0:
        _invalid("dynamic string table must start with NUL")
    names = []
    for offset in offsets:
        if offset < 1 or offset >= len(strings):
            _invalid("DT_NEEDED string offset is invalid")
        end = strings.find(b"\0", offset)
        if end < 0 or end == offset:
            _invalid("DT_NEEDED name is empty or unterminated")
        raw = strings[offset:end]
        if b"/" in raw or any(value < 0x21 or value > 0x7E for value in raw):
            _invalid("DT_NEEDED name is not one portable ASCII library name")
        names.append(raw.decode("ascii"))
    if len(names) != len(set(names)):
        _invalid("DT_NEEDED contains duplicate library names")
    return frozenset(names)


__all__ = ["HarmonyElfError", "needed_libraries"]
