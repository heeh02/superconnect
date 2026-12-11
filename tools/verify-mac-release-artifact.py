#!/usr/bin/env python3
"""Reinspect one bound, notarized Mac Standard app with fixed production tools."""

from __future__ import annotations

import argparse
import contextlib
import json
import os
import re
import shlex
import shutil
import sys
import tempfile
from pathlib import Path
from typing import Optional, Protocol, Sequence

from mac_release_manifest import (
    MacReleaseManifestError,
    OfficialMacArtifactVerifier,
    load_product_identities,
)


ROOT = Path(__file__).resolve().parent.parent
SYSTEM_XCRUN = Path("/usr/bin/xcrun")
SOURCE_SHA_RE = re.compile(r"^[0-9a-f]{40}$")
SHA256_RE = re.compile(r"^[0-9a-f]{64}$")
FORBIDDEN_ENVIRONMENT = {
    "DEVELOPER_DIR",
    "PYTHONHOME",
    "PYTHONPATH",
    "SDKROOT",
    "SC_ARCH_BIN",
    "SC_CODESIGN_BIN",
    "SC_DEVELOPER_DIR",
    "SC_LIPO_BIN",
    "SC_MAC_BEHAVIOR_ARCHITECTURE",
    "SC_MAC_BEHAVIOR_CHECKER",
    "SC_MAC_RELEASE_IDENTITY_FIXTURE_SENTINEL",
    "SC_PLIST_BUDDY",
    "SC_PYTHON3",
    "SC_SHASUM_BIN",
    "SC_XCRUN_BIN",
    "TOOLCHAINS",
}


class MacArtifactInspector(Protocol):
    def inspect(
        self, app: Path, source_git_sha: str, *, canonical_name: bool
    ) -> dict[str, object]: ...


def reject_environment() -> None:
    unsafe = sorted(
        name
        for name, value in os.environ.items()
        if value and (name in FORBIDDEN_ENVIRONMENT or name.startswith(("DYLD_", "LD_")))
    )
    if unsafe:
        raise MacReleaseManifestError(
            "environment", "tool or loader overrides are forbidden: " + ",".join(unsafe)
        )


def official_inspector(
    expected_signer_sha256: str, stapler_adapter: Path
) -> OfficialMacArtifactVerifier:
    return OfficialMacArtifactVerifier(
        load_product_identities(ROOT / "mac/app/product-identities.conf"),
        ROOT / "tools/check-mac-release-identities.sh",
        Path("/usr/bin/codesign"),
        Path("/usr/sbin/spctl"),
        stapler_adapter,
        expected_signer_sha256,
    )


@contextlib.contextmanager
def fixed_stapler_adapter(xcrun: Path = SYSTEM_XCRUN):
    directory = Path(tempfile.mkdtemp(prefix="sc-fixed-stapler-"))
    adapter = directory / "stapler"
    try:
        adapter.write_text(
            "#!/bin/sh\n"
            "set -eu\n"
            "exec %s stapler \"$@\"\n" % shlex.quote(str(xcrun)),
            encoding="utf-8",
        )
        adapter.chmod(0o700)
        yield adapter
    finally:
        shutil.rmtree(directory, ignore_errors=True)


def inspect_bound_artifact(
    artifact: Path,
    source_sha: str,
    expected_signer_sha256: str,
    *,
    inspector: Optional[MacArtifactInspector] = None,
) -> dict[str, object]:
    if not SOURCE_SHA_RE.fullmatch(source_sha):
        raise MacReleaseManifestError("source-sha", "expected one lowercase Git SHA-1")
    if not SHA256_RE.fullmatch(expected_signer_sha256):
        raise MacReleaseManifestError("signer-pin", "expected one lowercase SHA-256")
    reject_environment()
    # Release manifests bind the app below a content-addressed name, not Superconnect.app.
    if inspector is not None:
        identity = inspector.inspect(artifact, source_sha, canonical_name=False)
    else:
        with fixed_stapler_adapter() as adapter:
            identity = official_inspector(expected_signer_sha256, adapter).inspect(
                artifact, source_sha, canonical_name=False
            )
    digest = identity.get("sha256")
    expected_name = "superconnect-standard-%s.app" % digest
    if not isinstance(digest, str) or not SHA256_RE.fullmatch(digest) \
            or artifact.name != expected_name:
        raise MacReleaseManifestError(
            "bound-artifact", "Mac release app name must bind its inspected tree SHA-256"
        )
    return identity


def parse_args(argv: Sequence[str]) -> argparse.Namespace:
    parser = argparse.ArgumentParser(description=__doc__, allow_abbrev=False)
    parser.add_argument("--artifact", required=True, type=Path)
    parser.add_argument("--source-sha", required=True)
    parser.add_argument("--expected-signer-sha256", required=True)
    return parser.parse_args(argv)


def main(
    argv: Sequence[str], *, inspector: Optional[MacArtifactInspector] = None
) -> int:
    args = parse_args(argv)
    try:
        identity = inspect_bound_artifact(
            args.artifact,
            args.source_sha,
            args.expected_signer_sha256,
            inspector=inspector,
        )
    except (MacReleaseManifestError, OSError) as error:
        code = error.code if isinstance(error, MacReleaseManifestError) else "io"
        detail = error.detail if isinstance(error, MacReleaseManifestError) else str(error)
        print(
            "mac-release-artifact-invalid code=%s detail=%s" % (code, detail),
            file=sys.stderr,
        )
        return 1
    print(json.dumps(identity, ensure_ascii=False, sort_keys=True, separators=(",", ":")))
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
