#!/usr/bin/env python3
"""Static public-site routes and reviewable commercial copy requirements."""

from __future__ import annotations

import re


CONTRACT = "superconnect.privacy-support-pack.v3"
GENERATOR = {"name": "superconnect-privacy-support-pack", "version": 3}
CONTENT_FILES = {
    "account/delete/index.html": "text/html; charset=utf-8",
    "assets/favicon.svg": "image/svg+xml",
    "assets/site-v4.css": "text/css; charset=utf-8",
    "index.html": "text/html; charset=utf-8",
    "privacy/index.html": "text/html; charset=utf-8",
    "refunds/index.html": "text/html; charset=utf-8",
    "robots.txt": "text/plain; charset=utf-8",
    "sitemap.xml": "application/xml; charset=utf-8",
    "support/index.html": "text/html; charset=utf-8",
    "terms/index.html": "text/html; charset=utf-8",
}
EXPECTED_DIRS = {
    "account", "account/delete", "assets", "privacy", "refunds", "support", "terms",
}
SOURCE_FILES = (
    "architecture/commercial-offerings-v1.json",
    "architecture/platform-effect-matrix-v1.json",
    "commercial/REQUIREMENT-REVIEW-INTAKE.md",
    "commercial/REQUIREMENT-REVIEW-SERVICE-TERMS.md",
    "docs/MONETIZATION.md",
    "docs/PRIVACY.md",
    "docs/SUPPORT.md",
    "tools/generate_platform_capability_matrix.py",
)
CANONICAL_FIELDS = {
    "account/delete/index.html": "accountDeletionUrl",
    "index.html": "productUrl",
    "privacy/index.html": "privacyUrl",
    "refunds/index.html": "refundPolicyUrl",
    "support/index.html": "supportUrl",
    "terms/index.html": "termsUrl",
}
FOSS_PREVIEW_LINKS = {
    "index.html": {
        "https://github.com/heeh02/superconnect/releases/download/v0.2.2/Superconnect-FOSS-Preview-v0.2.2-macOS-arm64-EXPERIMENTAL.dmg",
        "https://github.com/heeh02/superconnect/releases/download/v0.2.2/Superconnect-FOSS-Preview-v0.2.2-macOS-x86_64-EXPERIMENTAL.dmg",
        "https://github.com/heeh02/superconnect/releases/download/v0.2.2/Superconnect-FOSS-Preview-v0.2.2-arm64.apk",
        "https://downloads.geminihe.org/Superconnect-FOSS-Preview-v0.2.2-arm64.apk",
        "https://downloads.geminihe.org/Superconnect-FOSS-Preview-v0.2.2-macOS-arm64-EXPERIMENTAL.dmg",
        "https://downloads.geminihe.org/Superconnect-FOSS-Preview-v0.2.2-macOS-x86_64-EXPERIMENTAL.dmg",
    },
    "support/index.html": {
        "https://github.com/heeh02/superconnect/releases/download/v0.2.2/Superconnect-FOSS-Preview-v0.2.2-macOS-arm64-EXPERIMENTAL.dmg",
        "https://github.com/heeh02/superconnect/releases/download/v0.2.2/Superconnect-FOSS-Preview-v0.2.2-macOS-x86_64-EXPERIMENTAL.dmg",
        "https://github.com/heeh02/superconnect/releases/download/v0.2.2/Superconnect-FOSS-Preview-v0.2.2-arm64.apk",
        "https://downloads.geminihe.org/Superconnect-FOSS-Preview-v0.2.2-arm64.apk",
        "https://downloads.geminihe.org/Superconnect-FOSS-Preview-v0.2.2-macOS-arm64-EXPERIMENTAL.dmg",
        "https://downloads.geminihe.org/Superconnect-FOSS-Preview-v0.2.2-macOS-x86_64-EXPERIMENTAL.dmg",
    },
}
COMMERCIAL_SENTENCE = (
    "Superconnect Standard 没有免费投屏档，也不收月费或年费。¥28 支持档和 ¥68 全设备互联档"
    "均为一次购买；¥666 是单独的需求评估服务，不是软件功能。"
)
REQUIREMENT_REVIEW_STATUS = (
    "¥666 需求评估服务目前不可购买；如未来开放，会在付款前单独说明服务内容与退款规则。"
)
REQUIRED_TEXT = {
    "account/delete/index.html": (
        "删除账号与授权数据", "应用内删除", "无法使用应用时", "当前购买与许可服务尚未开放", "邮箱一次性验证码",
        "不会自动申请商店退款", "删除后的状态", "恢复购买需要重新进行商店或直付验单",
        "联系支持", "不要通过邮件发送验证码",
    ),
    "index.html": (
        COMMERCIAL_SENTENCE, REQUIREMENT_REVIEW_STATUS, "电脑投屏档（¥28）", "四平台互联档（¥68）",
        "关于 ¥666 需求评估", "不会解锁任何投屏功能", "正式下载与购买尚未开放",
        "我们的目标是任意设备之间自由投屏", "v0.2.2 免费开源兼容预览已发布",
        "最终 Mac 包与 Android APK 的实机互通", "Android Debug 签名", "没有应用内自动更新", "Apple 芯片下载", "Intel 下载",
        "Apple Development 开发签名", "Gatekeeper 在我们的测试中拒绝", "不要关闭 Gatekeeper", "Intel",
        "Mac / Android 预览", "Mac → Android", "HarmonyOS 原生应用", "卓易通 Android 兼容",
        "macOS → HarmonyOS", "Windows → Android", "macOS ↔ Windows", "Android ↔ HarmonyOS",
        "每个 ↔ 代表两个方向", "不在当前首发与 ¥28 / ¥68 的四平台范围内",
        "低延迟", "高清画质", "文件传输", "目前尚未提供",
        "邮箱验证码只用于确认账号属于你本人", "免费预览版和正式版有什么区别",
    ),
    "privacy/index.html": (
        COMMERCIAL_SENTENCE, "v0.2.2 免费开源兼容预览不使用商业账号", "处理的数据", "账户与购买验证", "商品 ID", "退款/撤销状态",
        "设备与授权信息", "设备公钥指纹", "token ID", "14 天离线宽限", "设备与配对信息",
        "peer ID", "配对密钥", "投屏内容与输入", "服务端不接收或保存屏幕录像",
        "局域网与诊断", "¥666 需求材料", "系统权限", "本地网络/Internet", "屏幕录制",
        "蓝牙", "辅助功能或输入权限", "共享、保留与删除", "移除单个设备",
        "数据删除", "不含广告或第三方分析 SDK", "邮箱验证码", "Resend", "美国", "免费邮件服务计划以及 Pro、Scale 计划", "收件地址", "邮件正文", "投递日志", "保留 30 天", "备份另保留 7 天", "不阻止用户之后主动重新请求验证码", "如需提前删除特定邮件记录", "10 分钟内失效", "不启用打开或点击跟踪", "不建立跟踪子域",
    ),
    "refunds/index.html": (
        COMMERCIAL_SENTENCE, REQUIREMENT_REVIEW_STATUS, "退款与取消政策", "原购买渠道", "重复扣款", "未授权交易",
        "退款或撤销会收回对应使用权限", "实质评估开始前", "全额退回",
        "不保证需求可实现", "三个价格均为单次交易，没有周期扣款", "删除账号不等于申请退款",
    ),
    "support/index.html": (
        COMMERCIAL_SENTENCE, "低延迟高清投屏", "电脑、手机、平板持续加入",
        "自由投屏", "购买与恢复", "恢复购买",
        "Mac → Android", "HarmonyOS 原生应用", "卓易通 Android 兼容",
        "v0.2.2 免费开源兼容预览已发布", "最终裁剪包尚未完成实机验收", "没有应用内自动更新",
        "Apple Development 开发签名", "Gatekeeper 在我们的测试中拒绝", "不要关闭 Gatekeeper",
        "macOS → HarmonyOS", "Windows → Android", "四个平台之间的双向投屏",
        "购买一次即完成该商品交易", "收回对应使用权限", "连接前检查", "屏幕录制权限",
        "本地网络权限", "常见问题", "黑屏或没有画面", "无法重新连接", "¥666 需求评估",
        "删除本地配对数据", "提交诊断", "已经隐藏隐私信息的日志", "不要发送配对信息", "联系支持",
    ),
    "terms/index.html": (
        COMMERCIAL_SENTENCE, REQUIREMENT_REVIEW_STATUS, "Superconnect 服务条款", "以 Superconnect 品牌提供服务的独立开发者商户主体", "一次购买",
        "不是订阅", "macOS / Windows 到 HarmonyOS / Android", "四个平台之间的双向投屏",
        "安装后可以查看产品、价格、购买和恢复入口", "验证码不能代替购买", "设备绑定",
        "不保证固定延迟", "不保证任何功能或时间表", "单独服务合同", "MIT 许可",
        "退款与取消政策", "适用的强制性消费者保护规则",
    ),
}
RETIRED_COPY = (r"\bFree\b", r"\bVIP\b", "免费版")
CONTRADICTORY_COPY = re.compile(
    r"CNY\s*(?!(?:28|68|666)\.00(?![0-9.]))\d+(?:\.\d+)?|"
    r"¥(?!(?:28|68|666)(?![0-9.]))\d+(?:\.\d+)?|"
    r"(?:按月|月付|按年|年付|自动\s*续\s*费|终身订阅)|"
    r"(?:支持|提供|启用|开启).{0,12}(?:订阅|免费投屏)|"
    r"(?:录像|投屏内容).{0,12}(?:上传云端|云端存储)"
)
