"""Read and own two framed ASCII passwords from stdin without environment or argv copies."""

from __future__ import annotations

import io
import os
from dataclasses import dataclass
from typing import BinaryIO

from harmony_release_build.contracts import reject


MAX_SECRET_BYTES = 65536


def _read_exact(stream: BinaryIO, length: int) -> bytearray:
    if length < 1 or length > MAX_SECRET_BYTES:
        reject("secret-frame-length")
    result = bytearray(length)
    view, offset = memoryview(result), 0
    while offset < length:
        count = stream.readinto(view[offset:])
        if not count:
            for index in range(len(result)):
                result[index] = 0
            reject("secret-frame-truncated")
        offset += count
    return result


def _length(stream: BinaryIO) -> int:
    raw = _read_exact(stream, 4)
    try:
        return int.from_bytes(raw, "big")
    finally:
        for index in range(len(raw)):
            raw[index] = 0


def _validate(value: bytearray) -> None:
    if (
        not value or value[0] in b" \t" or value[-1] in b" \t"
        or any(byte < 0x21 or byte > 0x7E for byte in value)
    ):
        reject("secret-must-be-trimmed-printable-ascii")


@dataclass
class SecretPair:
    store: bytearray
    key: bytearray

    def zeroize(self) -> None:
        for value in (self.store, self.key):
            for index in range(len(value)):
                value[index] = 0


def read_secret_pair(descriptor: int = 0) -> SecretPair:
    stream = io.FileIO(descriptor, "rb", closefd=False)
    store = _read_exact(stream, _length(stream))
    key = bytearray()
    try:
        key = _read_exact(stream, _length(stream))
        trailing = bytearray(1)
        try:
            if stream.readinto(trailing):
                reject("secret-frame-trailing-data")
        finally:
            trailing[0] = 0
        _validate(store)
        _validate(key)
        return SecretPair(store, key)
    except Exception:
        for value in (store, key):
            for index in range(len(value)):
                value[index] = 0
        raise


def frame_for_test(store: bytes, key: bytes) -> bytearray:
    result = bytearray()
    result.extend(len(store).to_bytes(4, "big"))
    result.extend(store)
    result.extend(len(key).to_bytes(4, "big"))
    result.extend(key)
    return result
