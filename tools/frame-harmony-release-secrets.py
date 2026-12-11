#!/usr/bin/env python3
"""Frame two inherited password FDs for build-harmony-release stdin."""

from __future__ import annotations

import argparse
import io
import os
import sys
from typing import Sequence


MAX_SECRET_BYTES = 65536


def zeroize(value: bytearray) -> None:
    for index in range(len(value)):
        value[index] = 0


def read_secret(descriptor: int) -> bytearray:
    stream = io.FileIO(descriptor, "rb", closefd=False)
    result, buffer = bytearray(), bytearray(4096)
    success = False
    try:
        while True:
            count = stream.readinto(buffer)
            if not count:
                break
            result.extend(memoryview(buffer)[:count])
            if len(result) > MAX_SECRET_BYTES + 2:
                raise ValueError("secret too long")
        while result and result[-1] in (0x0A, 0x0D):
            result.pop()
        if (
            not result or result[0] in b" \t" or result[-1] in b" \t"
            or any(byte < 0x21 or byte > 0x7E for byte in result)
        ):
            raise ValueError("secret must be trimmed printable ASCII")
        success = True
        return result
    finally:
        zeroize(buffer)
        if not success:
            zeroize(result)


def write_all(descriptor: int, value: memoryview) -> None:
    while value:
        count = os.write(descriptor, value)
        if count < 1:
            raise OSError("write made no progress")
        value = value[count:]


def main(argv: Sequence[str]) -> int:
    store, key, framed = bytearray(), bytearray(), bytearray()
    descriptors: tuple[int, ...] = ()
    parser = argparse.ArgumentParser(description=__doc__, allow_abbrev=False)
    parser.add_argument("--store-fd", required=True, type=int)
    parser.add_argument("--key-fd", required=True, type=int)
    try:
        args = parser.parse_args(argv)
        if args.store_fd < 3 or args.key_fd < 3 or args.store_fd == args.key_fd:
            raise ValueError("expected two distinct inherited descriptors")
        descriptors = (args.store_fd, args.key_fd)
        store = read_secret(args.store_fd)
        key = read_secret(args.key_fd)
        framed.extend(len(store).to_bytes(4, "big")); framed.extend(store)
        framed.extend(len(key).to_bytes(4, "big")); framed.extend(key)
        write_all(1, memoryview(framed))
    except (OSError, ValueError) as error:
        print("harmony_secret_frame_invalid: %s" % error, file=sys.stderr)
        return 1
    finally:
        for descriptor in descriptors:
            try:
                os.close(descriptor)
            except OSError:
                pass
        for value in (store, key, framed):
            zeroize(value)
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
