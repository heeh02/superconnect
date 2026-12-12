# Superconnect

在电脑、平板和手机之间传输画面。Rust 内核负责配对、加密、协议和会话状态，各平台负责采集、编解码、显示和输入授权。

[快速构建](#快速构建) · [平台支持](#平台支持) · [源码范围与外部依赖](docs/SOURCE.md) · [架构](docs/ARCHITECTURE.md) · [历史下载](https://github.com/heeh02/superconnect/releases) · [MIT](LICENSE)

**所有功能免费开放。** 无需注册或激活，直接选择“投出本机”或“接收画面”。Standard 是默认构建名称。不同平台支持的功能取决于系统能力、对端协商和本次授权。

## 下载免费预览版

[打开 v0.3.0-preview.3 下载页](https://github.com/heeh02/superconnect/releases/tag/v0.3.0-preview.3) · [历史兼容预览 v0.2.2](https://github.com/heeh02/superconnect/releases/tag/v0.2.2)

| 文件 | 如何使用 |
| --- | --- |
| Windows x64 ZIP | 解压后运行 `superconnect.exe`。此版没有 Authenticode 签名，下载后请核对 SHA-256。 |
| Android arm64 APK | 供测试设备试用，使用调试签名。如已安装不同签名的同包名应用，先保留原有数据。 |

本次更新优化了 Windows 高分辨率投屏。发送端直接写入编码缓冲区，并根据接收进度调节帧率，减少画面越看越慢的问题。Android 沿用上一版 APK，已安装该版本的用户只需更新 Windows。

将两台设备连到同一可信网络。在接收端准备接收，按需允许同网连接，再在发送端选择屏幕和接收地址。第一次连接时请核对对端，在系统提示中选择本次共享内容。先试只读镜像。只有双方都支持并同意的会话才能回传输入。停止后再切换方向。

预览版不含内部 root 包、G1 或 Windows–WSL 专用程序。已用本机真实桌面、隔离模拟器和 WSL 做持续投屏测试。[长测方法](windows/README.md#sustained-desktop-checks-with-the-normal-android-activity)可供复验。仍待跨设备真机和正式签名验收。转发到回环地址的 TCP 也需要认证，旧有线版本若无法配对，请两端一起更新。详见[支持说明](docs/SUPPORT.md)。

## 快速构建

安装 Git、rustup 和本机 C/C++ 编译工具。仓库通过 [rust-toolchain.toml](rust-toolchain.toml) 固定 Rust 版本。以下命令在仓库根目录运行。

```sh
git clone https://github.com/heeh02/superconnect.git
cd superconnect
cargo test --locked --manifest-path core/Cargo.toml --all-features
cargo test --locked --manifest-path transport/Cargo.toml
```

### 从源码体验 Windows 与 WSL 投屏

需要启用 WSLg 的 x86_64 Linux 和能跨 Windows / WSL 使用 127.0.0.1 的网络环境。两端各自安装 Rust 工具链。开发端使用隔离的身份和只读镜像模式，首次连接需要接收方确认。

1. 在 Windows 的 Visual Studio 2022 开发者终端中安装好 Windows SDK、CMake 和 Python 3。使用 Windows 文件系统中的源码副本构建。

   ```powershell
   cmake -S windows -B build/windows -G "Visual Studio 17 2022" -A x64 -DSUPERCONNECT_BUILD_WINDOWS_LINUX_DEVELOPMENT_INTERNAL=ON
   cmake --build build/windows --config Release --target superconnect_windows_linux_development_internal
   .\build\windows\Release\superconnect-windows-linux-development-internal.exe
   ```

2. 在 WSL 的源码目录中准备 C++17、X11 和 FFmpeg 8 开发库。FFmpeg 需要提供 libx264 编码器。Ubuntu 26.04 可使用 libx11-dev、libavcodec-dev、libavutil-dev、libswscale-dev。使用其他依赖目录时见 [Linux 说明](linux/README.md)。

   ```sh
   cargo run --release --locked --manifest-path linux/Cargo.toml --bin superconnect-linux-dev
   ```

3. **Linux 投到 Windows** 时，在 Linux 窗口按 **S**，在 Windows 主窗口确认这台设备。示例窗口只在分享时移动标记。再次按 **S** 停止。
4. **Windows 投到 Linux** 时，先停止上一方向。在 Windows 的“投出本机”选择显示器，填入 `127.0.0.1:8891` 并开始分享。Linux 出现配对提示时，核对设备后按 **Y** 接受，按 **N** 拒绝。按 **Esc** 停止 Linux 端，按 **R** 恢复监听。

Linux 仅采集指定的 X11 窗口。默认分享示例窗口，可用 `--capture-window XID` 指定其他窗口。进程退出后清除 Linux 临时身份，下次启动需重新配对。

## 平台支持

| 源码 | 主要实现 | 构建或验收条件 |
| --- | --- | --- |
| [Windows](windows/README.md) | WGC 桌面采集、Media Foundation、D3D11 | MSVC 与 Windows SDK，实际采集需要交互桌面 |
| [Linux / WSL](linux/README.md) | X11 窗口采集、H.264、离屏合成 | x86_64，当前开发端使用本机回环 |
| [macOS](mac/README.md) | 屏幕采集、扩展屏、视频接收 | Xcode、原生框架和相应 SDK |
| [Android](android/README.md) | MediaProjection、接收显示、触控与笔输入 | Android SDK 35、NDK 27.2 与 JDK 17 |
| [HarmonyOS](harmony/README.md) | ArkTS / NAPI、编解码与显示 | DevEco Studio、对应的 HarmonyOS SDK 和设备 |
| [iPadOS](ipados/README.md) | VideoToolbox 接收、系统选择器采集 | Xcode 和支持相应 API 的系统版本 |

表格描述源码范围。各方向的设备、签名和商店验收状态独立，当前主线未作为正式安装包发布。

## 开发与验证

- [协议和数据格式](proto/protocol.md)、[加密记录](proto/RECORD-SPEC.md)、[TCP 传输与 C ABI](transport/README.md)
- [网站模板](release/submission/mac-harmony/privacy-support/template/)、[验证工具](tools/README.md)、[文档索引](docs/README.md)

在 Linux 上可运行 `bash tools/check-source.sh` 验证便携模块。加 `--linux-media` 在隔离的 Xvfb 显示中检查编码、窗口完整性、配对和重连。详细要求见[验证说明](docs/SOURCE.md)。

欢迎提交可复现的问题和小范围修复。请先阅读[贡献指南](CONTRIBUTING.md)与[安全报告流程](SECURITY.md)。
