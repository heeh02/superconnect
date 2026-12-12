#!/usr/bin/env python3
"""Public site routes, supported releases and reviewable safety disclosures."""

from __future__ import annotations

import re


CONTRACT = "superconnect.privacy-support-pack.v4"
GENERATOR = {"name": "superconnect-privacy-support-pack", "version": 4}
CONTENT_FILES = {
    "assets/favicon.svg": "image/svg+xml",
    "assets/site-v4.css": "text/css; charset=utf-8",
    "index.html": "text/html; charset=utf-8",
    "privacy/index.html": "text/html; charset=utf-8",
    "robots.txt": "text/plain; charset=utf-8",
    "sitemap.xml": "application/xml; charset=utf-8",
    "support/index.html": "text/html; charset=utf-8",
    "terms/index.html": "text/html; charset=utf-8",
}
EXPECTED_DIRS = {"assets", "privacy", "support", "terms"}
SOURCE_FILES = ("LICENSE", "docs/PRIVACY.md", "docs/SUPPORT.md")
CANONICAL_FIELDS = {
    "index.html": "productUrl",
    "privacy/index.html": "privacyUrl",
    "support/index.html": "supportUrl",
    "terms/index.html": "termsUrl",
}
REPOSITORY = "https://github.com/heeh02/superconnect"
PREVIEW = "v0.3.0-preview.2"
PREVIEW_URL = REPOSITORY + "/releases/tag/" + PREVIEW
ARCHIVE_URL = REPOSITORY + "/releases/tag/v0.2.2"
EXTERNAL_LINKS = {
    "index.html": {REPOSITORY, PREVIEW_URL, ARCHIVE_URL},
    "support/index.html": {PREVIEW_URL, ARCHIVE_URL},
    "terms/index.html": {REPOSITORY, REPOSITORY + "/blob/main/LICENSE"},
}
SCOPE = {
    "distribution": "free-open-source",
    "projectLicense": "MIT",
    "preview": PREVIEW,
    "previewPlatforms": ["windows-x64", "android-arm64"],
    "deviceValidation": "PENDING",
}
REQUIRED_TEXT = {
    "index.html": (
        "所有功能免费", "无需注册", PREVIEW, "Windows x64", "Android arm64",
        "未签名", "Debug 签名", "仍待真机验证", "历史版本 v0.2.2",
        "不要关闭 Gatekeeper", "Linux / WSL", "macOS", "HarmonyOS", "iPadOS",
        "加密传输", "核对配对请求", "停止投屏", "远程控制", "使用帮助",
    ),
    "privacy/index.html": (
        "所有功能免费", "设备与配对信息", "配对密钥", "本地保管", "投屏内容与输入",
        "加密传输", "网站不接收屏幕录像", "系统权限", "屏幕录制权限", "本地网络权限",
        "辅助功能或输入权限", "本地保存与删除", "网站与诊断",
    ),
    "support/index.html": (
        "所有功能免费", PREVIEW, "Windows x64", "Android arm64", "未签名", "Debug 签名",
        "仍待真机验证", "历史版本 v0.2.2", "不要关闭 Gatekeeper", "连接前检查",
        "屏幕录制权限", "本地网络权限", "黑屏或没有画面", "无法重新连接",
        "删除本地配对数据", "提交诊断", "请勿发送配对密钥", "联系支持",
    ),
    "terms/index.html": (
        "所有功能免费", "MIT 许可证", "第三方组件", "预览版范围", "不保证固定延迟",
        "远程控制需要单独同意", "停止投屏", "联系支持",
    ),
}
CONTRADICTORY_COPY = re.compile(
    r"(?:CNY|RMB|USD|¥|\$)\s*\d|(?:付费|付[款費]|购买|訂閱|订阅|退款|收费|激活码|"
    r"支持档|互联档|付费解锁|自动\s*续\s*费)|"
    r"(?:录像|投屏内容).{0,12}(?:上传云端|云端存储)",
    re.I,
)
