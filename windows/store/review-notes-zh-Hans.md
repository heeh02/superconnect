# Microsoft Store 审核说明草案（Windows Standard）

> 本文件是提交前材料，不是 MSIX 已签名、Partner Center 已受理或真机通过的证据。

- Standard 产品没有免费投屏档、广告、订阅、试用档位或本地解锁。安装后可通过
  Microsoft Store 一次性购买 CNY 6.00 支持档或 CNY 66.00 全设备互联档；本地 license
  不直接授权，必须经服务端验证并恢复签名授权。
- Windows 仅有一个 Standard 全信任 MSIX/`superconnect.exe`；不存在 Free/VIP 可执行文件或
  安装图。
- 当前可审核方向是 Windows 接收端：与同一局域网内已配对的 Mac companion 建立 TCP
  会话，接收 H.264 视频并显示；进入控制状态后可回传鼠标和键盘事件。
- Windows 当前不宣传发送端、UDP、HEVC、HDR、指定刷新率或具体端到端延迟。
- 首次启动可能出现 Windows 防火墙“专用网络”提示；拒绝网络权限时局域网接收不可用。
- Right Alt 是远程控制时的本地退出键；Windows 键、锁屏、休眠、失焦和断线均应释放本地
  输入所有权。
- 已验证账号可在应用内账户设置中二次确认“删除账号与授权数据”。只有许可服务返回 204
  后才清除邮箱会话、DPAPI 授权与结账引用并停止 Receiver；删除不自动退款。公开直装和
  商店 metadata 使用同一正式服务的 `/account/delete` HTTPS 入口。
- 审核测试应使用与本次版本匹配的 macOS companion，并通过手工输入 Windows 局域网地址
  连接；提交前补入 companion 公开下载 URL、版本号、SHA-256 和完整操作步骤。
- 提交前仍须补齐：Partner Center 身份、公开隐私/支持 URL、正式签名 MSIX、CNY 6.00 /
  CNY 66.00 商品与地区、公开账号删除 URL、Windows 11 实机收发/安装/升级证据、商店截图和购买/恢复/退款/
  撤销/账号删除记录。全设备档不得在对应方向证据完成前销售。
