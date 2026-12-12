# AppGallery 审核说明草案（HarmonyOS Standard）

> 状态：`TEMPLATE`。本文件是离线提交前材料，不是 App Pack 已签名、已上传、已受理或真机
> 通过的证据。下列阻断占位必须由同一最终源码与产物的真实证据替换后才能用于审核。

## 发布证据绑定

- macOS companion 公开 HTTPS URL：`<BLOCKED_PUBLIC_COMPANION_HTTPS_URL>`
- macOS companion 版本：`<BLOCKED_COMPANION_VERSION>`
- macOS companion SHA-256：`<BLOCKED_COMPANION_SHA256>`
- 公开隐私政策 URL：`<BLOCKED_PUBLIC_PRIVACY_HTTPS_URL>`
- 公开支持 URL：`<BLOCKED_PUBLIC_SUPPORT_HTTPS_URL>`
- 本次提交源码 SHA：`<BLOCKED_SOURCE_SHA>`
- HarmonyOS App Pack SHA-256：`<BLOCKED_ARTIFACT_SHA256>`

## 产品与能力边界

- 所有功能均免费开放，无需登录即可选择投出本机或接收画面。系统许可与设备配对仍需用户确认。
- HarmonyOS bundle 为 `com.superconnect.pad`；正式源码根、产物标记和发布清单均为
  `standard`。
- 本次唯一审核方向是 Mac source → HarmonyOS receiver：Mac 选择画面，HarmonyOS 应用在
  完成配对与认证后显示画面，并可在用户进入应用内控制状态后把触控、键盘和手写笔事件返回
  给已认证的 Mac。
- 审核文案和素材只描述上述单一方向，不包含跨应用系统级控制、具体帧率或量化延迟承诺。
- 配对完成前不会接受媒体或输入；认证后的 CONTROL、VIDEO 与 INPUT 记录使用通用 Rust
  内核的加密与重放保护。

## 权限说明

1. 局域网相关权限用于绑定接收端、发现同一网络中的 companion，并承载认证后的会话数据。
2. 蓝牙权限只用于可选的附近设备发现提示；拒绝后仍可使用 mDNS 或手工地址连接。蓝牙不
   承载画面、输入或配对密钥，也不替代配对确认。
3. 屏幕录制权限只在用户主动点击“连接并共享屏幕”后使用。系统选择器负责确认共享屏幕，
   应用关闭麦克风采集；停止共享、断开连接、离开页面或进入后台都会结束录制。
4. 触控、键盘、鼠标和手写笔只在 Superconnect 前台界面明确进入控制状态后采集并回传；
   暂停、退出全屏、断线或退出应用都会释放输入所有权。
5. 每台已批准 Mac 的配对密钥保存在 HarmonyOS Asset 安全存储中。用户移除设备时，应用先
   等待密钥删除成功，再从已配对列表移除记录。
6. 应用不保存屏幕录像，不上传遥测；配对状态禁止随应用备份恢复。

## Wi-Fi 配对步骤

> `TEMPLATE` 阻断项：步骤 1 中的 companion URL、版本和 SHA-256 必须与“发布证据绑定”一致；
> 最终审核联系人必须用同一签名候选在实体设备上复跑这些步骤。

1. 从上述公开 HTTPS URL 下载并打开指定版本的 macOS companion，核对下载文件 SHA-256。
2. 在 Mac 系统设置中授予 companion 屏幕录制权限，然后在应用内选择要显示的屏幕。
3. 在 HarmonyOS 设备上打开 Superconnect，开启应用内“无线模式”。若附近发现不可用，可
   在 Mac companion 中手工输入 HarmonyOS 应用界面当前显示的局域网地址；审核记录不得
   保存该实际地址。
4. Mac 发起连接后，在 HarmonyOS 配对提示中核对非个人化审核设备名称并点击“允许”。
5. 等待状态进入已认证且已连接，再确认 Mac 画面出现在 HarmonyOS 应用中。
6. 需要验证输入时进入全屏控制状态；随后使用应用内暂停或退出控件确认本地操作仍可恢复。

## 断开与本地退出

> `TEMPLATE` 阻断项：最终审核记录必须包含断开步骤的实体设备结果和对应源码/产物哈希。

1. 在 HarmonyOS 应用内暂停输入或退出全屏，确认输入立即回到本地设备。
2. 在 Mac companion 停止投屏，或在 HarmonyOS 应用关闭无线模式。
3. 确认 HarmonyOS 页面返回等待状态，旧会话不再显示画面或转发输入。
4. 如需撤销长期配对，在已配对设备列表点击“移除”；删除成功后下一次连接必须重新确认。

## 仍未完成的外部材料

- AppGallery 应用标识与地区配置。
- 正式发布证书、profile、签名 App Pack 与发布回执；
- 可公开访问的 companion、隐私及支持 URL。
- 与最终源码和产物绑定的实体 HarmonyOS 设备截图及验收证据；
- 安装、升级和逐方向真机记录。
