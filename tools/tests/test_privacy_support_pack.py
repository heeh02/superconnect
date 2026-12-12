#!/usr/bin/env python3
"""Failure-injection tests for the offline privacy/support submission pack."""

from __future__ import annotations

import json
import re
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools"))

from privacy_support_pack import (  # noqa: E402
    BASE_PLACEHOLDER,
    CONTENT_FILES,
    EMAIL_PLACEHOLDER,
    MANIFEST_NAME,
    PackError,
    TEMPLATE_ROOT,
    build_manifest,
    generate_pack,
    validate_pack,
)


BASE_URL = "https://legal.superconnect.app/releases/standard/"
SUPPORT_EMAIL = "support@superconnect.app"


class PrivacySupportPackTests(unittest.TestCase):
    def setUp(self) -> None:
        self.temporary = tempfile.TemporaryDirectory(prefix="sc-privacy-support-")
        self.root = Path(self.temporary.name)

    def tearDown(self) -> None:
        self.temporary.cleanup()

    def copy_template(self, name: str) -> Path:
        destination = self.root / name
        shutil.copytree(TEMPLATE_ROOT, destination)
        return destination

    def generate_ready(self, name: str = "ready") -> Path:
        destination = self.root / name
        manifest = generate_pack(destination, BASE_URL, SUPPORT_EMAIL)
        self.assertEqual(manifest["status"], "OFFLINE_READY")
        self.assertEqual(manifest["generator"], {
            "name": "superconnect-privacy-support-pack", "version": 4,
        })
        return destination

    def rewrite_manifest(self, pack: Path, status: str = "OFFLINE_READY") -> None:
        manifest = build_manifest(
            status,
            pack,
            BASE_URL if status == "OFFLINE_READY" else None,
            SUPPORT_EMAIL if status == "OFFLINE_READY" else None,
        )
        (pack / MANIFEST_NAME).write_text(
            json.dumps(manifest, ensure_ascii=False, indent=2, sort_keys=True) + "\n",
            encoding="utf-8",
        )

    def replace(self, pack: Path, relative: str, old: str, new: str) -> None:
        path = pack / relative
        body = path.read_text(encoding="utf-8")
        self.assertIn(old, body)
        path.write_text(body.replace(old, new), encoding="utf-8")

    def tree(self, pack: Path) -> dict[str, bytes]:
        return {
            path.relative_to(pack).as_posix(): path.read_bytes()
            for path in sorted(pack.rglob("*")) if path.is_file()
        }

    def assert_code(self, code: str, action) -> None:
        with self.assertRaises(PackError) as caught:
            action()
        self.assertEqual(caught.exception.code, code)

    def test_committed_template_is_valid_but_not_ready(self) -> None:
        manifest = validate_pack(TEMPLATE_ROOT)
        self.assertEqual(manifest["status"], "TEMPLATE")
        self.assertEqual(manifest["publication"]["baseUrl"], BASE_PLACEHOLDER)
        self.assertEqual(manifest["publication"]["supportEmail"], EMAIL_PLACEHOLDER)
        self.assert_code("manifest:not-offline-ready", lambda: validate_pack(TEMPLATE_ROOT, True))

    def test_no_inputs_can_only_generate_template(self) -> None:
        destination = self.root / "template-copy"
        manifest = generate_pack(destination)
        self.assertEqual(manifest["status"], "TEMPLATE")
        self.assertEqual(self.tree(destination), self.tree(TEMPLATE_ROOT))
        self.assert_code("manifest:not-offline-ready", lambda: validate_pack(destination, True))

    def test_ready_generation_is_deterministic_and_offline_scoped(self) -> None:
        first = self.generate_ready("first")
        second = self.generate_ready("second")
        self.assertEqual(self.tree(first), self.tree(second))
        manifest = validate_pack(first, require_offline_ready=True)
        self.assertEqual([entry["path"] for entry in manifest["sources"]], [
            "LICENSE", "docs/PRIVACY.md", "docs/SUPPORT.md",
        ])
        self.assertEqual(manifest["publication"], {
            "baseUrl": BASE_URL,
            "privacyUrl": BASE_URL + "privacy/",
            "productUrl": BASE_URL,
            "supportEmail": SUPPORT_EMAIL,
            "supportUrl": BASE_URL + "support/",
            "termsUrl": BASE_URL + "terms/",
        })
        self.assertEqual(manifest["readiness"], {
            "emailResponse": "NOT_EXECUTED",
            "publicReachability": "NOT_EXECUTED",
            "scope": "offline-static-content",
        })
        for relative in CONTENT_FILES:
            body = (first / relative).read_text(encoding="utf-8")
            self.assertNotIn(BASE_PLACEHOLDER, body)
            self.assertNotIn(EMAIL_PLACEHOLDER, body)

    def test_free_release_preserves_accurate_download_scope(self) -> None:
        pack = self.generate_ready("public-pages")
        self.assertEqual(set(CONTENT_FILES), {
            "assets/favicon.svg", "assets/site-v4.css", "index.html",
            "privacy/index.html", "support/index.html", "terms/index.html",
            "robots.txt", "sitemap.xml",
        })
        manifest = validate_pack(pack, True)
        self.assertEqual(manifest["scope"], {
            "distribution": "free-open-source", "projectLicense": "MIT",
            "preview": "v0.3.0-preview.3",
            "previewPlatforms": ["windows-x64", "android-arm64"],
            "deviceValidation": "PENDING",
        })
        for page in ("index.html", "support/index.html"):
            body = (pack / page).read_text(encoding="utf-8")
            for version in ("v0.2.2", "v0.3.0-preview.3"):
                self.assertIn("https://github.com/heeh02/superconnect/releases/tag/" + version, body)
            for text in ("Windows x64", "Android arm64", "未签名", "Debug 签名",
                         "仍待真机验证", "历史版本 v0.2.2", "不要关闭 Gatekeeper"):
                self.assertIn(text, body)
        for page in CONTENT_FILES:
            body = (pack / page).read_text(encoding="utf-8")
            self.assertNotRegex(body, r"(?:account/delete|refunds/|/checkout|¥\d|购买|激活码)")
        self.assertIn("MIT 许可证", (pack / "terms/index.html").read_text(encoding="utf-8"))

    def test_product_page_projects_shared_warm_theme_and_truthful_download_states(self) -> None:
        product = (TEMPLATE_ROOT / "index.html").read_text(encoding="utf-8")
        css = (TEMPLATE_ROOT / "assets/site-v4.css").read_text(encoding="utf-8")
        tokens = json.loads((ROOT / "ui/theme-tokens.json").read_text(encoding="utf-8"))["colors"]
        for value in (tokens["accentLight"], tokens["canvasLight"], tokens["surfaceLight"],
                      tokens["textPrimaryLight"], tokens["textSecondaryLight"]):
            self.assertIn(value.lower(), css.lower())
        for text in ("免费开源", "把这一屏", "连接步骤", "支持平台", "配对和隐私",
                     "Windows x64", "Android arm64", "Linux / WSL", "HarmonyOS", "macOS", "iPadOS"):
            self.assertIn(text, product)
        for internal_copy in ("能力矩阵", "真机验收", "deferred", "MediaProjection"):
            self.assertNotIn(internal_copy, product)
        self.assertIn("prefers-reduced-motion", css)
        self.assertIn("@keyframes signal-travel", css)
        self.assertIn("@keyframes phone-float", css)
        self.assertIn("backdrop-filter: blur", css)
        self.assertIn(".reveal { opacity: 1 !important; transform: none !important; }", css)
        self.assertIn('rel="icon" href="assets/favicon.svg"', product)
        self.assertIn('__SC_PUBLIC_BASE_URL__sitemap.xml',
                      (TEMPLATE_ROOT / "robots.txt").read_text(encoding="utf-8"))
        self.assertIn('<url><loc>__SC_PUBLIC_BASE_URL__support/</loc></url>',
                      (TEMPLATE_ROOT / "sitemap.xml").read_text(encoding="utf-8"))
        self.assertNotIn("<script", product.lower())

    def test_product_navigation_and_faq_are_usable_without_scripts(self) -> None:
        pack = self.generate_ready("navigation")
        product = (pack / "index.html").read_text(encoding="utf-8")
        for anchor in ("preview", "features", "how-it-works", "platforms", "faq"):
            self.assertIn('href="#%s"' % anchor, product)
            self.assertIn('id="%s"' % anchor, product)
        platforms = re.findall(r'data-platform="([a-z]+)"', product)
        self.assertEqual(
            ["windows", "android", "linux", "macos", "harmonyos", "ipados"],
            platforms,
        )
        self.assertIn("<details>", product)
        self.assertNotIn('data-route=', product)
        self.replace(pack, "index.html", 'href="#preview"', 'href="#missing-preview"')
        self.rewrite_manifest(pack)
        self.assert_code("index.html:fragment-target", lambda: validate_pack(pack, True))

    def test_partial_or_non_https_publication_inputs_fail(self) -> None:
        self.assert_code(
            "publication-inputs-must-be-paired",
            lambda: generate_pack(self.root / "missing-email", BASE_URL, None),
        )
        self.assert_code(
            "publication-inputs-must-be-paired",
            lambda: generate_pack(self.root / "missing-url", None, SUPPORT_EMAIL),
        )
        self.assert_code(
            "base-url",
            lambda: generate_pack(
                self.root / "http", "http://legal.superconnect.app/", SUPPORT_EMAIL
            ),
        )
        self.assert_code(
            "base-url",
            lambda: generate_pack(
                self.root / "example-url", "https://support.example.org/", SUPPORT_EMAIL
            ),
        )
        self.assert_code(
            "support-email",
            lambda: generate_pack(self.root / "placeholder-email", BASE_URL, "support@example.com"),
        )

    def test_browser_ip_aliases_multicast_and_invalid_mailboxes_fail(self) -> None:
        for index, base_url in enumerate((
            "https://0177.0.0.1/",
            "https://[invalid/",
            "https://@superconnect.app/",
            "https://superconnect.app:/",
            "https://releases.superconnect.app/?",
            "https://releases.\tsuperconnect.app/",
            "https://127.1/",
            "https://0x7f.0.0.1/",
            "https://224.0.0.1/",
            "https://legal.superconnect.app/ghs_ABCDEFGHIJKLMNOPQRSTUVWXYZ/",
        )):
            with self.subTest(base_url=base_url):
                self.assert_code(
                    "base-url",
                    lambda base_url=base_url, index=index: generate_pack(
                        self.root / ("alias-%d" % index), base_url, SUPPORT_EMAIL
                    ),
                )
        for index, email in enumerate((
            ".lead@superconnect.app",
            "trail.@superconnect.app",
            "a..b@superconnect.app",
            "support?subject=x@superconnect.app",
            "support%0a@superconnect.app",
            "support#x@superconnect.app",
            "support&x@superconnect.app",
            "ghs_ABCDEFGHIJKLMNOPQRSTUVWXYZ@superconnect.app",
            "AKIA12345678@superconnect.app",
        )):
            with self.subTest(email=email):
                self.assert_code(
                    "support-email",
                    lambda email=email, index=index: generate_pack(
                        self.root / ("email-%d" % index), BASE_URL, email
                    ),
                )

    def test_ready_pack_rejects_unreplaced_placeholder(self) -> None:
        pack = self.generate_ready()
        for relative in ("privacy/index.html", "support/index.html"):
            self.replace(pack, relative, SUPPORT_EMAIL, EMAIL_PLACEHOLDER)
        self.rewrite_manifest(pack)
        self.assert_code(
            "privacy/index.html:placeholder",
            lambda: validate_pack(pack, require_offline_ready=True),
        )

    def test_extra_file_and_content_drift_fail(self) -> None:
        extra = self.generate_ready("extra")
        (extra / "tracking.txt").write_text("unexpected\n", encoding="utf-8")
        self.assert_code("pack-exact-set", lambda: validate_pack(extra, require_offline_ready=True))

        drift = self.generate_ready("drift")
        with (drift / "support/index.html").open("a", encoding="utf-8") as output:
            output.write("content drift\n")
        self.assert_code(
            "support/index.html:template-drift", lambda: validate_pack(drift, True)
        )

    def test_script_and_remote_resource_fail_even_with_updated_hashes(self) -> None:
        script = self.generate_ready("script")
        self.replace(script, "support/index.html", "</body>",
                     "<script>window.track = true;</script>\n</body>")
        self.rewrite_manifest(script)
        self.assert_code(
            "support/index.html:html:forbidden-tag:script",
            lambda: validate_pack(script, require_offline_ready=True),
        )

        remote = self.generate_ready("remote")
        self.replace(remote, "privacy/index.html", "../assets/site-v4.css",
                     "https://tracker.superconnect.app/site-v4.css")
        self.rewrite_manifest(remote)
        self.assert_code(
            "privacy/index.html:external-reference",
            lambda: validate_pack(remote, require_offline_ready=True),
        )

        for version in ("v0.3.0-preview.3", "v0.2.2"):
            wrong_release = self.generate_ready("wrong-" + version)
            self.replace(wrong_release, "index.html", "releases/tag/" + version,
                         "releases/tag/v9.9.9")
            self.rewrite_manifest(wrong_release)
            self.assert_code("index.html:external-reference",
                             lambda: validate_pack(wrong_release, True))

        missing = self.generate_ready("missing")
        self.replace(missing, "support/index.html",
                     "https://github.com/heeh02/superconnect/releases/tag/v0.3.0-preview.3",
                     "../index.html")
        self.rewrite_manifest(missing)
        self.assert_code("support/index.html:release-links", lambda: validate_pack(missing, True))

    def test_secret_marker_and_source_binding_fail(self) -> None:
        secret = self.generate_ready("secret")
        self.replace(secret, "privacy/index.html", "</body>",
                     "<!-- -----BEGIN PRIVATE KEY----- -->\n</body>")
        self.rewrite_manifest(secret)
        self.assert_code(
            "privacy/index.html:secret-marker",
            lambda: validate_pack(secret, require_offline_ready=True),
        )

        source = self.generate_ready("source")
        manifest_path = source / MANIFEST_NAME
        manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
        manifest["sources"][0]["sha256"] = "0" * 64
        manifest_path.write_text(
            json.dumps(manifest, ensure_ascii=False, indent=2, sort_keys=True) + "\n",
            encoding="utf-8",
        )
        self.assert_code("sources:drift", lambda: validate_pack(source, True))

    def test_free_access_and_pairing_disclosures_cannot_be_omitted(self) -> None:
        for index, (relative, text) in enumerate((
            ("index.html", "所有功能免费"),
            ("support/index.html", "仍待真机验证"),
            ("terms/index.html", "远程控制需要单独同意"),
            ("privacy/index.html", "配对密钥"),
        )):
            with self.subTest(text=text):
                pack = self.generate_ready("disclosure-%d" % index)
                self.replace(pack, relative, text, "未说明")
                self.rewrite_manifest(pack)
                self.assert_code(relative + ":semantic:" + text, lambda: validate_pack(pack, True))

    def test_template_refresh_is_deterministic_and_rejects_invalid_pages(self) -> None:
        root = self.root / "project"
        for path in ("LICENSE", "docs/PRIVACY.md", "docs/SUPPORT.md",
                     "tools/generate-privacy-support-pack.py", "tools/privacy_support_content.py",
                     "tools/privacy_support_pack.py", "tools/privacy_support_publication.py"):
            (root / path).parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(ROOT / path, root / path)
        pack = root / TEMPLATE_ROOT.relative_to(ROOT)
        shutil.copytree(TEMPLATE_ROOT, pack)
        cmd = [sys.executable, str(root / "tools/generate-privacy-support-pack.py"), "--refresh-template"]
        original = (pack / MANIFEST_NAME).read_bytes()
        result = subprocess.run(cmd, capture_output=True, text=True)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual((pack / MANIFEST_NAME).read_bytes(), original)
        self.replace(pack, "index.html", "</body>", "<script>track()</script></body>")
        result = subprocess.run(cmd, capture_output=True, text=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("forbidden-tag", result.stdout)
        self.assertEqual((pack / MANIFEST_NAME).read_bytes(), original)

    def test_additive_price_subscription_and_cloud_contradiction_fails(self) -> None:
        for index, contradiction in enumerate((
            "另有 CNY 99 自动续费订阅，并将录像上传云端。",
            "另有 CNY 6.99。",
            "另有 ¥6.01。",
            "另有 ¥67。",
            "另有自动 续费。",
            "投屏内容将上传云端。",
            "另有￥28。",
            "另有 CNY 68。",
        )):
            with self.subTest(contradiction=contradiction):
                pack = self.generate_ready("contradiction-%d" % index)
                self.replace(
                    pack, "support/index.html", "</body>",
                    "<p>%s</p>\n</body>" % contradiction,
                )
                self.rewrite_manifest(pack)
                self.assert_code(
                    "support/index.html:contradictory-copy",
                    lambda pack=pack: validate_pack(pack, require_offline_ready=True),
                )

    def test_checker_cli_reports_template_and_ready(self) -> None:
        checker = ROOT / "tools/check-privacy-support-pack.py"
        generator = ROOT / "tools/generate-privacy-support-pack.py"
        template = subprocess.run(
            [sys.executable, str(checker), str(TEMPLATE_ROOT)],
            check=False, capture_output=True, text=True,
        )
        self.assertEqual(template.returncode, 0, template.stdout + template.stderr)
        self.assertIn("status=TEMPLATE", template.stdout)
        ready = self.root / "cli-ready"
        generated = subprocess.run(
            [sys.executable, str(generator), "--output", str(ready),
             "--base-url", BASE_URL, "--support-email", SUPPORT_EMAIL],
            check=False, capture_output=True, text=True,
        )
        self.assertEqual(generated.returncode, 0, generated.stdout + generated.stderr)
        self.assertIn("status=OFFLINE_READY", generated.stdout)
        checked = subprocess.run(
            [sys.executable, str(checker), "--require-offline-ready", str(ready)],
            check=False, capture_output=True, text=True,
        )
        self.assertEqual(checked.returncode, 0, checked.stdout + checked.stderr)
        self.assertIn("status=OFFLINE_READY", checked.stdout)

        rejected = subprocess.run(
            [sys.executable, str(checker), "--require-ready", str(ready)],
            check=False, capture_output=True, text=True,
        )
        self.assertNotEqual(rejected.returncode, 0)
        self.assertIn("external-evidence-required", rejected.stdout)


if __name__ == "__main__":
    unittest.main()
