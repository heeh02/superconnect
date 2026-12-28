# Superconnect

在电脑、平板和手机之间传输画面。Rust 内核负责配对、加密、协议和会话状态，各平台负责采集、编解码、显示和输入授权。

[快速构建](#快速构建) · [贡献指南](CONTRIBUTING.md) · [暂停与恢复](docs/PROJECT_MANAGEMENT_PLAN.md) · [归档说明](docs/ARCHIVE.md) · [平台支持](#平台支持) · [本轮审查与验证边界](docs/audits/productization-20261228.md) · [源码范围与外部依赖](docs/SOURCE.md) · [架构](docs/ARCHITECTURE.md) · [历史下载](https://github.com/heeh02/superconnect/releases) · [MIT](LICENSE)

**所有功能免费开放。** 无需注册或激活，直接选择“投出本机”或“接收画面”。Standard 是默认构建名称。不同平台支持的功能取决于系统能力、对端协商和本次授权。

> **项目已于 2026-12-28 暂停开发。** `main` 是后续接续的唯一主线；历史源码、待完成事项和协作入口见[归档与恢复说明](docs/ARCHIVE.md)。

## 下载免费预览版

[打开 v0.3.0-preview.3 下载页](https://github.com/heeh02/superconnect/releases/tag/v0.3.0-preview.3) · [历史兼容预览 v0.2.2](https://github.com/heeh02/superconnect/releases/tag/v0.2.2)

| 文件 | 如何使用 |
| --- | --- |
| Windows x64 ZIP | 解压后运行 `superconnect.exe`。此版没有 Authenticode 签名，下载后请核对 SHA-256。 |
| Android arm64 APK | 供测试设备试用，使用调试签名。如已安装不同签名的同包名应用，先保留原有数据。 |

上面的下载入口仍指向历史 `preview.3`。其中 Windows 更新了高分辨率发送路径，Android 文件复用 `preview.2`。当前主分支的产品化修复尚未打包到这个 Release，历史安装包不等于当前源码构建。

将两台设备连到同一可信网络。在接收端准备接收，按需允许同网连接，再在发送端选择屏幕和接收地址。第一次连接时请核对对端，在系统提示中选择本次共享内容。先试只读镜像。只有双方都支持并同意的会话才能回传输入。停止后再切换方向。

预览版不含内部 root 包、G1 或 Windows–WSL 专用程序。本轮已在 5080 上完成 Windows 原生构建、自有测试窗口采集和 WSL 双向媒体实验，并构建 Android APK；每项验证绑定的提交和设备条件见[审查记录](docs/audits/productization-20261228.md)。[长测方法](windows/README.md#sustained-desktop-checks-with-the-normal-android-activity)可供复验。跨设备真机和正式签名仍待验收。转发到回环地址的 TCP 也需要认证，旧有线版本若无法配对，请两端一起更新。详见[支持说明](docs/SUPPORT.md)。

## 快速构建

安装 Git、rustup 和本机 C/C++ 编译工具。仓库通过 [rust-toolchain.toml](rust-toolchain.toml) 固定 Rust 版本。以下命令在仓库根目录运行。

```sh
git clone https://github.com/heeh02/superconnect.git
cd superconnect
cargo test --locked --manifest-path core/Cargo.toml --all-features
cargo test --locked --manifest-path transport/Cargo.toml
```

### 选择普通平台构建

| 目标 | 构建入口 |
| --- | --- |
| Windows Standard | [普通产品构建](windows/README.md#product-build) |
| Android Standard | [APK、依赖和验证](android/README.md) |
| macOS Standard | [原生应用与 Xcode 要求](mac/README.md) |
| 原生 HarmonyOS | [ArkTS / NAPI / HAP 构建](harmony/README.md) |

这些入口描述源码构建，不代表相应设备或发行验收已经完成。iPadOS 保留
[现有源码说明](ipados/README.md)，恢复该平台工作需当前任务明确授权。

### 从源码体验 Windows 与 WSL 投屏

Linux/WSL 的 X11 开发端见[Linux 说明](linux/README.md)与
[Windows–Linux 实验构建](windows/README.md#windows-linux-development-build)。这是独立实验路径，
不能代替普通平台产品或跨设备验收；按对应说明准备环境、身份与配对。

计划贡献或恢复工作时，从[贡献指南](CONTRIBUTING.md)进入。项目当前暂停，既有问题和恢复检查见
[GitHub 交接索引](docs/PROJECT_MANAGEMENT_PLAN.md)；这些构建说明本身不启动新任务。

## 平台支持

| 源码 | 主要实现 | 构建或验收条件 |
| --- | --- | --- |
| [Windows](windows/README.md) | WGC 桌面采集、Media Foundation、D3D11 | MSVC 与 Windows SDK，实际采集需要交互桌面 |
| [Linux / WSL](linux/README.md) | X11 窗口采集、H.264、离屏合成 | x86_64，当前开发端使用本机回环 |
| [macOS](mac/README.md) | 屏幕采集、视频接收；虚拟扩展屏为实验能力 | macOS 14+、Xcode；本轮原生构建与设备验收待完成 |
| [Android](android/README.md) | MediaProjection、接收显示、触控与笔输入 | 运行需 API 24+、arm64；构建需 SDK 35、NDK 27.2 与 JDK 17 |
| [HarmonyOS](harmony/README.md) | 原生 ArkTS / NAPI、采集、编解码与显示 | 配置最低 6.1.0/API 23，目标 6.1.1/API 24；本轮 HAP 构建与设备验收待完成 |
| [iPadOS](ipados/README.md) | VideoToolbox 接收、系统选择器采集 | Xcode 和支持相应 API 的系统版本 |

表格描述源码范围。各方向的设备、签名和商店验收状态独立，当前主线未作为正式安装包发布。
Windows 可使用手动地址连接；新的附近设备选择仍待跨设备发现验收，Windows 接收端尚未广播自身。
Android APK 在兼容层运行不代表原生 HarmonyOS 已通过验收。
本轮在 5080 工作站执行 Windows 原生、WSL 和 Android 构建验证，GitHub 托管工作流仅保留手动入口，不会随提交自动运行。

## 开发与验证

- [协议和数据格式](proto/protocol.md)、[加密记录](proto/RECORD-SPEC.md)、[TCP 传输与 C ABI](transport/README.md)
- [网站模板](release/submission/mac-harmony/privacy-support/template/)、[验证工具](tools/README.md)、[文档索引](docs/README.md)

在 Linux 上可运行 `bash tools/check-source.sh` 验证便携模块。加 `--linux-media` 在隔离的 Xvfb 显示中检查编码、窗口完整性、配对和重连。详细要求见[验证说明](docs/SOURCE.md)。

欢迎提交可复现的问题和小范围修复。请先阅读[贡献指南](CONTRIBUTING.md)与[安全报告流程](SECURITY.md)。
