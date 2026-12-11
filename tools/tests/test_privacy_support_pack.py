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
LICENSE_ORIGIN = "https://license.superconnect.app"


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
        manifest = generate_pack(destination, BASE_URL, SUPPORT_EMAIL, LICENSE_ORIGIN)
        self.assertEqual(manifest["status"], "OFFLINE_READY")
        self.assertEqual(manifest["generator"], {
            "name": "superconnect-privacy-support-pack", "version": 3,
        })
        return destination

    def rewrite_manifest(self, pack: Path, status: str = "OFFLINE_READY") -> None:
        manifest = build_manifest(
            status,
            pack,
            BASE_URL if status == "OFFLINE_READY" else None,
            SUPPORT_EMAIL if status == "OFFLINE_READY" else None,
            LICENSE_ORIGIN if status == "OFFLINE_READY" else None,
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
            "architecture/commercial-offerings-v1.json",
            "architecture/platform-effect-matrix-v1.json",
            "commercial/REQUIREMENT-REVIEW-INTAKE.md",
            "commercial/REQUIREMENT-REVIEW-SERVICE-TERMS.md",
            "docs/MONETIZATION.md", "docs/PRIVACY.md", "docs/SUPPORT.md",
            "tools/generate_platform_capability_matrix.py",
        ])
        self.assertEqual(manifest["publication"], {
            "accountDeletionUrl": BASE_URL + "account/delete/",
            "baseUrl": BASE_URL,
            "licenseServiceOrigin": LICENSE_ORIGIN,
            "privacyUrl": BASE_URL + "privacy/",
            "productUrl": BASE_URL,
            "refundPolicyUrl": BASE_URL + "refunds/",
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

    def test_product_terms_and_refunds_bind_exact_launch_boundaries(self) -> None:
        pack = self.generate_ready("commercial-pages")
        self.assertEqual(set(CONTENT_FILES), {
            "account/delete/index.html", "assets/favicon.svg", "assets/site-v4.css", "index.html",
            "privacy/index.html", "refunds/index.html", "support/index.html",
            "terms/index.html", "robots.txt", "sitemap.xml",
        })
        product = (pack / "index.html").read_text(encoding="utf-8")
        support = (pack / "support/index.html").read_text(encoding="utf-8")
        terms = (pack / "terms/index.html").read_text(encoding="utf-8")
        refunds = (pack / "refunds/index.html").read_text(encoding="utf-8")
        self.assertIn("不会解锁任何投屏功能", product)
        for body in (product, terms, refunds):
            self.assertIn("¥666 需求评估服务目前不可购买", body)
            self.assertIn("如未来开放", body)
        self.assertIn("我们的目标是任意设备之间自由投屏", product)
        for direction in (
            "macOS → HarmonyOS", "macOS → Android", "Windows → HarmonyOS",
            "Windows → Android", "macOS ↔ Windows", "Android ↔ HarmonyOS",
        ):
            self.assertIn(direction, product)
        self.assertIn("不产生 Standard 付费权益", terms)
        for body in (product, support):
            self.assertNotRegex(body, r"SHA-256|完整性校验|哈希校验|(?<![0-9a-f])[0-9a-f]{64}(?![0-9a-f])")
        for name in ("Superconnect-FOSS-Preview-v0.2.2-arm64.apk",
                     "Superconnect-FOSS-Preview-v0.2.2-macOS-arm64-EXPERIMENTAL.dmg"):
            self.assertIn(name, product)
        for body in (product, support):
            self.assertNotRegex(body, r'href="[^"]*(?:/blob/|/releases/tag/|source\.zip|FOSS_PREVIEW_SOURCE_BUILD)')
            self.assertIn("备用下载", body)
        self.assertIn("最终 Mac 包与 Android APK 的实机互通", product)
        for body in (product, support):
            self.assertIn("Superconnect-FOSS-Preview-v0.2.2-macOS-arm64-EXPERIMENTAL.dmg", body)
            self.assertIn("Apple Development 开发签名", body)
            self.assertIn("部分用户可能无法", body)
            self.assertIn("macOS 自身", body)
            self.assertIn("不要关闭 Gatekeeper", body)
        self.assertIn("未经过 Developer ID 签名或苹果公证", product)
        self.assertIn("没有 Developer ID 签名或苹果公证", support)
        self.assertIn("Mac 实验包不是 Developer ID 签名或公证的正式安装包", product)
        self.assertIn("这些实验包不是正式安装版", support)
        self.assertIn("这份 Mac DMG 与已发布 Android APK 的真实投屏互通仍待验证", support)
        self.assertIn("旧版权限与配对不会自动迁移", product)
        for body in (product, support):
            self.assertIn("与 v0.2.1 证书相同", body)
            self.assertIn("此前 v0.2.1 仅观察到同 Wi-Fi 下的观看投屏", body)
            self.assertIn("没有有线媒体链路", body)
        supporter = re.search(
            r'<ul aria-label="电脑投屏档计划方向">(.*?)</ul>', product
        )
        all_device = re.search(
            r'<ul aria-label="四平台互联档计划方向">(.*?)</ul>', product
        )
        self.assertIsNotNone(supporter)
        self.assertIsNotNone(all_device)
        self.assertEqual(
            ["macOS → HarmonyOS", "macOS → Android", "Windows → HarmonyOS", "Windows → Android"],
            re.findall(r"<li>(.*?)</li>", supporter.group(1)),
        )
        self.assertEqual(
            ["macOS ↔ Windows", "macOS ↔ Android", "macOS ↔ HarmonyOS",
             "Windows ↔ Android", "Windows ↔ HarmonyOS", "Android ↔ HarmonyOS"],
            re.findall(r"<li>(.*?)</li>", all_device.group(1)),
        )
        self.assertIn("文件传输", product)
        self.assertIn("以 Superconnect 品牌提供服务的独立开发者商户主体", terms)
        self.assertIn("实质评估开始前", refunds)
        self.assertIn("删除账号不等于申请退款", refunds)

        contradiction = self.generate_ready("commercial-pages-contradiction")
        self.replace(
            contradiction, "terms/index.html", "</body>",
            "<p>新增 CNY 99 年付方案。</p>\n</body>",
        )
        self.rewrite_manifest(contradiction)
        self.assert_code(
            "terms/index.html:commercial-contradiction",
            lambda: validate_pack(contradiction, require_offline_ready=True),
        )

    def test_product_page_projects_shared_warm_theme_and_truthful_download_states(self) -> None:
        product = (TEMPLATE_ROOT / "index.html").read_text(encoding="utf-8")
        css = (TEMPLATE_ROOT / "assets/site-v4.css").read_text(encoding="utf-8")
        tokens = json.loads((ROOT / "ui/theme-tokens.json").read_text(encoding="utf-8"))["colors"]
        for value in (tokens["accentLight"], tokens["canvasLight"], tokens["surfaceLight"],
                      tokens["textPrimaryLight"], tokens["textSecondaryLight"]):
            self.assertIn(value.lower(), css.lower())
        for text in ("低延迟与高清画质，是我们的目标", "每一块屏", "三步就够", "系统与下载",
                     "正式下载与购买尚未开放", "v0.2.2 免费开源兼容预览已发布",
                     "实验版可下载", "预览 APK 已发布", "原生版未发布", "兼容预览", "后续计划", "尚未开放"):
            self.assertIn(text, product)
        for truth in ("预览发送端", "预览接收端", "完整 4 个方向尚未开放",
                      "完整 12 个跨平台方向尚未开放", "每个 ↔ 代表两个方向",
                      "不在当前首发与 ¥28 / ¥68 的四平台范围内"):
            self.assertIn(truth, product)
        for internal_copy in ("能力矩阵", "真机验收", "deferred", "MediaProjection",
                              "OWNER_APPROVAL_REQUIRED", "runtimeGrant:null"):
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
        for anchor in ("foss-preview", "features", "how-it-works", "downloads", "pricing", "faq"):
            self.assertIn('href="#%s"' % anchor, product)
            self.assertIn('id="%s"' % anchor, product)
        platforms = re.findall(r'data-platform="([a-z]+)"', product)
        self.assertEqual(
            ["macos", "android", "harmonyos", "compatibility", "windows", "ipados"],
            platforms,
        )
        self.assertIn("<details>", product)
        self.assertNotIn('data-route=', product)
        self.replace(pack, "index.html", 'href="#pricing"', 'href="#missing-price"')
        self.rewrite_manifest(pack)
        self.assert_code("index.html:fragment-target", lambda: validate_pack(pack, True))

    def test_partial_or_non_https_publication_inputs_fail(self) -> None:
        self.assert_code(
            "publication-inputs-must-be-paired",
            lambda: generate_pack(self.root / "missing-email", BASE_URL, None, LICENSE_ORIGIN),
        )
        self.assert_code(
            "publication-inputs-must-be-paired",
            lambda: generate_pack(self.root / "missing-url", None, SUPPORT_EMAIL, LICENSE_ORIGIN),
        )
        self.assert_code(
            "base-url",
            lambda: generate_pack(
                self.root / "http", "http://legal.superconnect.app/", SUPPORT_EMAIL, LICENSE_ORIGIN
            ),
        )
        self.assert_code(
            "base-url",
            lambda: generate_pack(
                self.root / "example-url", "https://support.example.org/", SUPPORT_EMAIL, LICENSE_ORIGIN
            ),
        )
        self.assert_code(
            "support-email",
            lambda: generate_pack(self.root / "placeholder-email", BASE_URL, "support@example.com", LICENSE_ORIGIN),
        )
        for index, origin in enumerate((
            "http://license.superconnect.app",
            "https://license.example.org",
            "https://license.superconnect.app/api/",
        )):
            with self.subTest(origin=origin):
                self.assert_code(
                    "base-url" if index < 2 else "license-origin",
                    lambda origin=origin, index=index: generate_pack(
                        self.root / ("license-origin-%d" % index), BASE_URL,
                        SUPPORT_EMAIL, origin,
                    ),
                )

    def test_browser_ip_aliases_multicast_and_invalid_mailboxes_fail(self) -> None:
        for index, base_url in enumerate((
            "https://0177.0.0.1/",
            "https://127.1/",
            "https://0x7f.0.0.1/",
            "https://224.0.0.1/",
            "https://legal.superconnect.app/ghs_ABCDEFGHIJKLMNOPQRSTUVWXYZ/",
        )):
            with self.subTest(base_url=base_url):
                self.assert_code(
                    "base-url",
                    lambda base_url=base_url, index=index: generate_pack(
                        self.root / ("alias-%d" % index), base_url, SUPPORT_EMAIL, LICENSE_ORIGIN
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
                        self.root / ("email-%d" % index), BASE_URL, email, LICENSE_ORIGIN
                    ),
                )

    def test_ready_pack_rejects_unreplaced_placeholder(self) -> None:
        pack = self.generate_ready()
        for relative in ("account/delete/index.html", "privacy/index.html", "support/index.html"):
            self.replace(pack, relative, SUPPORT_EMAIL, EMAIL_PLACEHOLDER)
        self.rewrite_manifest(pack)
        self.assert_code(
            "account/delete/index.html:placeholder",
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

        wrong_release = self.generate_ready("wrong-release")
        self.replace(wrong_release, "index.html", "Superconnect-FOSS-Preview-v0.2.2-arm64.apk",
                     "Superconnect-FOSS-Preview-v0.2.0-arm64.apk")
        self.rewrite_manifest(wrong_release)
        self.assert_code("index.html:external-reference", lambda: validate_pack(wrong_release, True))

        wrong_mac = self.generate_ready("wrong-mac-release")
        self.replace(wrong_mac, "index.html", "v0.2.2-macOS-arm64-EXPERIMENTAL.dmg",
                     "v0.2.0-macOS-arm64-AppleDevelopment-EXPERIMENTAL.zip")
        self.rewrite_manifest(wrong_mac)
        self.assert_code("index.html:external-reference", lambda: validate_pack(wrong_mac, True))

        deletion = self.generate_ready("deletion-link")
        self.replace(
            deletion, "account/delete/index.html",
            "正式服务开放后，本页会提供使用邮箱一次性验证码证明账号控制权的删除入口",
            '<a href="https://attacker.superconnect.app/account/delete">正式服务开放后</a>',
        )
        self.rewrite_manifest(deletion)
        self.assert_code(
            "account/delete/index.html:external-reference",
            lambda: validate_pack(deletion, require_offline_ready=True),
        )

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

    def test_commercial_semantics_cannot_be_replaced_by_periodic_or_free_model(self) -> None:
        pack = self.generate_ready()
        self.replace(pack, "support/index.html", "没有免费投屏档，也不收月费或年费", "提供免费投屏和月付订阅")
        self.rewrite_manifest(pack)
        self.assert_code(
            "support/index.html:semantic:" +
            "Superconnect Standard 没有免费投屏档，也不收月费或年费。¥28 支持档和 ¥68 全设备互联档"
            "均为一次购买；¥666 是单独的需求评估服务，不是软件功能。",
            lambda: validate_pack(pack, require_offline_ready=True),
        )

    def test_resend_retention_cannot_claim_future_email_suppression(self) -> None:
        pack = self.generate_ready("resend-retention")
        self.replace(
            pack, "privacy/index.html", "不阻止用户之后主动重新请求验证码",
            "删除账号会永久阻止用户请求验证码",
        )
        self.rewrite_manifest(pack)
        self.assert_code(
            "privacy/index.html:semantic:不阻止用户之后主动重新请求验证码",
            lambda: validate_pack(pack, require_offline_ready=True),
        )

    def test_additive_price_subscription_and_cloud_contradiction_fails(self) -> None:
        for index, contradiction in enumerate((
            "另有 CNY 99 自动续费订阅，并将录像上传云端。",
            "另有 CNY 6.99。",
            "另有 ¥6.01。",
            "另有 ¥67。",
            "另有自动 续费。",
        )):
            with self.subTest(contradiction=contradiction):
                pack = self.generate_ready("contradiction-%d" % index)
                self.replace(
                    pack, "support/index.html", "</body>",
                    "<p>%s</p>\n</body>" % contradiction,
                )
                self.rewrite_manifest(pack)
                self.assert_code(
                    "support/index.html:commercial-contradiction",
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
             "--base-url", BASE_URL, "--support-email", SUPPORT_EMAIL,
             "--license-origin", LICENSE_ORIGIN],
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
