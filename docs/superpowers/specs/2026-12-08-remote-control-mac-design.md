# 手机远程控制电脑 VPN（方案 C1：局域网 Bonjour + Tailscale 直连）— 设计文档

日期：2026-12-08
状态：已批准（实施计划已生成，待确认执行方式）

---

## 1. 背景与意图（Why）

用户在日常工作流中，经常从 iPhone 通过 `herdr`、`rex` 等工具远程驱动 Mac 上运行的 AI 模型与开发任务。当 Mac 端的轻舟 VPN 断开、或当前代理节点失效/假死时，Mac 侧对外网络中断，导致远端 AI 任务直接卡死，而此时用户不在电脑前，无法手动开关 VPN 或切换可用节点。

本特性在轻舟 iOS 端与 macOS 端之间建立一条**低延迟、零中转服务器、端到端加密**的远程控制通道：
- **在局域网内**：同 Wi-Fi 下自动发现并物理直连 Mac（1–5 ms），**无需关闭手机端轻舟 VPN、无需开启手机端 Tailscale**；
- **在非局域网下**：通过用户现有的 **Tailscale 私网 IP（`100.64.0.0/10`）**（或自定义固定主机/IP）实时直连 Mac；
- **在 Mac 当前节点彻底失效时**：通过 TUN 路由豁免与 Tailscale 控制面直连逃生机制，确保控制通道不被坏节点拖死，随时可从手机把 Mac 救回来。

---

## 2. 目标、非目标与反目标

### 2.1 目标（Goals）
1. **核心远程控制能力（仅限轻舟 VPN 范围）**：
   - 查看 Mac 实时状态：VPN 开关状态、切换中状态、实际生效节点/协议、代理模式、已连接时长、定时截止、节点疑似故障告警、双出口公网 IP（直连/节点出口）。
   - 控制 Mac VPN 开关（开启 / 断开）。
   - 切换 Mac 代理模式（全局 / 规则 / 直连；若 Mac 开启了分流方案锁定规则模式，界面诚实展示锁定原因并禁用越界操作）。
   - 浏览与搜索 Mac 节点列表（名称、地区、协议、直连延迟、经代理延迟、倍率、排除标记）并一键切换节点（复用 Mac 端既有 `select(_:)` → 零断流原地换出口或全量重启逻辑）。
   - **一键择优救网**：远程触发 Mac 的 `autoSelectBestNode(origin: .manual)`，实时回传择优报告摘要与最终切换结果。
2. **双路径直连与自动切换（方案 C1）**：
   - 局域网：基于苹果原生 Bonjour（`_qingzhou-ctrl._tcp`）自动发现并优先直连。
   - 非局域网：自动回退连接配对时保存的 Tailscale IP（Mac 端配对时自动从本机 `utun` 网卡探测 `100.64.0.0/10` 地址写入二维码）或用户手动填写的固定地址/端口。
   - 界面明确展示当前连接通道与实时延迟（如 `局域网直连 · 3 ms` / `Tailscale · 42 ms`）。
3. **节点挂死时的逃生可达性**：
   - 将 Tailscale 私网段（`100.64.0.0/10`、`fd7a:115c:a1e0::/48`）加入 TUN 排除路由（`excludedRoutes`）与规则/全局双模式直连豁免，防止 Tailscale 数据面流量误入轻舟隧道。
   - 在 Mac 远程控制设置中提供**「节点异常时保持 Tailscale 逃生直连」**开关（随远程控制开启默认启用），在规则与全局模式下放行 `tailscale.com` 与 `tailscale.io` 直连，避免坏节点把 Mac 侧 Tailscale 控制面或 DERP 重连卡死。
4. **零信任局域网/私网安全**：
   - 默认关闭（Mac 端显式 opt-in 才监听端口）。
   - 256-bit 预共享密钥（PSK）经二维码/配对链接交换，仅存于双端系统钥匙串（Keychain），绝不进入明文 `state.json`、iCloud Vault 或日志。
   - 会话层采用临时 `Curve25519` ECDH + PSK 绑定 `HKDF-SHA256` 双向认证 + `ChaChaPoly` AEAD 分帧加密与单调递增序号防重放。
   - 协议层**永不传输任何节点凭据**（无 `host`、无 `port`、无 `password`、无 `parameters`、无 `shareLink`、无 WireGuard 私钥）。
   - 支持一键「重置配对密钥」立即吊销所有旧配对设备，支持单 IP 鉴权失败限流。

### 2.2 非目标（Non-Goals）
- **不包含** Mac 系统级电源与桌面控制（锁屏、休眠、关机、Wake-on-LAN、终端执行命令等）。
- **不包含** 自建公网中转服务器（WebSocket Relay / Cloudflare Workers 等），用户已明确选择无中转站的 C1 方案；但传输层抽象保持干净，未来如需扩展中转传输无需推翻加密与业务协议。
- **不包含** 在 iOS 主 App 内嵌用户态 Go `tsnet`（严格遵守 `AGENTS.md` 主 App 严禁引入 Go 运行时的冷启动红线）。
- **不包含** v1 阶段从手机远程增删改 Mac 的节点、订阅或规则（仅做状态观测与运行控制）。
- **不包含** Mac 控制 iPhone 的反向能力。

### 2.3 反目标（Anti-Goals）
- 绝不在局域网或 Tailscale 端口暴露明文或无鉴权接口。
- 绝不把配对密钥、配对设备列表或 Mac 监听开关写入 `Persistence.Snapshot` / `CloudVault`（防止跨设备 iCloud 恢复互相覆盖或泄漏密钥）。
- 绝不干扰 Mac 既有 `utun4` 正常代理、分流方案（Split-Exit）或 `pf` 断网开关（Kill Switch）语义。
- 绝不在非局域网连不上时只显示模糊转圈：必须明确提示「若不在局域网，请确认手机已开启 Tailscale，且 Mac 轻舟正在运行」。

---

## 3. 备选方案与取舍记录（Approaches）

在设计阶段评估了三套跨网方案：

| 方案 | 局域网通道 | 非局域网通道 | 延迟 | 核心优点 | 核心代价 / 舍弃原因 |
|---|---|---|---|---|---|
| **方案 A** | Bonjour 加密直连 | CloudKit 私有数据库 + APNs 静默推送 | 1–3 秒 | 零服务器，同 Apple ID 开箱即用，不占 iOS VPN 槽位 | 同步仍为异步推送非实时长连接；依赖同一 Apple ID 与 Apple 后台新增 CloudKit 能力 |
| **方案 B** | Bonjour 加密直连 | 复用现有 iCloud Drive 文件信箱 | 10–60 秒（易被节流） | 零服务器、零后台改动 | `bird`/`cloudd` 文件同步延迟高且不可控，不适合实时救网 |
| **方案 C2** | Bonjour 加密直连 | 自建轻量端到端加密 WebSocket 中转 + Mac 绑物理网卡 `en0` | 局域网 1–5 ms / 跨网 50–180 ms | 手机不用关轻舟 VPN，Mac 节点死透也能经 `en0` 穿透物理网救回 | 需要用户自备/维护中转服务（VPS 或 Workers 自定义域名） |
| **方案 C1（已选定）** | **Bonjour 加密直连** | **Tailscale 私网直连 / 自定义固定地址** | **局域网 1–5 ms / 跨网 P2P 20–60 ms / DERP 80–200 ms** | **零中转服务器、实时双向通信、复用用户已在用的 Tailscale 生态、无 Apple ID 绑定** | **iOS 单 VPN 槽位限制：手机离开局域网且仅走 Tailscale 救网时需临时开启手机端 Tailscale（会顶掉手机轻舟，救完切回即可）** |

用户明确确认**没有自建中转站、偏好实时直连并已在手机与电脑稳定使用 Tailscale**，因此选定 **方案 C1**。

---

## 4. 架构与模块边界

严格遵守 [AGENTS.md](../../../AGENTS.md) 的自上而下依赖隔离（`QingzhouApp` 不依赖 `XrayCore`；零新增第三方依赖；Swift 6.0 严格并发）：

```
QingzhouCore（纯模型 + 加密协议 + 帧编解码 + 配对 URI + 限流器，零 IO/UI）
  ├── RemoteControlModels.swift       # Snapshot / NodeSummary / Request / Response / Event / PairingPayload
  ├── RemoteControlCrypto.swift       # Curve25519 + PSK HKDF-SHA256 双向握手 + ChaChaPoly 单调序号帧加解密
  ├── RemoteControlFraming.swift      # 4 字节大端长度前缀流式分帧（上限 1 MiB）
  └── RemoteAuthRateLimiter.swift     # 每 IP 鉴权失败滑窗限流（60s 内 5 次失败封禁 5 分钟）

QingzhouLogging
  └── LogSanitizer.swift              # 脱敏 `qingzhou-remote://` 配对链接，防止密钥落日志

XrayConfig（纯 Swift，无 LibXray 依赖）
  ├── XrayConfigComposer.swift        # 100.64.0.0/10 + fd7a:115c:a1e0::/48 全模式直连；支持 bypassTailscaleControl
  └── SplitExitPlan.swift             # 同步兼容 fd7a:115c:a1e0::/48 与可选 bypassTailscaleControl（非 guardRelay 时生效）

Apps/Tunnel-Shared
  └── PacketTunnelProvider.swift      # excludedRoutes 排除 100.64.0.0/10 与 fd7a:115c:a1e0::/48；读取 bypassTailscaleControl

QingzhouApp（Network.framework 服务端/客户端 + Keychain + 本地持久化 + SwiftUI 视图）
  ├── RemoteControl/
  │   ├── RemoteControlKeychain.swift       # Keychain 存取 PSK（支持内存实现注入供单测）
  │   ├── RemoteControlLocalStore.swift     # 独立本地文件存储（不进 Persistence.Snapshot / iCloud）
  │   ├── RemoteControlNetworkAddresses.swift # 读取本机 LAN IPv4 与 Tailscale 100.64.0.0/10 地址
  │   ├── RemoteControlServer.swift         # macOS：NWListener + Bonjour 广播 + 会话管理 + AppState 调度
  │   ├── RemoteControlClient.swift         # iOS：NWBrowser + 局域网/Tailscale 竞速建连 + 重连/心跳
  │   ├── AppState+RemoteControl.swift      # AppState 生命周期集成（随启停/设置变更同步服务与快照推送）
  │   ├── SettingsRemoteControlSection.swift # macOS 设置页「高级网络」内远程控制卡片 + 配对二维码
  │   └── RemoteControlView.swift           # iOS 手机遥控 Mac 控制台（Hero 卡 + 一键择优救网 + 节点列表 + 配对管理）
  └── HomeView.swift / SettingsView.swift / RootView.swift # 入口挂载

Apps/project.yml + Apps/App-Shared/Localizable.xcstrings + InfoPlist.xcstrings
```

---

## 5. 详细协议与安全设计

### 5.1 传输与分帧
- 基于 `Network.framework` 的原生 TCP 流（`NWListener` / `NWConnection`，启用 `noDelay = true`）。
- 每条帧格式：`[4 字节大端 UInt32 负载长度 N][N 字节负载]`。
- 单帧最大长度上限：`1_048_576` 字节（1 MiB）；收到 `N == 0` 或 `N > 1_048_576` 立即断开连接。
- 单个远程客户端连接握手超时 **5 秒**；Mac 端同时允许最多 **4 个活跃连接**（超出时按最近不活跃驱逐或拒绝新连接）。

### 5.2 双向认证与前向安全握手（基于 CryptoKit）
配对双方持有同一份 32 字节随机预共享密钥 `PSK`。每次 TCP 建连均执行全新 3 步握手：
1. **ClientHello**（明文 JSON 帧）：
   - `v: 1`、`type: "clientHello"`、`deviceID: UUID`（目标 Mac ID）、`clientPubKey: Data(32B)`（临时 `Curve25519` 公钥）、`clientNonce: Data(32B)`。
2. **ServerHello**（明文 JSON 帧）：
   - Mac 校验 `deviceID` 一致后生成临时 `Curve25519` 密钥对与 `serverNonce: Data(32B)`；
   - 计算 `transcript = SHA256(v || deviceID || clientPubKey || clientNonce || serverPubKey || serverNonce)`；
   - 计算 `serverProof = HMAC-SHA256(key: PSK, data: "qz-rc-v1-server" || transcript)`；
   - 返回 `serverPubKey`、`serverNonce`、`serverProof`。
3. **ClientAuth**（明文 JSON 帧）：
   - 手机以常量时间验证 `serverProof`（防止连到伪造服务或旧密钥），通过后计算 `clientProof = HMAC-SHA256(key: PSK, data: "qz-rc-v1-client" || transcript)` 并发送。
   - Mac 以常量时间验证 `clientProof`；验证失败则记入 `RemoteAuthRateLimiter`（同一源 IP 在 60 秒内累计 5 次失败即拉黑 5 分钟）并立即断开。
4. **派生双向会话密钥**：
   - `sharedSecret = Curve25519.sharedSecretFromKeyAgreement(...)`
   - `ikm = sharedSecret || PSK`（即使未来 PSK 泄漏，历史抓包仍具备前向安全性）
   - `salt = clientNonce || serverNonce`
   - `c2sKey = HKDF<SHA256>(ikm, salt, info: "qz-rc-v1-c2s", outputByteCount: 32)`
   - `s2cKey = HKDF<SHA256>(ikm, salt, info: "qz-rc-v1-s2c", outputByteCount: 32)`
5. **加密数据帧**：
   - 握手完成后所有应用层 JSON 经 `ChaChaPoly.seal(plaintext, using: dirKey, nonce: 4 字节 0x00 || 8 字节大端单调递增 UInt64 序号)` 加密，帧负载为 `combined`（ciphertext + 16 字节 Poly1305 tag；nonce 不必在包头重复传，双方各自维护严格递增的发送/接收序号；任一包解密失败或序号达到上限即立即断开连接）。

### 5.3 应用层消息与数据脱敏红线
- **客户端请求（`RemoteControlRequest`）**：
  - `id: UUID`
  - `action`:
    - `getSnapshot`
    - `setVPN(enabled: Bool)`
    - `selectNode(nodeID: UUID)`
    - `setProxyMode(mode: ProxyMode)`
    - `autoSelectBestNode`
    - `ping`
- **服务端下行信封（`RemoteControlServerEnvelope`）**：
  - `.response(RemoteControlResponse)`：`requestID: UUID`、`ok: Bool`、`message: String?`、`errorMessage: String?`、`snapshot: RemoteMacSnapshot?`
  - `.event(RemoteControlEvent)`：`.snapshotUpdated(RemoteMacSnapshot)`（Mac 端关键状态变化时自动推送，节流 ≤ 2 次/秒）。
- **状态快照（`RemoteMacSnapshot` — 严格零凭据）**：
  - 顶层：`macDeviceID`、`macName`、`capturedAt`、`isVPNRunning`、`isSwitchingTunnel`、`vpnStatusRaw`、`proxyMode`、`isSplitExitLocked`、`splitExitBlockedReason`、`currentNodeID`、`appliedNodeID`、`appliedNodeName`、`appliedProtocol`、`connectedSince`、`autoStopDeadline`、`tunnelError`、`healthSuspectNodeName`、`healthSuspectReason`、`directIP`、`proxyIP`、`proxyCountry`、`nodes: [RemoteNodeSummary]`。
  - `RemoteNodeSummary` **仅含**：`id`、`name`、`region`、`protocolType`、`lastLatencyMs`、`lastProxiedLatencyMs`、`isExcluded`、`effectiveRate`（**绝不包含**服务器地址 `host`、端口 `port`、密码 `password`、协议 `parameters` 或分享链接）。

### 5.4 指令执行语义（Mac 端）
- 所有指令在 Mac 端 `@MainActor` 上直接复用既有 `AppState` 权威方法，不另造旁路：
  - `setVPN(true)` → `await state.startTunnel()`（若 `tunnelError != nil` 则 `ok = false` 并带回可读错误）
  - `setVPN(false)` → `await state.stopTunnel()`
  - `selectNode(id)` → 查找节点，存在且未处于 `isSplitExitModeLocked` 时调用 `state.select(node)` 并等待本轮切换完成（若处于分流锁定，返回明确错误提示「Mac 已开启分流方案，当前出口由分流设置固定」）
  - `setProxyMode(mode)` → 若受分流锁定或无节点直连校验拦截，返回明确错误；否则执行 `state.setProxyMode(mode)`
  - `autoSelectBestNode` → 若处于分流锁定，返回明确提示；否则执行 `await state.autoSelectBestNode(origin: .manual)` 并把 `lastSelectionReport?.summary` 放入 `response.message` 返回。
- 串行控制动作（如正在切换节点/测速择优时收到重复指令）遵守 `AppState` 自身防抖与重入保护，不会并发打架。

---

## 6. 配对、本地存储与跨网连接策略

### 6.1 配对格式与存储隔离
- **配对 URI（二维码内容，v1 仅作为 App 内扫码/粘贴载荷，不注册系统 `CFBundleURLTypes`）**：
  `qingzhou-remote://pair?v=1&id=<macUUID>&name=<percentEncodedMacName>&port=<uint16>&secret=<base64url32B>[&ts=<100.x.y.z>][&lan=<192.168.x.x>]`
  - **架构决策（不注册系统 URL Scheme）**：v1 仅通过轻舟内置扫码器（`QRCodeScannerView`）或「粘贴配对链接」按钮解析，不在 `Apps/project.yml` 中注册外部 `CFBundleURLTypes`，避免外部网页或第三方 App 静默拉起伪造配对请求并扩大攻击面。
  - `LogSanitizer.redact(_:)` 同步新增 `qingzhou-remote://` 脱敏规则，确保任何日志或崩溃输出不泄露 `secret`。
- **本地存储（严格独立于 `Persistence.Snapshot` 与 iCloud Vault）**：
  - macOS：`remote-control-server.json`（POSIX `0600`）存 `{ enabled, preferredPort (默认 19527), deviceID, tailscaleControlBypassEnabled (默认 true) }`；32 字节 `secret` 存 macOS Keychain（`service: com.sbraveyoung.qingzhou.remote-control`，`account: server-psk`）。
  - iOS：`remote-control-peers.json`（`.completeFileProtectionUntilFirstUserAuthentication`）存已配对 Mac 数组 `[PairedMacPeer]`（`deviceID`、`displayName`、`port`、`tailscaleHost`、`manualHost`、`lanHintHost`、`pairedAt`）；每台 Mac 的 32 字节 `secret` 单独存 iOS Keychain（`account: peer-<deviceID>`）。
  - **`lanHintHost` 语义（架构决策：仅同物理子网兜底）**：`lanHintHost` 用于配对页信息展示，且仅在启用局域网模式、Bonjour 未发现目标且本机活跃物理网卡（`en*`）与 `lanHintHost` 同属一个有效子网时作为 mDNS 组播丢包兜底直连（同时忽略未验证 `lanHintHost` 的鉴权失配，绝不阻断 Tailscale 回退或在陌生子网下探测）；在非同子网的陌生 Wi-Fi 下永不自动拨号。
  - **为什么不放进 `Settings`**：`Settings` 会随 `CloudVault` 自动镜像到 iCloud 并在设备间恢复；拆成独立本地文件 + Keychain，彻底杜绝密钥上云与跨设备恢复覆盖配对状态。
  - **密钥重置**：Mac 点击「重置配对密钥」→ 生成新 32 字节密钥覆盖 Keychain → 立即断开所有现存客户端连接 → 刷新二维码；旧手机再连会在握手阶段被拒绝并提示「配对密钥已重置，请重新扫码配对」。

### 6.2 局域网 + Tailscale 智能连接竞速（iOS 端）
Mac 端 `NWListener` 绑定全部本地接口（同时监听 LAN 网卡与 Tailscale `utun` 网卡；默认端口 `19527`，若被占用自动回退随机可用端口并实时同步到 Bonjour TXT 与配对二维码），并通过 Bonjour 广播 `_qingzhou-ctrl._tcp`（TXT 仅含非敏感 `id=<deviceID>&v=1`）。

iOS 端打开控制页并选中已配对 Mac 时：
1. **启动 `NWBrowser(.bonjourWithTXTRecord)` 扫描 `_qingzhou-ctrl._tcp`**（限定物理网卡 `prohibitedInterfaceTypes = [.other, .cellular]` 避开活跃 VPN `utun` 劫持），按 TXT `id == peer.deviceID` 精确匹配目标 Mac。
2. **分阶段竞速拨号（Staggered Happy Eyeballs）**：
   - **候选集**：① 当前局域网内由 Bonjour 实时发现且 `id == peer.deviceID` 的端点（`prohibitedInterfaceTypes = [.other, .cellular]` 直走物理网卡，手机开任意 VPN 模式均直通）；② 0.6 秒后并行启动的回退集合——用户指定的 `manualHost`，否则为「同物理子网校验通过的 `lanHintHost`（防路由器屏蔽 mDNS 组播，且鉴权失配不触发全局 `authFailed`）」与 `tailscaleHost` 并行竞速。
   - **优先路径（局域网）**：一旦 Bonjour 发现目标 Mac，立刻直连 Bonjour 端点（1–5 ms，手机开着轻舟 VPN 也可直通）。若 1.2 秒内未完成认证握手，则并行尝试回退路径。
   - **快速回退（非局域网 / Tailscale）**：若 0.6 秒内 Bonjour 尚未发现（典型的外出 5G / 异地 Wi-Fi 场景），立即向 `manualHost ?? tailscaleHost`（如 `100.110.130.66:19527`）发起直连（同时保留 Bonjour 监听；若后续在局域网搜到则下次重连优先用局域网）。
   - **谁先完成认证握手就采用谁**，立刻取消其余未完成的尝试连接。
   - 若用户编辑了该 Mac 的 Tailscale IP 或自定义固定地址（含从 `lanHintHost` 一键填入 `manualHost`），自动立即重连验证。
3. **生命周期与省电**：
   - 连接仅在 iOS 处于前台且用户停留在遥控面板时维持（每 15 秒一次 `ping` 测 RTT 保活）；
   - App 退入后台（`scenePhase != .active`）或退出遥控页时优雅断开，回到前台时自动重连并拉取最新快照，零后台耗电。
4. **明确诊断提示**：
   - 若所有端点建连失败：
     - 区分「鉴权失败（密钥已重置 → 引导重新扫码）」与「网络不可达」；
     - 网络不可达且配置了 `tailscaleHost` 时，展示清晰指引：「局域网未发现该 Mac，且 Tailscale 地址 `100.x.y.z` 不可达。若你当前不在同一 Wi-Fi，请确认手机已开启 Tailscale，并确认 Mac 上的轻舟正在运行。」

---

## 7. 节点挂死时的控制面逃生设计（救网核心保障）

针对「Mac 代理节点彻底失效时仍要能连上 Mac 救网」的核心场景，分两层加固：

1. **Tailscale 数据面网段永久豁免（全平台 / 全模式）**：
   - [PacketTunnelProvider.swift](../../../Apps/Tunnel-Shared/PacketTunnelProvider.swift#L266-L278)：
     - `ipv4.excludedRoutes` 增加 `100.64.0.0/10`（子网掩码 `255.192.0.0`），不与 TUN 地址 `10.0.10.1` 或 FakeDNS `198.18.0.0/15` 重叠；
     - `ipv6.excludedRoutes` 增加 `fd7a:115c:a1e0::/48`（Tailscale IPv6 ULA），不与 TUN 地址 `fd00:c0de::1` 或 FakeDNS `fc00::/18` 重叠。
     - 效果：即便 `xray-core` 彻底卡死，Tailscale 内网包也直接由内核交给 `utun8`，绝不进入 `utun4`。
   - [XrayConfigComposer.swift](../../../Sources/XrayConfig/XrayConfigComposer.swift#L286-L358)：
     - `.global` 与 `.rule` 的直连 IP 规则均显式包含 `"100.64.0.0/10"` 与 `"fd7a:115c:a1e0::/48"`（与 [SplitExitPlan.swift](../../../Sources/XrayConfig/SplitExitPlan.swift#L151) 口径对齐）。
2. **Tailscale 控制面直连逃生（Mac 端可开关，远程控制开启时默认启用；路由与 DNS 双层配套）**：
   - 通过 `providerConfiguration["bypassTailscaleControl"]`（`NSNumber(value: Bool)`，每次 `configure` 始终写入覆盖旧值，iOS 恒为 `false`）传给扩展，同步纳入 `AppliedTunnelConfiguration` 与配置预检 `testNode`，确保开启/关闭该选项会触发全量重配重建路由与 DNS。
   - **关键防死锁约束（路由 + DNS 必须同步直连）**：由于 `tun-in` 开启了 `sniffing.routeOnly = false` 且 `direct` 出站配置了 `domainStrategy = "ForceIP"`，任何匹配域名规则走 `direct` 的 Tailscale 流量都会在 `xray-core` 内部重新发起 DNS 解析。如果只加路由直连而不配套 DNS 直连，在 `.global` 模式与无中继 `SplitExitPlan` 下，内部 DNS 查询仍会落入失效代理节点导致死锁。因此当 `bypassTailscaleControl == true` 时，同步做域名限定的直连 DNS 与直连路由（**绝不泄露其他域名的全局代理 DNS**）：
     - **直连域名集合**：`tailscaleControlDomains = ["domain:tailscale.com", "domain:tailscale.io"]`。
     - **直连上游解析器**（中国大陆物理网直接可达，不依赖失效代理）：优先 `https+local://dns.alidns.com/dns-query`（DoH 直连绕路由），后备明文 `223.5.5.5:53` 与 `119.29.29.29:53`（全部限定 `domains: tailscaleControlDomains`）。
     - **`.global` 模式**：`dns` 段加 `"tag": "dns-module"`，原有默认上游（`fakedns`、`8.8.8.8`、`1.1.1.1`）仍保持走代理零泄露，仅追加上述 `tailscaleControlDomains` 限定上游；路由段在 DNS/QUIC 规则之后插入两条直连规则：① `inboundTag: ["dns-module"]` 且 `ip: ["223.5.5.5", "119.29.29.29"]` → `direct`；② `domain: tailscaleControlDomains` → `direct`。
     - **`.rule` 模式**：在 `dns.servers` 中对 `tailscaleControlDomains` 追加上述国内可达直连上游（避免回落到可能被阻断的 `8.8.8.8`/`1.1.1.1`），并在路由段 DNS/QUIC 规则之后插入 `domain: tailscaleControlDomains` → `direct`。
     - **`SplitExitPlan`（仅 `guardRelay == nil` 时生效）**：将 `tailscaleControlDomains` 纳入国内直连 DNS 解析集（走 `Tag.direct`），并在海外出口兜底前插入 `domain: tailscaleControlDomains` → `direct`。
   - **与分流断网开关（`pf` Kill Switch）的边界**：当 Mac 开启分流方案 + `guardRelayEnabled`（断网开关）时，所有出站受 root 中继与 `pf` 约束，不启用 `bypassTailscaleControl`（避免破坏防泄漏契约），界面在旁给出清晰说明。

---

## 8. 权限与打包配置变更（`Apps/project.yml`）

按红线要求**只改 [Apps/project.yml](../../../Apps/project.yml)** 再跑 `xcodegen generate`：
- **`Qingzhou-macOS`**：
  - `entitlements.properties` 新增 `com.apple.security.network.server: true`（App Sandbox 允许监听入站局域网/Tailscale 连接）。
  - `info.properties` 新增：
    - `NSLocalNetworkUsageDescription: 轻舟用于局域网内接收已配对手机的加密控制指令`
    - `NSBonjourServices: ["_qingzhou-ctrl._tcp"]`
- **`Qingzhou-iOS`**：
  - `info.properties` 新增：
    - `NSLocalNetworkUsageDescription: 轻舟用于局域网内发现并连接你已配对的 Mac 设备`
    - `NSBonjourServices: ["_qingzhou-ctrl._tcp"]`
- **`Apps/App-Shared/InfoPlist.xcstrings` & `Localizable.xcstrings`**：补齐全部新增系统权限文案与 UI 文案的四语翻译（简中 / 繁中 / 英文 / 日文），保证 `LocalizationTests` 100% 通过。

---

## 9. 界面设计（遵守 `DESIGN.md` 静海玻璃规范）

统一使用 [QingzhouTheme.swift](../../../Sources/QingzhouApp/Theme/QingzhouTheme.swift) 的 `JinghaiPalette` / `JinghaiCanvasBackground` / `.jinghaiGlassCard()` / `JinghaiPillBadge`；支持 Dynamic Type、减弱动态效果、浅/深色无障碍对比度；iOS 交互热区 ≥ 44×44pt；工具栏禁放 `NavigationLink`；`Form` 的 `.sheet` 挂顶层稳定 `Bool`。

### 9.1 macOS 端：设置 → 高级网络 → 「手机远程控制」
```
┌──────────────────────────────────────────────────────────┐
│ 📱 手机远程控制                               [开关: 开] │
│ 允许已配对的 iPhone 在局域网或 Tailscale 下远程控制本机 VPN │
│                                                          │
│ ● 服务运行中 · 端口 19527       已连接设备：1 台          │
│ 局域网地址：192.168.124.3      Tailscale：100.110.130.66 │
│                                                          │
│ [开关: 开] 节点异常时保持 Tailscale 逃生直连              │
│   放行 Tailscale 控制面与内网段，避免坏节点阻断救网连接    │
│                                                          │
│ ┌────────────┐  用手机轻舟「遥控电脑」扫码即可配对         │
│ │  [QR Code] │  [复制配对链接]   [重置配对密钥]            │
│ └────────────┘                                           │
└──────────────────────────────────────────────────────────┘
```

### 9.2 iOS 端：「遥控 Mac」入口与控制台
- **入口**：iOS 首页顶部工具栏放置原生 `Button`（图标 `desktopcomputer` + `.navigationDestination(isPresented:)` 跳转，严禁工具栏内直接放 `NavigationLink`），同时在「设置 → 高级网络」放次入口，方便首次发现与管理多台已配对 Mac。
- **空态**：`ContentUnavailableView`（「尚未配对 Mac」+「扫码配对」主按钮复用 `QRCodeScanner` +「粘贴配对链接 / 手动添加」次按钮）。
- **已连接控制台**：
```
┌─────────────────────────────────────────┐
│ ← 遥控 Mac · sbrave的MacBook     [···] │
├─────────────────────────────────────────┤
│ ╔═════════════════════════════════════╗ │
│ ║ Mac VPN 已连接     [● Tailscale 38ms]║ │
│ ║ 🇸🇬 Singapore 02 · VLESS   [ 开关ON ] ║ │
│ ║ 已连接 02:14:08                      ║ │
│ ║ 代理模式：[ 全局 |●规则●| 直连 ]      ║ │
│ ╚═════════════════════════════════════╝ │
│                                         │
│ ┌─────────────────────────────────────┐ │
│ │ ⚠️ 检测到当前节点疑似故障（如有告警） │ │
│ │ [ 🪄 一键择优救网 ]    [ 刷新状态 ]  │ │
│ └─────────────────────────────────────┘ │
│                                         │
│ 搜索 Mac 节点…                          │
│ ┌─────────────────────────────────────┐ │
│ │ ✓ 🇸🇬 Singapore 02     VLESS   48ms │ │
│ │   🇭🇰 Hong Kong 02     VLESS   32ms │ │
│ │   🇯🇵 Tokyo 01        TROJAN   61ms │ │
│ └─────────────────────────────────────┘ │
└─────────────────────────────────────────┘
```
- **顶部「···」菜单**：切换其他已配对 Mac、编辑该 Mac 的 Tailscale/固定地址与端口、扫码添加新 Mac、取消配对。

---

## 10. 留给实施阶段决定的细节（What's Left to the Builder）

- Swift 文件的细粒度拆分与内部辅助类型命名；
- `RemoteControlServer` / `RemoteControlClient` 内部并发状态机采用 Swift `actor` 还是 `@MainActor` + `NWConnection` 串行队列（须满足 Swift 6 严格并发零警告）；
- 节点列表排序默认沿用 Mac 侧下发顺序或提供本地排序切换；
- 模拟器与实机验收脚本的具体参数细节。

---

## 11. 验证与验收标准

1. **单元测试（严格 TDD）**：
   - `QingzhouCoreTests`：握手成功/篡改 proof 拒绝/错误 deviceID 拒绝/防重放乱序帧拒绝/超长帧拒绝/密钥派生一致性/配对 URI 编解码与非法参数拒绝/限流器 5 次锁定与窗口过期解锁。
   - `QingzhouLoggingTests`：`LogSanitizer` 剥离 `qingzhou-remote://pair?...secret=...`。
   - `XrayConfigTests` & `XrayCoreTests`：`100.64.0.0/10` + `fd7a:115c:a1e0::/48` 在规则/全局/分流模式下均直连；`bypassTailscaleControl = true` 时 `tailscale.com`/`tailscale.io` 在规则、全局与无中继分流模式下均具备直连路由 + 域名限定直连 DNS（且 `.global` 其余域名仍走代理 DNS 不泄露），并通过真实 `XrayCore.testConfig` 预检；`guardRelay != nil` 时强制抑制该逃生规则。
   - `QingzhouAppTests`：本地存储隔离验证（确认不进 `Persistence.Snapshot` / `CloudVault`）、真实本机 loopback（`127.0.0.1`）`RemoteControlServer ↔ RemoteControlClient` 端到端加密握手 + 状态快照 + 切节点/切模式/择优/密钥重置吊销回归测试。
2. **静态检查与双端构建**：
   - 全量 `swift test`、静态检查脚本、`xcodegen generate --spec Apps/project.yml`、双端 `xcodebuild`（含 Tunnel/Widget 扩展）零错。
3. **UI 与真机端到端验收**：
   - iOS Simulator（`XcodeBuildMCP`）浅/深色渲染截屏核验空态、已连接态、故障救网态与编辑表单。
   - 真机（Mac + iPhone 14 Pro）：
     - 场景 1（局域网）：手机保持轻舟 VPN 开启，扫码配对后走 `局域网直连` 完成开关 Mac VPN、切换节点与一键择优。
     - 场景 2（非局域网 / 模拟坏节点救网）：手机切蜂窝 5G 并开启 Tailscale，Mac 端切换到故意失效节点并测试规则/全局模式，手机仍能经 `Tailscale` 连上 Mac 并通过「切换节点 / 一键择优救网」恢复 Mac 联网。
