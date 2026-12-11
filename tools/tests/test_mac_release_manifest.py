#!/usr/bin/env python3
"""Fail-closed tests for the notarized Mac Standard v2 release-base binder."""

from __future__ import annotations

import copy
import hashlib
import json
import plistlib
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools"))

from mac_release_manifest import (  # noqa: E402
    CAPABILITIES,
    MacReleaseManifestError,
    OfficialMacArtifactVerifier,
    bind_mac_release_base,
    load_product_identities,
    parse_args,
)
from release_manifest import hash_artifact  # noqa: E402
from release_source_provenance import (  # noqa: E402
    ReleaseSourceProvenanceError,
    _ReleaseSourceFixture,
)


class FakeVerifier:
    def __init__(self, *, mutate_bound: bool = False, signer: str = "a" * 64) -> None:
        self.mutate_bound = mutate_bound
        self.signer = signer
        self.calls: list[tuple[Path, bool]] = []

    def inspect(self, app: Path, source_git_sha: str, *, canonical_name: bool):
        self.calls.append((app, canonical_name))
        if self.mutate_bound and not canonical_name:
            (app / "Contents" / "mutation").write_text("changed\n", encoding="utf-8")
        return {
            "sha256": hash_artifact(app)[1],
            "bundleId": "com.superconnect.mac",
            "version": "1.0.0",
            "build": "1",
            "signerSha256": self.signer,
        }


class MacReleaseManifestTests(unittest.TestCase):
    def setUp(self) -> None:
        self.temporary = tempfile.TemporaryDirectory(prefix="sc-mac-standard-v2-")
        self.root = Path(self.temporary.name)
        self.release_set = self.root / "release-set"
        self.release_set.mkdir()
        self.base = {
            "release": {
                "id": "fixture-standard-release-1",
                "gitSha": "1" * 40,
                "dirty": False,
                "createdAtUtc": "2026-08-16T00:00:00Z",
                "version": "1.0.0",
                "build": "1",
            },
            "commercial": {
                "edition": "standard",
                "storefront": "appgallery",
                "salesModel": "paid-download",
                "currency": "CNY",
                "priceMinor": 600,
                "listingId": "superconnect-cn-standard",
            },
            "compatibility": {
                "companionCompatibilityId": "sc-core1-frame1-auth1-record1-cap1",
                "coreAbi": 1,
                "protocol": {
                    "frame": 1,
                    "auth": "SC-AUTH-v1",
                    "record": "SC-RECORD-v1",
                    "capability": 1,
                },
            },
            "artifacts": [],
        }
        self.base_path = self.release_set / "empty-base-v2.json"
        self.output = self.release_set / "mac-standard-base-v2.json"
        self.write_base()
        self.app = self.make_app()

    def tearDown(self) -> None:
        self.temporary.cleanup()

    def write_base(self) -> None:
        self.base_path.write_text(
            json.dumps(self.base, indent=2, sort_keys=True) + "\n", encoding="utf-8"
        )

    def make_app(self) -> Path:
        app = self.root / "Superconnect.app"
        executable = app / "Contents/MacOS/superconnect"
        executable.parent.mkdir(parents=True)
        executable.write_bytes(b"fixture executable\n")
        executable.chmod(0o755)
        with (app / "Contents/Info.plist").open("wb") as destination:
            plistlib.dump(
                {
                    "CFBundleName": "Superconnect",
                    "CFBundleDisplayName": "Superconnect",
                    "CFBundleExecutable": "superconnect",
                    "CFBundleIdentifier": "com.superconnect.mac",
                    "CFBundleShortVersionString": "1.0.0",
                    "CFBundleVersion": "1",
                    "SuperconnectEdition": "standard",
                    "SuperconnectReleaseRoles": ["sender"],
                    "SuperconnectReleaseCapabilities": CAPABILITIES,
                    "SuperconnectReleasePrivateMarkers": [],
                    "SuperconnectBuildGitCommit": "1" * 40,
                    "SuperconnectBuildGitDirty": False,
                },
                destination,
            )
        return app

    def bind(self, verifier=None, fixture=None):
        return bind_mac_release_base(
            self.base_path,
            self.app,
            self.output,
            FakeVerifier() if verifier is None else verifier,
            _source_fixture=_ReleaseSourceFixture("1" * 40) if fixture is None else fixture,
        )

    def test_one_standard_app_is_content_addressed_before_harmony_binding(self) -> None:
        verifier = FakeVerifier()
        document, _ = self.bind(verifier)
        self.assertEqual([(self.app, True), (self.release_set / document["artifacts"][0]["file"], False)], verifier.calls)
        artifact = document["artifacts"][0]
        self.assertEqual("standard", artifact["edition"])
        self.assertEqual(["sender"], artifact["roles"])
        self.assertEqual(CAPABILITIES, artifact["capabilities"])
        self.assertEqual(600, document["commercial"]["priceMinor"])
        self.assertRegex(artifact["file"], r"^artifacts/macos/superconnect-standard-[0-9a-f]{64}\.app$")
        bound = self.release_set / artifact["file"]
        self.assertEqual(hash_artifact(self.app), hash_artifact(bound))
        self.assertEqual(document, json.loads(self.output.read_text(encoding="utf-8")))

    def test_base_must_be_empty_current_and_clean(self) -> None:
        self.base["artifacts"] = [{}]
        self.write_base()
        with self.assertRaises(ReleaseSourceProvenanceError) as raised:
            self.bind()
        self.assertEqual("base-contains-platform", raised.exception.code)
        self.base["artifacts"] = []
        self.write_base()
        with self.assertRaises(ReleaseSourceProvenanceError) as raised:
            self.bind(fixture=_ReleaseSourceFixture("1" * 40, clean=False))
        self.assertEqual("source-dirty", raised.exception.code)

    def test_price_and_release_version_cannot_drift(self) -> None:
        self.base["commercial"]["priceMinor"] = 500
        self.write_base()
        with self.assertRaises(Exception) as raised:
            self.bind()
        self.assertEqual("commercial", raised.exception.code)
        self.base["commercial"]["priceMinor"] = 600
        self.base["release"]["build"] = "2"
        self.write_base()
        with self.assertRaises(MacReleaseManifestError) as raised:
            self.bind()
        self.assertEqual("version-build-mismatch", raised.exception.code)

    def test_mutated_bound_copy_is_rejected_and_not_published(self) -> None:
        with self.assertRaises(MacReleaseManifestError) as raised:
            self.bind(FakeVerifier(mutate_bound=True))
        self.assertEqual("bound-artifact", raised.exception.code)
        self.assertFalse(self.output.exists())
        self.assertEqual([], list((self.release_set / "artifacts/macos").glob("*.app")))

    def test_identity_config_is_standard_only(self) -> None:
        identities = load_product_identities(ROOT / "mac/app/product-identities.conf")
        self.assertEqual("com.superconnect.mac", identities["SC_MAC_STANDARD_BUNDLE_ID"])
        altered = self.root / "identities.conf"
        altered.write_text(
            (ROOT / "mac/app/product-identities.conf").read_text(encoding="utf-8")
            + "SC_MAC_FREE_BUNDLE_ID=com.superconnect.free\n",
            encoding="utf-8",
        )
        with self.assertRaises(MacReleaseManifestError) as raised:
            load_product_identities(altered)
        self.assertEqual("product-identities", raised.exception.code)

    def test_cli_rejects_retired_equals_and_duplicate_product_options(self) -> None:
        base = [
            "--base-draft", "base.json", "--standard-app", "Superconnect.app",
            "--output", "release.json", "--expected-signer-sha256", "a" * 64,
        ]
        self.assertEqual(Path("Superconnect.app"), parse_args(base).standard_app)
        for mutation in (
            base + ["--free-app", "Free.app"],
            ["--standard-app=Superconnect.app"] + base,
            base + ["--standard-app", "Other.app"],
        ):
            with self.assertRaises(SystemExit):
                parse_args(mutation)

    def test_official_verifier_rejects_adhoc_and_requires_pinned_developer_id(self) -> None:
        tools = self.root / "tools"
        tools.mkdir()
        identity = tools / "identity"
        identity.write_text("#!/bin/sh\nexit 0\n", encoding="utf-8")
        identity.chmod(0o755)
        codesign = tools / "codesign"
        codesign.write_text(
            "#!/bin/sh\n"
            "set -eu\n"
            "case \" $* \" in\n"
            "  *' --extract-certificates '*) printf cert > \"$3" + "0\" ;;\n"
            "  *' --verbose=4 '*) printf 'Authority=Developer ID Application: Fixture\\nTeamIdentifier=TEAM123\\nCodeDirectory v=20500 flags=0x10000(runtime) hashes=1+0 location=embedded\\nTimestamp=Aug 17, 2026 at 12:00:00\\nSignature size=1\\n' >&2 ;;\n"
            "esac\n",
            encoding="utf-8",
        )
        codesign.chmod(0o755)
        allow = tools / "allow"
        allow.write_text("#!/bin/sh\nexit 0\n", encoding="utf-8")
        allow.chmod(0o755)
        signer = hashlib.sha256(b"cert").hexdigest()
        verifier = OfficialMacArtifactVerifier(
            load_product_identities(ROOT / "mac/app/product-identities.conf"),
            identity,
            codesign,
            allow,
            allow,
            signer,
        )
        inspected = verifier.inspect(self.app, "1" * 40, canonical_name=True)
        self.assertEqual(signer, inspected["signerSha256"])
        with self.assertRaises(MacReleaseManifestError) as raised:
            OfficialMacArtifactVerifier(
                verifier.identities, identity, codesign, allow, allow, "b" * 64
            ).inspect(self.app, "1" * 40, canonical_name=True)
        self.assertEqual("signer-pin", raised.exception.code)
        canonical = codesign.read_text(encoding="utf-8")
        for token in (
            "CodeDirectory v=20500 flags=0x10000(runtime) hashes=1+0 location=embedded\\n",
            "Timestamp=Aug 17, 2026 at 12:00:00\\n",
        ):
            codesign.write_text(canonical.replace(token, ""), encoding="utf-8")
            with self.assertRaises(MacReleaseManifestError) as raised:
                verifier.inspect(self.app, "1" * 40, canonical_name=True)
            self.assertEqual("developer-id", raised.exception.code)
        text = canonical.replace(
            "Authority=Developer ID Application: Fixture", "Signature=adhoc"
        )
        codesign.write_text(text, encoding="utf-8")
        with self.assertRaises(MacReleaseManifestError) as raised:
            verifier.inspect(self.app, "1" * 40, canonical_name=True)
        self.assertEqual("developer-id", raised.exception.code)


if __name__ == "__main__":
    unittest.main()
