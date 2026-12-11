#!/usr/bin/env python3
"""Manifest-only entrypoint for Android Core ABI product behavior collection."""

import sys

from android_core_abi_cli import main


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
