# Superconnect 线协议（Wire Protocol）v1

> 本文件描述五端共用的 frame/control 合同，Rust 是唯一 portable 编解码权威。
> 修改字节语义须同步对应 `proto/` 黄金向量、Rust 和受影响的平台消费者；平台名称不决定消息方向。

> SC-AUTH-v1 完成并交换 `auth_ack` 后，正式 Standard 路径必须先按
> [`RECORD-SPEC.md`](RECORD-SPEC.md) 封装后再传输后续 CONTROL、VIDEO、INPUT 帧。本文描述
> 记录层内部的 frame/control 语义；认证后的裸 frame 不再是允许的传输形态。

## 0. 设计目标
- 传输无关：协议只要求底层提供**一条 可靠 / 有序 / 双向 的字节流**（一个 TCP 连接即可）。
- 有线（`hdc fport` 经 USB）与无线（局域网 TCP）**用完全相同的协议与代码**，只有"连谁"不同。
- 在一条连接上**多路复用**多个逻辑通道（视频 / 输入 / 控制 …），各通道独立背压与丢弃策略。

## 1. 帧格式（Frame）
每条消息是一帧。固定 6 字节头 + 变长负载：

```
 0        1        2        3        4        5        6 ............ 6+len
+--------+--------+--------+--------+--------+--------+-------------------+
|channel | flags  |          length (u32, little-endian)               |   payload (length bytes)
+--------+--------+--------+--------+--------+--------+-------------------+
| u8     | u8     | byte0    byte1    byte2    byte3 |                   |
```

| 字段 | 类型 | 说明 |
|---|---|---|
| `channel` | u8 | 逻辑通道 ID（见 §2） |
| `flags` | u8 | 位标志（见 §3） |
| `length` | u32 LE | `payload` 字节数 |
| `payload` | bytes | 负载，长度 = `length` |

- 字节序：`length` 为**小端**。
- `MAX_FRAME_PAYLOAD = 16 MiB`（16777216）。超过即协议错误，应断开。
- 头长 `FRAME_HEADER_SIZE = 6`。

## 2. 通道（channel）
| 值 | 名称 | 方向 | 说明 |
|---|---|---|---|
| 0 | `CONTROL` | 双向 | 握手、能力协商、心跳、时钟同步、关闭。 |
| 1 | `VIDEO` | Source→Receiver | 编码后视频及已协商的帧身份前缀。 |
| 2 | `INPUT` | Receiver→Source | 仅在双方支持时传递触控 / 笔 / 键盘事件。 |
| 3 | `AUDIO` | 预留 | Phase 5。 |
| 4 | `STATS` | 双向 | 预留：码率/时延遥测。 |

## 3. 标志位（flags）
| 位 | 含义 | 适用通道 |
|---|---|---|
| bit0 `0x01` | `KEYFRAME`：该视频帧含 IDR/关键帧 | VIDEO |
| bit1 `0x02` | `CODEC_CONFIG`：该帧含参数集（SPS/PPS/VPS） | VIDEO |
| 其它 | 预留，发送置 0，接收忽略 | — |

## 4. CONTROL 通道（Phase 0）
CONTROL 负载为 **UTF-8 编码的 JSON**，含 `type` 字段。Phase 0 必须实现下列消息。

### 4.1 握手
连接建立后，initiator 先发 `hello`，responder 回 `hello_ack`。下方是 Mac→Harmony
的兼容字段示例，不是平台限制，也不代替 SC-AUTH、Record 和当前 capability intent 协商。

```jsonc
// Mac → Pad
{ "type": "hello", "role": "mac", "protocolVersion": 2, "app": "superconnect",
  "peerId": "<UUID>", "platform": "macos", "deviceName": "...",
  "supportedRoles": ["host"], "desiredRole": "host",
  "projectionMode": "extend",
  "capabilityNegotiationVersion": 1,
  "udpVideoVersion": 2,
  "caps": { "codecs": ["h264"], "maxWidth": 3840, "maxHeight": 2160, "hidpi": true } }

// Pad → Mac
{ "type": "hello_ack", "role": "pad", "protocolVersion": 2,
  "peerId": "<UUID>", "platform": "harmonyos", "deviceName": "...",
  "supportedRoles": ["receiver"], "acceptedRole": "receiver",
  "capabilityNegotiationVersion": 1,
  "udpVideoVersion": 2, "udpVideoPort": 8890,
  "caps": { "codecs": ["h264", "hevc"], "screenWidth": 2560, "screenHeight": 1600,
            "scale": 2.0, "pen": true } }
```
- **v2（向后兼容，附加）**：`protocolVersion` 升到 2，但 v2 端必须接受 v1 端——**缺省字段按 v1 默认**（发起方=host，应答方=receiver，即当前 Mac-host/Pad-receiver）。新增字段全部可选：`peerId`（每安装持久化的 UUID，信任/路由键，非传输地址）、`deviceName`、`platform`、`appVersion`、`desiredRole`/`supportedRoles`/`acceptedRole`（角色协商，为 v1 全平台互投预留）。JSON 附加字段，v1 端自动忽略。
- `projectionMode` 取 `extend` / `mirror` / `primary`，描述投屏源如何物化桌面。缺失按
  `extend` 处理；它是源端已授权的拓扑声明，接收端不得据此自行解锁付费能力。
- 若 `protocolVersion` 不一致：回 `{ "type":"error", "code":"version_mismatch", "message":"..." }` 后关闭。
- `udpVideoVersion/udpVideoPort` 是私有低延迟路径的可选协商字段。双方版本必须相同且端口大于 0 才启用 UDP；否则继续使用 TCP VIDEO。

#### 4.1.1 能力协商 v1（向后兼容附加）

双方在 `hello` / `hello_ack` 中同时声明 `capabilityNegotiationVersion: 1` 后，必须先完成
`offer → selection → commit`，才能把 Session 的 `COMMIT_CAPABILITIES` 操作标记为成功：

```jsonc
{ "type": "capability", "capabilityEnvelope": {
    "kind": "offer", "generation": "18446744073709551614", "version": 1,
    "capabilities": "66049", "offererRole": "host", "selectorRole": "receiver",
    "projection": "extend", "transport": "tcp" } }
```

- `generation` 与 `capabilities` 是无前导零的无符号 64 位十进制**字符串**，避免 JSON
  Number 丢失精度；`generation` 不得为 `0`。`selection` / `commit` 的 `capabilities` 为
  `"0"`。
- v1 固定 `offererRole=host`、`selectorRole=receiver`、`transport=tcp`；未知枚举、未知能力位、
  顺序错误、generation 不一致或产品未授权的投屏模式都必须 fail closed。
- `sc_capability_wire_encode_v1` / `sc_capability_wire_decode_v1` 是此 JSON 的唯一编解码权威；
  各平台适配器只映射固定 ABI record 并原样传递 Rust 返回的 CONTROL bytes，不得另写
  JSON parser、decimal codec 或 fallback encoder。
- 接收端以首个严格合法 `offer` 的 generation 创建 selector reducer；不能使用自己的本地
  Session generation，因为两端 generation 只在各自进程内有意义。
- 对端未声明 v1 时只允许 legacy `host → receiver + extend + tcp`。请求 `mirror` 或
  `primary` 时不得静默降级，必须拒绝连接。

### 4.2 心跳 / 往返时延（RTT）
```jsonc
{ "type": "ping", "seq": 1, "t0": 123456789 }   // 发起方单调时钟 μs
{ "type": "pong", "seq": 1, "t0": 123456789, "t1": 987654321 } // 回 t0 原值 + 自己的单调钟 t1
```
- `t0` / `t1` / `t2` 使用单调时钟微秒，存在时必须在 `1...2^53-1`，从而在所有平台的
  JSON 数字模型中保持精确；发起方收到 `pong` 后用本地发送记录计算 RTT，不跨设备直接相减。

### 4.3 时钟同步（Phase 1+，Phase 0 仅占位）
NTP 式：`ping(t0)` → 对端记 `t1`(收到)、`t2`(回发) → `pong(t0,t1,t2)` → 发起方记 `t3`。
`offset ≈ ((t1 - t0) + (t2 - t3)) / 2`，`rtt ≈ (t3 - t0) - (t2 - t1)`。用于给视频帧/输入事件打统一时间戳。

### 4.4 关闭
```jsonc
{ "type": "bye" }
```

### 4.5 视频参数（Source→Receiver）
Source 在 VIDEO 之前告知实际选择的编码参数，Receiver 据此配置解码器：
```jsonc
{ "type": "video_config", "codec": "h264", "width": 2560, "height": 1600 }
```
附加可选字段：`"hdr": "off"|"pq"`、`"lowLatency": bool`（媒体路径 hint）、
`"refreshRate": 60`（实际配置的编码帧率）。这些不是价格/版本档位；刷新率和 HDR 必须来自
实际编码、解码与协商能力，不能根据购买金额推导。

### 4.6 能力更新 / 重协商（Receiver→Source，向后兼容附加）
Receiver 面板发生变化（旋转 / 分辨率切换）时可上报新的 caps；Source 按已支持的拓扑决定
如何调整采集/编码，并用 `video_config` 告知实际新参数。`caps` 结构同 `hello_ack`；
是否支持动态调整由具体 Source 适配决定，不等价于所有平台都有虚拟显示器。
```jsonc
{ "type": "caps_update",
  "caps": { "codecs": ["hevc","h264"], "screenWidth": 1920, "screenHeight": 2880,
            "scale": 2, "refreshRate": 120, "pen": true } }
```

### 4.7 输入所有权安全释放（接收端→投屏源，向后兼容附加）

接收端退出远程输入、窗口失去焦点、输入钩子异常或连接即将关闭时，必须先通过可靠的
CONTROL 通道发送：

```jsonc
{ "type": "input_reset", "reason": "right_alt" }
```

投屏源收到后立即释放所有已注入但尚未抬起的鼠标键、键盘修饰键、触控及笔画。
`reason` 仅用于诊断，可取 `right_alt`、`focus_lost`、`hook_failure`、`disconnect`；
缺失时按 `peer_request` 处理。接收端本地恢复必须独立于网络结果，即使消息发送失败也
不能继续吞掉本机输入。

## 5. INPUT 通道（Phase 2/3，已实现）
固定 **44 字节**小端记录（便于 Swift/ArkTS/C++ 完全一致；黄金向量见 `vectors.json` `inputVectors`）：

```
type:u8 | tool:u8 | buttons:u8 | flags:u8
timestampMs:u64
x:f32 | y:f32            // 归一化 [0,1]，相对虚拟屏
pressure:f32            // [0,1]（设备原始值可能更大，注入端归一化）
tiltX:f32 | tiltY:f32   // 手写笔倾角，度 [-90,90]
scrollX:f32 | scrollY:f32
keyCode:u16 | pointerId:u16
```
- `type`: 0=touchDown 1=touchMove 2=touchUp 3=hover 4=keyDown 5=keyUp 6=scroll 7=zoom
- `tool`: 0=finger 1=pen 2=eraser 3=mouse
- `buttons`: 位掩码（bit0=主键/左键，bit1=次键）
- `pointerId`: 多点触控指针标识（v2 起；原 `reserved`，旧端写 `0`，字节布局不变、向后兼容）。
- 坐标归一化；Mac 侧映射到虚拟屏全局像素坐标后注入。**笔(tool=pen)** 携带 `pressure`/`tiltX`/`tiltY`，Mac 用 `CGEvent` 的 tablet 子类型注入压感（专业 app 后续走 DriverKit 虚拟数字化板）。
- `zoom` 事件用于捏合缩放：`buttons` 表示手势阶段（1=began、0=changed、2=ended），`scrollY` 携带每帧 magnification delta；`x/y` 可携带触摸锚点，触控板路径可置 0 表示在当前光标处缩放。
- Phase 3 后续可在 `flags` 标记"含历史采样点"，记录后追加高频采样数组（`GetHistory*`）。

## 6. VIDEO 通道
- 视频数据为 **Annex-B**（`00 00 00 01` 起始码）NAL，**一帧一个访问单元**；已协商的
  frame metadata 位于 Annex-B 前，见 §6.3。认证后的整体仍经过 SC-RECORD。
- 关键帧置 `KEYFRAME`(bit0)。**参数集（H.264 SPS/PPS）内联在关键帧的 Annex-B 负载最前面**（编码器实现），接收端整段喂解码器即可。
- `CODEC_CONFIG`(bit1) 与"负载前置 `ptsMonotonic:u64`"为**预留**，Phase 1 暂未启用（两端一致：均不发送/不解析）。后续若需独立参数集帧或显式 PTS，再同步两端与本文件。

### 6.1 私有低延迟 UDP v2

该模式保持 IDR 在可靠 TCP VIDEO 上、P 帧走 UDP。Mac 在每个 TCP IDR 前先发同一 TCP CONTROL：

```jsonc
{ "type": "video_epoch", "videoEpoch": 1234, "firstFrameSeq": 5678 }
```

接收端先建立 epoch 屏障，待该 IDR 已提交给解码器后才释放匹配 epoch、从 `firstFrameSeq` 连续开始的 UDP P 帧。
UDP v2 二进制头固定为 14 字节，小端布局：

| 偏移 | 字段 |
|---|---|
| 0 | version:u8 = 2 |
| 1 | flags:u8，bit0 表示 keyframe |
| 2 | fragIndex:u16 |
| 4 | fragCount:u16，至少为 1，fragIndex 必须小于 fragCount |
| 6 | frameSeq:u32 |
| 10 | gopEpoch:u32 |
| 14 | 本片 payload |

发送端对完整 SC-RECORD 密文进行分片；该头不代替记录认证。接收端允许 N+1 先于 N 的尾片
完成，直到 N+2 才判定依赖链缺失。`core/src/udp_video/` 是封包和重组的唯一实现，
`core/include/superconnect_udp_video.h` 是原生调用接口；`proto/vectors-private.json` 保留
既有字节向量。默认片载荷 1200 字节，合法空输入产生一个只有头的包。

恢复细节见 `docs/LOWLATENCY.md`；TCP frame 格式不变。这是可选传输路径，不是另一个
Free/VIP 产品。

### 6.2 可靠锚点恢复事务 v1

声明 `mediaRecoveryVersion: 1` 的接收端支持严格恢复事务。发生可选媒体路由丢包、积压或
依赖链失效时，发送端必须暂停该路由，并将下列 CONTROL 与对应 TCP IDR 作为一个有序逻辑
消息提交；CONTROL 必须紧邻并位于 VIDEO 之前：

```jsonc
{ "type":"recovery_anchor", "schemaVersion":1,
  "streamGenerationHi":4275878552, "streamGenerationLo":1985229328,
  "recoveryIdHi":4294967295, "recoveryIdLo":1, "sourceFrameId":2309737967 }
```

接收端仅在 native decoder 接受完全匹配的 IDR 后回复 `anchor_accepted`，在 decoder 输出
同一 IDR 后回复 `anchor_output`；两条回复携带完全相同的五个身份字段和 `schemaVersion`。
发送端的本地 TCP completion 只表示本地可靠发送终态，绝不越过接收端屏障。只有严格匹配的
`anchor_output` 才可恢复依赖 P 帧路由。64 位 generation/recoveryId 拆成高低两个 UInt32，
禁止用 JSON Number 直接承载 UInt64。重复、过期、乱序消息必须幂等忽略；超时有限重试后
回退全可靠 TCP。未声明 v1 的旧端不得启用依赖帧可选路由。跨端黄金向量见
`proto/media-recovery-v1.json`。

对端的匹配反馈可能先于本地写完成回调被调度；Rust 接受这一真实因果顺序，不需要平台另设
等待缓存。不得把本地入队伪造成完成，也不得丢弃已经匹配的远端输出事实。
纯 TCP Source 没有可选路由需要暂停，可以继续请求/发送普通可靠关键帧。只有对端明确声明
`mediaRecoveryVersion: 1` 时才使用上述 anchor 事务；未声明的接收端不接收该扩展。

### 6.3 已协商的帧身份前缀

`frameMetaVersion` 决定使用 v1（16 字节）或 v2（24 字节）前缀。布局来自
`core/src/wire/video_meta.rs`，C 调用合同为 `core/include/superconnect_video_meta.h`：

| 偏移 | v1 | v2 |
|---|---|---|
| 0..1 | `SM`（`0x53 0x4d`） | 同左 |
| 2 | 版本 `1` | 版本 `2` |
| 3 | bit0 synthetic、bit1 keyframe | 同左 |
| 4 | sourceFrameId:u32 | streamEpoch:u64 |
| 8 | captureTimeMs:u32 | （streamEpoch 续） |
| 12 | accessUnitSeq:u32 | sourceFrameId:u32 |
| 16 | Annex-B 数据起点 | captureTimeMs:u32 |
| 20 | — | accessUnitSeq:u32 |
| 24 | — | Annex-B 数据起点 |

整数均为小端。前缀标志与外层 Frame flags 是不同字段。v1 没有 streamEpoch，解码结果为 0；
恢复事务用 v2 的 streamEpoch/sourceFrameId 对齐 anchor 身份，不以 receiver 本地会话编号替代。
没有 `SM` 是无前缀数据；出现 `SM` 后版本错误或截断是 malformed，不能当作普通 NAL。

## 7. 背压与丢弃
- VIDEO：各原生媒体 owner 保持有界队列，并对完整访问单元记录发送或丢弃；具体队列容量
  是平台实现/调优参数，不是 wire 常量。丢失依赖帧时请求关键帧恢复，不发送半个访问单元。
- INPUT：有界 FIFO，**绝不丢点击/按键**；鼠标移动可合并。
- 写操作在独立线程/队列，socket 写满**不得阻塞**采集或输入采集线程。

## 8. 一致性测试
`proto/vectors.json` 给出确定性"黄金帧"。任一实现的 `encode(channel,flags,payload)` 必须**逐字节**等于 `frameHex`，`decode(frameHex)` 必须还原出相同三元组。Swift 测试与 C++ 主机测试都对其断言（见各自 README）。
