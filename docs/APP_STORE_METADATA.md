# App Store 元数据（1.0 (39)，2026-12-03 更新）

> 上架文案的权威定稿。粘贴进 App Store Connect 前以本文件为准。
> 敏感词纪律：不出现任何审核敏感词汇，面向国际区聚焦合规网络工具、透明路由分析与隐私保护定位。

## 通用定位

一句话：**轻舟——把你自己的节点用到极致的原生 VPN 客户端。**
模型：BYO（Bring Your Own）——App 不内置、不销售任何节点或服务器；用户自备订阅或分享链接。免费、无广告、无账号、无遥测。

---

## iOS（ASC 已有记录：轻舟 Qingzhou，Apple ID `6787037928`）

### 副标题（≤30 字符）

- zh-Hans：`自备节点的智能 VPN 客户端`
- en：`Native client for your nodes`

### 推广文本（≤170 字符，可随时更新无需送审）

- zh-Hans：`静海玻璃原生设计、交互式实时流量 DAG 路径图、多维打分自动择优、零断流切节点、规则与广告拦截、月度域名流量排行。`
- en：`Jinghai Glass UI, interactive live traffic DAG, multi-factor node scoring, seamless switching, smart rules, ad blocking, and monthly domain traffic insights.`

### 描述（zh-Hans）

```
轻舟是一款把「你自己的节点」用到极致的原生 VPN 客户端。它不提供任何服务器——导入你的订阅或分享链接，剩下的交给轻舟。

【静海玻璃界面与实时可观测】
• 实时流量 DAG 路径图：直观追踪本机 TUN → 规则引擎 → 代理节点 / 直连 / 拦截的流量占比与出口归属地
• 轻舟踏浪实时波形：60fps 平滑展示实时上下行速率与双出口公网 IP
• 连接明细与月度域名流量排行：按代理 / 直连 / 拒绝筛选实时连接，统计每日与每月域名字节占比并一键生成规则建议

【为什么选轻舟】
• 多维打分择优：延迟、稳定性、带宽、成本（倍率）四维综合评分，选出真正好用的节点并展示「为什么选它」评分构成
• 零断流换节点：运行中热替换出站节点，切换不断流、连接更平稳
• 三档择优预设：速度优先 / 均衡 / 省流量，一键切换选路风格
• 节点故障提醒：检测到上行正常但无下行回流时及时通知并支持首页一键切换（可选开启）

【协议、分流与直连】
• 支持 trojan / vmess / vless（含 REALITY）/ shadowsocks / hysteria2 / wireguard
• 支持规则代理、全局代理与「无节点直连」模式，兼容双栈 FakeDNS 与 IPv6 探测
• 订阅管理：标准订阅、SIP008、Clash YAML 导入，支持二维码 / 剪贴板导入与倍率标签识别
• 规则分流与广告拦截：域名 / IP / GeoSite / GeoIP（支持升级完整版 Geo 库），命中追踪或广告规则即拦截
• 智能 QUIC 策略：按协议自动放行 Hysteria2 HTTP/3 或回退稳定 TCP

【系统集成与隐私】
• 主屏 / 锁屏 / 控制中心小组件与灵动岛实时活动
• 快捷指令 + Siri、专注模式联动；四语完整适配（简体中文 / 繁體中文 / English / 日本語）
• iCloud Drive 配置镜像：默认同步订阅、节点、规则与设置（不含访问历史），可随时关闭或从历史版本手动恢复
• 无账号体系、无遥测、无第三方 SDK；全部流量统计与分析仅留在你的设备本地

重要说明：轻舟是网络工具客户端，不提供任何 VPN 节点服务，需要你自备服务器或订阅。
```

### 描述（en）

```
Qingzhou is a native VPN client built to get the most out of YOUR own servers. It includes no servers — import your subscription or node links and let Qingzhou handle the rest.

OBSERVABILITY & JINGHAI GLASS UI
• Interactive Live Traffic DAG: inspect real-time traffic split across Local TUN, Rules Engine, Proxy Node, Direct Egress, and Blocked targets along with exit geolocation
• 60fps Traffic Waveform: smooth upload/download throughput curve and dual physical/tunnel public IP verification
• Connections & Monthly Domain Rankings: filter live connections by proxy, direct, or blocked routes, track daily/monthly domain usage, and add custom rules in one tap

SMART NODE SELECTION
• Multi-dimensional scoring: combines latency, stability, observed throughput, and multiplier cost — complete with transparent score breakdowns
• Seamless hot-switching: swaps outbound nodes mid-session without tearing down your active tunnel
• Three profiles: Speed, Balanced, and Data Saver presets
• Failover alert: optional notification when outbound traffic stalls so you can switch immediately from Home

PROTOCOLS, SUBSCRIPTIONS & ROUTING
• trojan / vmess / vless (incl. REALITY) / shadowsocks / hysteria2 / wireguard
• Rule, Global, and Node-Free Direct modes with dual-stack FakeDNS and optional IPv6-only DoH probing
• Standard subscriptions, SIP008, Clash YAML, QR codes, clipboard links, and multiplier tag parsing
• Custom + remote routing rules with built-in ad/tracker blocking and full Geo database upgrades
• Smart QUIC policy: automatically negotiates HTTP/3 for Hysteria2 while protecting TCP stability

SYSTEM INTEGRATION & PRIVACY
• Home Screen, Lock Screen, and Control Center widgets plus Live Activities
• Shortcuts + Siri and Focus filter automation; localized in English, Simplified Chinese, Traditional Chinese, and Japanese
• iCloud Drive Configuration Mirror: enabled by default for subscriptions, nodes, rules, and settings (excluding traffic history), with manual version restore and one-tap opt-out
• No accounts, no telemetry, no third-party SDKs — traffic analytics stay strictly on-device

Note: Qingzhou is a pure client utility. It does not operate or provide any VPN servers.
```

### 关键词（≤100 字符/语言，逗号分隔不加空格）

- zh-Hans：`vpn,代理,proxy,trojan,vmess,vless,shadowsocks,hysteria2,wireguard,clash,订阅,分流,规则,去广告,测速`
- en：`vpn,proxy,trojan,vmess,vless,shadowsocks,hysteria2,wireguard,clash,subscription,rules,xray,adblock`

### What's New（1.0）

- zh-Hans：`轻舟 1.0 首航：静海玻璃全新界面、交互式实时流量 DAG 路径图、多维打分择优、零断流切换、月度域名流量分析、无节点直连与双栈 FakeDNS 支持。`
- en：`Maiden voyage 1.0: Jinghai Glass design, interactive live traffic DAG, multi-factor node scoring, seamless switching, monthly domain insights, direct mode, and dual-stack FakeDNS.`

### App Review 备注（送审信息 → 备注栏）

```
This is a BYO (bring-your-own-server) VPN client built on the open-source xray-core.
- The app ships with NO servers and sells NO service. Users import their own subscription or node links.
- No account system; no IAP; completely free.
- Uses NEPacketTunnelProvider (Network Extension entitlement enabled on org team UK7MME38H9).
- For review testing, please import the dedicated private review node/subscription below:
  [已保存在本地 gitignore 文件 build/app-store-review-notes.txt；因本仓库公开托管 GitHub Pages，切勿把真实节点凭证写入仓库]
- Verification steps: Open 订阅 (Subscriptions) or 节点 (Nodes) -> paste link -> return to 首页 (Home) -> toggle VPN ON -> verify public IP & open any webpage in Safari.
- Privacy: No data collected (matches App Privacy declaration & PrivacyInfo.xcprivacy).
```

### App Privacy / 其他

- **App Privacy**：**Data Not Collected**（无账号 / 无遥测 / 无三方 SDK）
- **年龄分级**：**17+**（与 `docs/PRIVACY.md` §6 及 `docs/APP_STORE_STEP_BY_STEP.md` §4.2 一致）
- **类别**：工具（Utilities）
- **加密合规**：`ITSAppUsesNonExemptEncryption = false`（已写入 `Apps/project.yml` & `Info.plist`）
- **EU DSA**：非交易商，首发上架地区建议**暂不勾选欧盟区**且**不勾选中国大陆**
- **隐私政策 URL**：`https://qingzhou-app.github.io/qingzhou/PRIVACY`（需确认仓库 public + GitHub Pages 已启用）

---

## macOS（后续单独建 ASC 记录或 Developer ID 分发）

- Bundle ID：`com.sbraveyoung.qingzhou.mac`
- **App 名称候选**（ASC 全球唯一）：`轻舟 VPN` / `轻舟 Qingzhou` / `轻舟·自航` / `Qingzhou VPN`
- 副标题/描述/关键词：**复用 iOS 文案**，另附 macOS 专属特性：

```
【macOS 专属】
• 双出口多跳分流（国内直连，海外经跳板→固定出口）与可视化多跳 DAG 拓扑
• 手机端到端加密远程控制 Mac（局域网 Bonjour 自动发现 + 跨网 Tailscale 直连与一键择优救网）
• 可选 pf 防泄露断网保护面板（配套本地 guard 工具）与随出口自动切换系统时区
• 打开指定 App 自动连接、全部退出自动断开
• 菜单栏实时开关状态与通知中心小组件
```

（en 对应：`MACOS EXTRAS: dual-exit multi-hop split routing with live DAG visualization; end-to-end encrypted Remote Control Mac over LAN Bonjour and Tailscale with one-tap auto-select rescue; optional pf kill-switch companion & exit timezone sync; auto-connect on app launch; menu bar controls & Notification Center widgets.`）

---

## 提交前待用户完成清单

1. ~~提供一条审核期保活的测试订阅或 3 个测试节点链接 → 填入 ASC App Review 备注。~~ 已备妥在本地 gitignored 文件 `build/app-store-review-notes.txt`（请保持审核期间节点在线，提审时直接复制粘贴到 ASC Review Notes；勿入库）。
2. 确认 GitHub Pages（`main /docs`）已开启并可访问 `docs/PRIVACY.md`（若仓库目前为 private，按审核需要转为 public 或托管隐私页）。
3. 确认是否需要先执行 `./scripts/build-libxray.sh` 将最新 Go 补丁重编进 `Frameworks/LibXray.xcframework`，再归档上传 `1.0 (39)` 至 TestFlight / App Store Connect。
4. 在 Apple Developer / Xcode 确认 `Apple Distribution` 签名证书就位，并在 ASC 补齐截图、17+ 分级与审核备注后点击提交审核。
