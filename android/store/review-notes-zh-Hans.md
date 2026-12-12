# AppGallery 审核说明草案（Android Standard）

> 本文件是提交前材料，不是商店已受理、已签名或真机通过的证据。

- Superconnect 免费使用，无需注册。提交包名为 `com.superconnect.receiver`，只提交正式签名的 Standard 版本。
- 应用可作为局域网投屏接收端；也可在用户每次通过 Android 系统 MediaProjection 对话框
  明确授权后发送本机屏幕。拒绝或撤销系统授权时不得继续采集。
- 首次使用局域网连接时需要设备与配套电脑位于同一可信网络。配对完成前不会接受媒体或
  输入；认证后的 CONTROL、VIDEO 与 INPUT 记录使用通用 Rust 内核的加密和重放保护。
- 接收端远程输入只在界面明确进入控制状态后生效，并必须保留本地退出与断线复位路径。
- Android 发送端仅提供画面共享。内部调试的手势服务在正式版停用。
- 审核测试应使用与本次版本匹配的 macOS companion；提交前把其公开下载 URL、版本号、
  SHA-256 和最短测试步骤写入 AppGallery 审核备注。
- 提交前补齐公开隐私和支持页面、正式签名 APK、实体 Android 设备收发验证、截图以及安装和升级记录。
