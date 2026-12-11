# Standard 商店媒体与审核材料清单

本清单只管理素材，不替代签名、实体设备、商店回执或付费购买证据。四个商店均发布同一
Standard 家族，没有 Free/VIP 构建或订阅；CNY 28.00 Supporter 与 CNY 68.00 all-device
是一次性权益，CNY 666.00 需求服务不作为商店运行时商品。

每个平台在提交前都必须准备并归档：

1. 商店要求尺寸的应用图标、功能图和原始无压缩截图；保留生成设备、OS、语言、方向、
   build/version 和原图 SHA-256。
2. 至少覆盖空闲页、配对确认、已连接画面、本地退出/断开控制和权限解释；只展示该平台
   实际实现且由同一签名候选验证过的能力。
3. 截图不得包含调试菜单、假设备、个人 IP/序列号/账户、测试密钥、终端窗口或未发布功能。
4. 在物理 capture-to-present 与 input-response 证据完成前，不得写“超低延迟”、具体毫秒、
   120 Hz、零延迟或类似可量化承诺。
5. Android、HarmonyOS 与 iPadOS 发送端必须显示各自的系统授权/选择边界；Windows 首版
   截图不得暗示尚未实现的发送方向。
6. iPadOS Source 仅可在 iPadOS 27+ 的签名实体设备证据完成后展示，并必须体现系统内容
   选择器；任何素材都不得暗示后台静默捕获或跨 App 系统级输入注入。
7. 审核备注必须给出配套 macOS companion 的公开 HTTPS 下载地址、版本、SHA-256、签名/
   notarization 状态和最短可复现步骤。
8. 每次 artifact 字节、商店文案或能力声明变化后重新核对素材；旧素材不能继承新 build 的
   证据状态。

平台草案位于 `android/store/review-notes-zh-Hans.md`、
`harmony/store/review-notes-zh-Hans.md`、`ipados/store/review-notes-zh-Hans.md` 和
`windows/store/review-notes-zh-Hans.md`。正式提交后另存商店 listing ID、价格/地区截图、审核
版本、回执和测试购买记录，不把它们直接提交到公开仓库。
