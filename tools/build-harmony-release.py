#!/usr/bin/env python3
"""Build one clean-HEAD, local-bound Harmony release dossier without Store claims."""

from __future__ import annotations

import argparse
import os
import sys
from pathlib import Path
from typing import Sequence

from harmony_release_build.contracts import (
    BuildRequest, ReleaseBuildBlocked, ReleaseBuildError,
)
from harmony_release_build.orchestrator import build_harmony_release
from harmony_release_build.secretio import read_secret_pair

TOOLCHAIN_LOCK_AUTHORITY = "release/TOOLCHAINS.lock.json"


def parser() -> argparse.ArgumentParser:
    value = argparse.ArgumentParser(description=__doc__, allow_abbrev=False)
    value.add_argument("--repository", required=True, type=Path)
    value.add_argument("--source-sha", required=True)
    value.add_argument("--output-dir", required=True, type=Path)
    value.add_argument("--certificate", required=True, type=Path)
    value.add_argument("--provision", required=True, type=Path)
    value.add_argument("--store", required=True, type=Path)
    value.add_argument("--alias", required=True)
    value.add_argument("--expected-leaf-sha256", required=True)
    value.add_argument("--deveco", required=True, type=Path)
    value.add_argument("--dependency-cache", required=True, type=Path)
    value.add_argument("--hvigor-cache", required=True, type=Path)
    return value


def main(argv: Sequence[str]) -> int:
    forbidden_environment = any(
        name in os.environ
        for name in ("SC_HARMONY_STORE_PASSWORD", "SC_HARMONY_KEY_PASSWORD")
    )
    os.environ.pop("SC_HARMONY_STORE_PASSWORD", None)
    os.environ.pop("SC_HARMONY_KEY_PASSWORD", None)
    if forbidden_environment:
        print(
            "harmony_release_build_invalid: password environment is forbidden; use framed stdin",
            file=sys.stderr,
        )
        return 64
    if any("password" in token.lower() and token.startswith("--") for token in argv):
        print("harmony_release_build_invalid: password options are forbidden", file=sys.stderr)
        return 64
    try:
        args = parser().parse_args(argv)
    except SystemExit as error:
        return int(error.code)
    request = BuildRequest(
        source_sha=args.source_sha, output_dir=args.output_dir,
        certificate=args.certificate, provision=args.provision, store=args.store,
        alias=args.alias, expected_leaf_sha256=args.expected_leaf_sha256,
        deveco=args.deveco, dependency_cache=args.dependency_cache,
        hvigor_cache=args.hvigor_cache,
    )
    try:
        secrets = read_secret_pair(0)
    except ReleaseBuildError as error:
        print("harmony_release_build_invalid: %s" % error.code, file=sys.stderr)
        return 1
    try:
        os.close(0)
    except OSError:
        pass
    try:
        receipt = build_harmony_release(args.repository, request, secrets)
    except ReleaseBuildBlocked as error:
        print("harmony_release_build_blocked: %s" % error.code, file=sys.stderr)
        return 75
    except ReleaseBuildError as error:
        print("harmony_release_build_invalid: %s" % error.code, file=sys.stderr)
        return 1
    finally:
        secrets.zeroize()
    print(
        "harmony_release_local_bound_published output=%s source=%s classification=LOCAL_BOUND"
        % (request.output_dir, receipt["source"]["gitSha"])
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
