# Roadmap

> 这是 commercial App Store VPN 产品的 6 个月 part-time 路线图。MVP 目标是 W9-10 上架。

## 当前工程状态（2026-12-02，`master/teamwork`：build 38 + `feat/split-exit` 集成、M1–M5 与全栈深度加固）

- **版本源与当前分支**：`Apps/project.yml`，当前版本 **`1.0(38)`**，集成分支 `master/teamwork`（以 `baseline/2026-11-24-build38` `74fe8841` 为基线合并 `feat/split-exit` `c6a908e1`，并完成 M1–M5 及全栈深度优化）。
- **2026-12-02 全栈深度加固与合规收口**：
  - 修复核心 correctness/状态一致性：`switchNode` 出站 JSON 提取与清洗、分流切换模式互斥与故障切换隔离、`MeasurementNetworkObserver` 首轮虚拟接口基线污染、`DomainTrafficLedger` 跨时区上界裁剪、仅 IPv6 探测与 FakeDNS 污染门控（默认关闭，尊重设置）、日志/调试配置敏感凭据脱敏、`VPNTunnelManager` 单例观察者泄漏、Tunnel 桥接 `iovec`/`writev` 栈缓冲、`XrayCore` `pendingTunFd` 与 `queryStats` 有界超时、流式 SHA256 `GeoDataManager`、`AccessLog` 离线分块读取、Widget/LiveActivity/Intent 生命周期同步，以及 `ClashConfigParser` / `Socks5Parser` / `Hysteria2Converter` / `CIDR` 边界修复。
  - 修复 macOS 菜单栏状态初始化（`startSchedulersIfNeeded` / `bootstrapIfNeeded`）、`qingzhou-guard` 控制口 `STATUS` 探测与安装脚本 `pf` `no state` / 回退规则、`CloudVaultStore` `.icloud` 占位符备份处理、`Settings` 确定性编码、App Store 地区码与 UA 对齐。
  - 新增 `Apps/App-Shared/PrivacyInfo.xcprivacy` 隐私清单（挂载全部 7 个 Xcode target）、macOS 导出合规元数据、`.github/workflows/ci.yml` 非特权 CI 门控，并移除孤立旧 entitlements 文件 `Apps/VPN-iOS.entitlements`。
- **build 35–38（`baseline/2026-11-24-build38`，`8bbe74c9` / `74fe8841`）**：
  - build 35–36：公网 IP 双路径（物理接口直连与固定代理入口分离）、节点 TCP A + AAAA 并发探测。
  - build 37：无节点直连模式、会话/日度/月度域名流量账本（`DomainTrafficLedger` / `DomainTrafficRecorder`）与持久化。
  - build 38：普通模式切换为双栈 FakeDNS（`198.18.0.0/15` + `fc00::/18`、`UseIP`、`direct` `AsIs` + `ForceIP` + `happyEyeballs`）及 `tun-in` `tcp,udp` 53 端口精确拦截，新增 `Apps/DeviceAcceptance`（代码与单测已合入，**尚待真机实网终验**，见 [docs/IPV6.md](IPV6.md) 与 [docs/ACCEPTANCE-CHECKLIST-teamwork.md](ACCEPTANCE-CHECKLIST-teamwork.md)）。
- **`feat/split-exit` 与 M1–M5 加固重构（`e0ee9ea5`、`8c3b6168`、`6af9d359`、`48cf4ef8`、`21a84c1c`）**：
  - **M1（P0 加固）**：提取可测中继核心 `Sources/QingzhouGuardRelayCore/`；加固 `ClientSession` / `ControlSession` 并发队列、`RelayDNS` 异步 `recv()` 与有界缓存、`RelayLogger` 5 MiB 轮转；严格分离 `forward:` 与 `control:` 凭据；修复 `TimeZoneController` `SET-TZ` vs `currentTimeZone()` 比对与 `uninstall.sh` 时区还原、`AppState.sendControlCommand`；`guard-run.sh` 增加无 `utun` fail-closed 基础规则与 `<= 1s` 轮询，`off.sh` 改为锚点级清空（不再全局 `pfctl -d`），`enable.sh` 增加 Python 结构化 JSON 校验。
  - **M2（P1 平台隔离与规则语义）**：macOS 专属分流/`qingzhou-guard`/`sudo` UI 全量 `#if os(macOS)` 隔离；4 语 `*.xcstrings` 补全与 `LocalizedStringKey` 修复；`PacketTunnelProvider+SplitExit` 透传 `self.blockQUIC`；`Rule.noResolve` 独立解析与 `RoutingRuleConverter` `PROCESS-NAME` / `USER-AGENT` 显式诊断。
  - **M3（P2 优化与拆分）**：`Sources/QingzhouCore/Resources/geosite-cn.txt` + `GeoSiteCNMatcher` 前置去重（保持 `QingzhouApp` 不依赖 `XrayCore`）；通用 `SplitExitPolicyGroup` 替代硬编码站点规则；拆分 `AppState.swift`、`PacketTunnelProvider.swift`、`SettingsView.swift` 并通过 `xcodegen generate` 同步。
  - **M4（文档与验收工程）**：路径脱敏、技术文档同步、新增本地脚本 `Tools/verify-local.sh` 与 `sudo` 交互脚本 `Tools/verify-guard-e2e.sh`，以及总验收清单 [docs/ACCEPTANCE-CHECKLIST-teamwork.md](ACCEPTANCE-CHECKLIST-teamwork.md)。
  - **M5（E2E 与 Tier 5 对抗加固）**：新增 65 项黑盒端到端测试套件（`Tests/QingzhouE2ETests/`），并修复 `ClientSession`/`ControlSession` 半关闭 drain、`startTunnel` 无 `currentNodeId` 分流启动、`effBlockQUIC` 与 `testNode`/`performTest` 负载校验、`setGuardRelayEnabled` 重连联动、凭据空白/换行校验及分流名单等量刷新内容比对。
- **本地验证实况（当前工作区）**：`swift test` `1,352` 项执行（覆盖 11 个 SPM target、2 项环境门控跳过、0 失败，含 `QingzhouE2ETests` 与 `QingzhouGuardRelayCoreTests` TSan `30` 项 `0` 告警），`Qingzhou-macOS` 无签名构建通过（含 Tunnel/Widget 扩展），`Apps/Tunnel-Shared/*.swift` Swift 6 类型检查通过，`gofmt` / `plutil` / `extract-geosite-cn.py --check` / `check-scripts.sh` / `build-relay.sh` 全部通过。
- **待人工 / 真机 / 特权环境验收与后续 TODO**：统一收敛在 [docs/ACCEPTANCE-CHECKLIST-teamwork.md](ACCEPTANCE-CHECKLIST-teamwork.md)，重点包括：
  1. 本机提交当前工作区改动（`git add && git commit`），并在核验后按需推送 `master/teamwork`（禁止 `--tags`）；
  2. 执行 `./scripts/build-libxray.sh` 将本次 Go 补丁更新打入 `Frameworks/LibXray.xcframework`；
  3. 执行 `sudo sh Tools/qingzhou-guard/install.sh` 与 `sudo sh Tools/verify-guard-e2e.sh` 重装并验收守护脚本与 `pf`；
  4. Xcode 真机签名构建（iOS/macOS）、50 MiB NE 内存实测、build 38 双栈实网与 ASC 元数据提交；
  5. 复查并清理本地 4 个历史 `archive/*` 临时标签，避免长期滞留。

> 以下保留 build 20–34 与早期 Sprint 的历史归档记录（请勿将历史未勾项直接当作当前待办）：

### 历史构建归档（build 20–34，2026-10-23 前后）

- 2026-10-26补验（build 34）：iPhone14Pro的34普通启动、VPN启停、实际节点/模式一致、主App退出后同隧道及账本持续更新、重开保留统计均取得实机证据；四轮64样本无自动云恢复提示。测试后恢复未连接状态。Mac首页/月度页补验正常，旧完整UI/兼容性/跨月条目仍保留，见`ACCEPTANCE.md`。

- build34：启动/后台云检查不再弹恢复提示，改为设置手动恢复，保留版本冲突写入保护。1043项工程回归（1042通过、1跳过）、双端构建与签名通过，Mac/iPhone14Pro已安装。Mac重复旧扩展注册已清理，新扩展恢复上报；手机后续运行及旧体验验收见`ACCEPTANCE.md`。宣发稿见[六平台内容包](marketing/2026-10-launch-kit.md)。

- 版本源：历史归档对应 `1.0(34)`；build33的1042项工程回归及Go六项race通过，Mac月度排行已有真实数据，手机新扩展运行及旧待验收项须区分，详见 `ACCEPTANCE.md`。
- build33：新增真实月度域名字节排行，代理/直连、上传/下载、月份/排序/搜索；扩展单写者持续记录，本机保留6个月，有界内存、未知/其他守恒；不回填旧历史、不等同订阅账单。参见[月度域名流量](DOMAIN-TRAFFIC.md)。
- build32：修复Mac主窗口恢复、侧栏/标题语言刷新和TCP物理接口DNS解析；增加分层节点诊断、脱敏报告及过期结果保护。独立审查多IP回退问题已补回归修复。实机抽查6个TCP节点全握手成功，代理可用性仍须分别验证。
- build30–31：网络测量分桶、带宽衰减、TCP自动预算/缓存、择优回放、详情隐私和说明修复已完成；两端31安装及基础运行证据见`ACCEPTANCE.md`，旧完整验收缺口保留。

- build28：代理全失败保留原选择；结构化区分条件不足/转换/不明确的内核或链路失败；最多2次不同主机复核，双失败且有成功对照才5分钟冷却。当前节点确认失败可绕过分数等待，手动复测可恢复。会话/政策/手动测量及候选失效有交错回归。新增29项测试，965项（964通过、1缺真实回放输入跳过、0失败）及双平台主App/Tunnel/Widget编译通过。该阶段网络样本分桶、带宽衰减和固定探测预算尚未实现（后续30–31已补）；详见`NODE-SCORING.md`。
- build27：节点页显示最近一次真实择优记录，说明综合评分/地区、保持原因及本轮探测/中断；初选/精选评分与地区证据冻结，保持判断取实际偏好，UDP未测不当TCP失败。新增19项回归，936项（935通过、1缺真实回放输入跳过、0失败）及双平台targets编译通过。评分、候选及切换门槛保持原策略；算法比较与改进边界见`NODE-SCORING.md`。
- build26：`CloudSyncCoordinator`提取启动检查/下载重试/镜像/恢复的任务顺序与轮次，关闭同步阻止迟到状态，恢复等待旧写入结束；云写入固定绑定本地保存成功的快照，备份失败及恢复读取期间本地编辑中止覆盖。新增20项可控交错/Observation回归；917项测试（916通过、1缺回放输入跳过、0失败）及双平台主App/Tunnel/Widget编译通过。云存储条件保存、恢复呈现与AppState的VPN/测速适配边界保留。
- build25：无IO的`CloudRestoreCoordinator`管理版本列表/确认交接及读取轮次，避免关闭重开、连续重试时旧结果覆盖新列表；新增6项交错测试和3项Observation通知/隔离回归。897项测试（896通过、1缺回放输入跳过）及双平台targets编译通过。该批尚未迁移云任务编排，build26另行完成；本批已无线安装并核对1.0(25)，UI/VPN及多设备验收尚未完成。
- build24：扩展报告实际有序规则摘要，远程规则刷新按实际内容决定重配，避免主App刚重开时把本地空列表误当实际空规则；切换中收到变化会排队补应用。888项测试（887通过、1缺回放输入跳过）及双平台targets编译通过。build23新增显式参数启用的DEBUG无凭据验收记录，Release无此入口。
- build22：会话采认、启动下限、requestID/回执及心跳否定状态提取到无IO的`TunnelSessionCoordinator`，保持build21行为和界面Observation通知。真机验收按build记录在`ACCEPTANCE.md`，节点差异按用户要求搁置。
- build21：扩展成功应用后报告实际节点/模式，首页与实时活动/小组件读实际配置，带宽按配置版本归属；预检先于preferences更新，旧/无效回执不当成功。
- build20修复：错误订阅保留数据/重复节点防崩、测速按身份回填、云读取与冲突保护、保存失败反馈与last-good恢复、统一评分黏性、Hysteria2不依赖TCP握手。
- macOS来源App标注停用，Filter不再嵌入发行包；Widget/Shortcuts/Live Activity/Focus已有实现。
- 主App仍不依赖Go内核。下一步优先：冻结build真机回归、策略解释与故障诊断、在测试保护下逐步提取协调器。端侧AI/新增协议暂不属于稳定化批次。
- 单测、Xcode编译、真机验收、ASC审核状态分开记录；真机验收见`ACCEPTANCE.md`，不能从旧清单的勾选推断新build已通过。
- 下文保留早期规划与沿革，不能把历史未勾项直接当待办。

## 已锁定的决策（不再讨论）

| 维度 | 决策 | 理由 |
|---|---|---|
| License | **MIT** | App Store 兼容；不混入任何 GPL 代码 |
| 内核 | **xray-core**（MPL-2.0） | MPL 是 file-level copyleft，App Store 合规且免费 |
| 内核 binding | **libXray**（xtlsapi/libXray） | 专为移动端封装，省去自己 gomobile bind 大段调试 |
| MVP 协议 | **trojan / vmess / vless / ss** | xray-core 全部覆盖；hy2 后置 |
| 桥接代码 | **自写最小 PlatformInterface** | 不 vendor sing-box-for-apple（避免 GPL 污染） |
| MVP 平台 | **iOS only** | App Store 主战场；macOS S6 跟上 |
| 订阅 / 节点 / UI | **复用 phase 1.5+** | 已经做好，不重写 |
| 上架主体 | ~~个人开发者账号~~ → **组织版 Apple Developer 账号**（2026-07-03 注册完成） | Guideline 5.4 强制 VPN 类必须 Org；一人独立开发不变 |

## 12 Sprint 路线图（每 sprint 2 周）

| Sprint | 周次 | 主题 | Definition of Done |
|---|---|---|---|
| **S0** | 已完成 | Foundation | 订阅 / 节点 / 规则 / UI / 测试 113 项 ✅ |
| **S1** | 已完成 | 内核集成 | libXray.xcframework 编通 → XrayCore 模块 → 3 项 XrayCore 测试通过 → macOS app 启动并 link libxray ✅ |
| **S2** | 代码完成 | Tunnel 接通 | PacketTunnelProvider 接 xray-core + xrayJSON 通过 `providerConfiguration` 传给 Extension + geo 文件内嵌 Extension Resources。无 App Group → 不弹「访问其他 App 数据」隐私警告。iOS + macOS + Tunnel.appex 都编通。**剩下：真机测一次** —— 见 [S2-TESTING.md](S2-TESTING.md) |
| **S3** | 已完成 | Node→Config | ✅ trojan/vmess/vless/ss 4 协议→xray JSON 转换器 + 单测（VLESS+REALITY 也已支持） |
| **S4** | W7–8 | App Store 准备 | Privacy Policy / 应用信息 / 截图 / TestFlight 内测 1 周无 crash |
| **S5** | W9–10 | 🚀 **MVP 上架** | App Store 提交 → 通过审核 → 公开上架 |
| **S6** | 大部分已就位 | macOS port | macOS 版本（共用 Tunnel 桥接代码）已基本可用；macOS 系统扩展 / 内容过滤相关收尾中 |
| **S7** | 已完成 | 体验差异化 | ✅ 自动测速 + 自动择优（择优后 toast 提示）+ region prefer/exclude + 切模式自动重启隧道 |
| **S8** | 已完成 | hysteria2 | ✅ 原生 `Hysteria2Converter`（打包 xray-core 自带 hysteria 传输，无需单独 lib）。**v26.6.27 schema 完成**：端口跳跃 + salamander obfs + brutal 带宽/拥塞控制迁入 `finalmask.quicParams`；含 `XrayCore.testConfig` 真实配置预检集成测试 |
| **S9** | 进行中 | Widget + Shortcuts | Shortcuts / App-Intents 引擎已写好（`TunnelIntents.swift` + `AppLaunchWatcher.swift`）；**Widget 全家桶 + AppShortcutsProvider + GetVPNStatusIntent + macOS 自动连接线：并行实现中**（详见「当前状态」） |
| **S10** | 进行中 | Clash YAML | `ClashConfigParser` 已存在（trojan/vmess/vless/ss/hy2）；**剩下：vmess-snell/ssr/http/socks5 暂跳过** |
| **S11** | W21–22 | i18n + Polish | 简繁英日 + 暗色模式 + Onboarding |
| **S12** | W23–24 | v1.0 正式版 | 反馈修一遍，1.0 release |

## MVP 范围（S1–S5）—— 砍到见骨

**保留（必须有）**：
- 订阅 URL 添加 / 刷新（phase 1.5+ 已有）
- 单链接 trojan/vmess/vless/ss 添加
- 节点列表 + 简单延迟测试
- VPN 开关（真隧道）
- 规则代理模式 + 默认规则集
- 基础设置：端口、日志级别、主题

**砍掉（MVP 不做，等迭代）**：
- ✅ hysteria2 —— 已由原生 `Hysteria2Converter` 支持（提前于 S8 完成）
- ❌ macOS 版本（S6）
- ❌ Widget（S9）
- ❌ Apple Shortcuts（S9）
- ❌ Clash YAML 导入（S10）
- ❌ i18n（S11）—— 先简体中文一种
- ❌ QR 扫码（先粘贴链接就够）
- ❌ 自定义规则编辑器（先用默认规则集）
- ✅ 自动测速 + 自动择优（S7）—— 原计划 MVP 后做，现已完成
- ❌ macOS 系统代理 / 开机自启（macOS 没上 = 没意义）

## 每个 sprint 的关键技术任务

### S1：内核集成 ✅ 已完成
- [x] libXray repo clone + 摸清 gomobile bind 命令
- [x] 装标准 Apple gomobile（卸 sagernet fork）
- [x] gomobile bind → 产出 Frameworks/LibXray.xcframework
- [x] Package.swift 加 binaryTarget + 新 module Sources/XrayCore/
- [x] 写 XrayCore.swift：包装 LibXrayVersion()、LibXrayInit()
- [x] 在 macOS app 里 print 出版本号，证明链入成功
- [x] Apps/Tunnel-Shared/PacketTunnelProvider.swift 改：startTunnel 里调 LibXrayVersion()
- [x] commit checkpoint

### S2：Tunnel 接通（代码完成，剩真机测一次）
- [x] 设计 LibXrayPlatformInterface 接口（看 libXray 实际暴露什么）
- [x] Apple NEPacketFlow ↔ Go TUN 文件描述符桥接
- [x] 用一个**硬编码**的 trojan 节点 JSON 验证翻墙
- [ ] 实测：iPhone 真机 → 访问 google.com 成功 ← **S2 唯一未完成项**，见 [S2-TESTING.md](S2-TESTING.md)
- [x] 测试用例（虽然主要是 manual）

### S3：Node→Config 转换 ✅ 已完成
- [x] Sources/XrayConfig/ 模块
- [x] TrojanConverter / VMessConverter / VLESSConverter / ShadowsocksConverter（外加原生 Hysteria2Converter + VLESS+REALITY）
- [x] 每个 converter 单测（成功 + 各种字段缺失）
- [x] AppState.startTunnel() 改成：拿当前节点 → converter → 写到 AppGroup → 启动 tunnel

### S4：App Store 准备（进行中，实况与操作详见 [APP_STORE_STEP_BY_STEP.md](APP_STORE_STEP_BY_STEP.md)）
- [x] 组织版 Apple Developer 账号就位（原地转换完成，Team ID 保持 `UK7MME38H9`）
- [x] App Store Connect 记录已建（`轻舟 Qingzhou`，Apple ID `6787037928`，状态「准备提交」）
- [x] 早期 TestFlight build `1.0 (2)` 已上传至内部测试群组
- [ ] 将合并后最新 build（`1.0 (38)`+）Archive 并上传至 ASC / TestFlight
- [ ] Privacy Policy 网页上线（GitHub Pages `main /docs` + 仓库转 public，按审核要求）
- [ ] ASC 元数据与合规补齐：App 隐私（全 No）、加密合规（`ITSAppUsesNonExemptEncryption=false`）、EU DSA 交易商状态或排除欧盟地区、排除中国大陆、年龄分级 17+、6.9"/6.5" 真机截图、审核备注（附稳定测试节点/订阅）
- [ ] TestFlight 外部测试（Beta App Review，5+ 名外部测试员运行 ≥1 周，Crash-free ≥99%）

### S5：上架（待 S4 完成，手工提审）
- [ ] 版本页选中最新已验证 TestFlight build，确认元数据/截图/隐私/审核备注齐全后 **Submit for Review**
- [ ] 跟进审核与 Resolution Center（VPN 类目需备好组织主体 5.4 与测试节点 2.1 说明）
- [ ] 通过 → 上架并开放首批用户反馈渠道（GitHub Issues 等）

## 风险 & 缓解

| 风险 | 概率 | 影响 | 缓解 |
|---|---|---|---|
| libXray 在 iOS 上有 bug / 不维护 | 中 | 高 | 备选：自己 gomobile bind xray-core；再备选：自研 trojan client |
| App Store 拒审（VPN 类目敏感） | 高 | 中 | 准备好材料；引导用户自带订阅；不涉及任何中国敏感词 |
| Apple NE entitlement 等待 | 低 | 高 | 已经在路径 1 走通了（自助启用） |
| Personal Team 限制（无法 App Store 发布） | 低 | 高 | 你已经是付费 Apple Developer，不是问题 |
| Privacy Policy 起草 | 低 | 低 | 用模板（VPN apps 标准 Privacy Policy 框架） |
| 真机 Bug 调试慢（没 macOS 同步 build） | 中 | 中 | S2 之后保持每周至少 1 次真机回归 |

## 内核升级 (2026-07-07)

**xray-core v1.260327.0 → v26.6.27**（build 5，全量重测基线）。动因与逐条评估见
`xray-upgrade-eval.md`（会话产出）。关键：
- 收益：#6275 TUN 启动时序根因修复（我们崩溃循环的正修）、#5924/#5975 DomainMatcher/Geodata
  iOS 内存优化（直指 50MB 红线）、#6365 TUN nil panic 修复。
- libXray 同步升到 73bb811，遭遇上游 #132 Invoke API 大重构（逐函数导出 → 单一
  `Invoke(JSON)`，纯 JSON 信封，TunFd/geo 走 env，mph 缓存与 QueryStats 导出移除）。
  `XrayCore.swift` 整体迁移（对外 API 不变）；QueryStats 改 Foundation 原生 GET；
  mph 相关死代码已清。
- 本地补丁：fakedns nil 防护按新版重铺为瘦身版（根因上游已修，此为防御纵深，护 TUN
  之外的早查询路径）；SwitchOutbound wrapper 重写为新信封。构建脚本三处改造见脚本注释。
- **升级 xray-core/libXray 前必读**上面这段 + `xray-upgrade-eval.md`。

**节点择优算法**升到第 5 代多维打分（延迟/稳定性/带宽/成本四维锚点打分 + 分数黏性 +
burst 丢包率 + 经代理并入总分）。五代沿革见 `docs/NODE-SELECTION.md`，设计见 `docs/NODE-SCORING.md`。

## 历史状态 (2026-07-03，以下未勾项不代表当前进度)

**Sprint 进度**：S1 ✅ · S2 代码完成（真机翻墙日常在用，正式勾掉走 [ACCEPTANCE.md](ACCEPTANCE.md) §3）· S3 ✅ · S6 大部分已就位 · S7 ✅ · S8 ✅（提前）· S9 实现中（Widget 全家桶 + Shortcuts 全套并行开发）· S10 部分（ClashConfigParser 已存在）· **S11 英文 i18n 提前立项**（上国际区 App Store 需要，先做英文，简繁日照原计划）。剩下主线：S4/S5（App Store 上架，**组织账号已就位**）、S9 收尾、S11、S12 v1.0。

**⚠️ 待验收（统一清单见 [ACCEPTANCE.md](ACCEPTANCE.md)）**：2026-07-03 决策——组织账号已注册完成，
原「#11B 等 App Store 正式版再验收」策略**取消**，所有待验收项**现在就验收**（TestFlight / 开发版真机）。
涵盖：#11B 四项、流量波形 a1、S2 正式勾掉、iCloud 弹窗降噪、隧道状态采认，以及 Widget/Shortcuts 占位项。

**已完成并验证（206 单测全过）**：
- 协议转换器 trojan/vmess/vless/ss + hysteria2（原生 `Hysteria2Converter`）+ VLESS+REALITY
- 订阅添加 / 刷新；节点延迟测速；自动测速 + 自动择优（择优后 toast）；region prefer/exclude
- 切代理模式时自动重启隧道；刷新时清理悬空节点选中；首页双公网 IP 展示
- `LaunchScreen.storyboard`；iOS + macOS 静态「静海蓝」App 图标整套 asset

**本轮新完成（真隧道数据管道）**：
- **连接列表已改用真实数据**：走 xray `access.log`（旧的 `sampleConnectionsLoop` 已删）
- FakeDNS 反查：把 fake IP（198.18.x.x IPv4 + fc00::/18 IPv6）映射回域名
- 域名分析（聚合 + 每日摘要 + 规则建议）已在真实数据上工作

**#11B libXray 能力接入（2026-07-03）**：当时用户决定暂按通过、**已合 main**
（merge 1106005；合并后 526 单测全绿 + iOS/macOS 双平台编译通过，但四项功能都没在真机上人工验收过）。
四项 = **经代理延迟 / 配置预检 / 代理直连拆分 / 节点导出**。
验收策略已更新（2026-07-03）：不再等正式版，**立即用 TestFlight / 开发版真机验收**，
逐项步骤与验收要点（含扩展内存 footprint 别逼近 40MB 等）见 [ACCEPTANCE.md](ACCEPTANCE.md) §1。

**本轮新完成（已修复、待验收，见 [ACCEPTANCE.md](ACCEPTANCE.md) §4–§5）**：
- **iCloud 恢复弹窗降噪**（54aae48）：内容哈希一致时静默采认不弹窗；「暂不恢复」按云端 revision
  持久化；只有云端真有用户内容变化才再弹
- **启动时采认在跑的隧道**（e1f9df6）：主 App 被杀重开 / Xcode 替换安装后，开关与系统
  `NEVPNStatus` 对齐（显示开 + 时长正确），不再假显示「关闭」

**geo 数据闭环 ✅ 已全部完成（2026-07-03，从待办移入）**：
- **规则模式启动提速**：内置改为 v2fly `geoip-only-cn-private.dat`（224KB，
  `scripts/update-geoip.sh` 更新），非 cn/private 的用户 GEOIP 规则转换层跳过 + RulesView 提示
- **完整版 geo 下载已实现**（之前记的「待做」过时了）：`GeoDataManager.downloadFullGeoIP`——
  双源（主源 qingzhou-app/geo-data releases + 备源 v2fly 官方）+ sha256 校验不过**绝不落盘**；
  RulesView 已接一键下载 UI + GEOIP 三态提示（完整版就位 / 需下载 / 精简版说明）

**仍待办（真机 / target 层面）**：
- **无感换节点已实现，待真机验收**（2026-07-06）：libXray 本地扩展 `SwitchOutbound`
  （`scripts/patches/libxray/qingzhou_switch*.go`）在运行中的 xray 实例上热替换 "proxy"
  outbound handler —— 换节点不再 stop→start 整条隧道，零断流、图标不闪。主 App 走
  `performReapply` 的 nodeOnly 快路径（择优/手动选节点），失败自动回退全量重启；
  切模式/规则仍全量重启（低频）。**验收**：真机开 VPN 持续 ping → 择优/手动切节点
  → 图标不闪、丢包 0~秒级；日志页出现 "In-place switched outbound to …"；规则模式
  连续切 20 次无卡死。同批带上：择优黏性滞后（新最优须快 ≥50ms 且 ≥30% 才切）、
  切换窗口关 On-Demand、计划外断开诊断日志（区分「扩展死亡重启」vs「择优切换」）。
  旧的「恢复 reconfigureInPlace（整实例 stop→run）」降级为兜底方案，仅在想给模式/规则
  切换也做无感时再评估（fakedns Close 竞态崩溃已 backport 修复，可能就是当年卡死的根因之一）
- 流量波形（a1）真机验证一次 → 走 [ACCEPTANCE.md](ACCEPTANCE.md) §2
- S2 真机测试正式勾掉 → 走 [ACCEPTANCE.md](ACCEPTANCE.md) §3（日常已在用，确认即关闭）
- **S9 并行实现中**（实现完成后按 [ACCEPTANCE.md](ACCEPTANCE.md) §6 验收）：
  - Widget 全家桶：主屏 systemSmall 开关、iOS 锁屏 accessory、iOS 18 控制中心 ControlWidget、
    macOS 通知中心
  - AppShortcutsProvider（快捷指令拿来即用 + Siri 短语）
  - GetVPNStatusIntent（自动化条件分支）
  - macOS「打开指定 App 自动开 VPN / 全部退出自动关」（`AppLaunchWatcher` 接线 + 设置 UI）
- App Store 上架（见 [APP_STORE.md](APP_STORE.md) §10 step-by-step）——~~硬阻塞：组织账号~~
  ✅ **组织账号已注册完成（2026-07-03）**；剩：identifier 在新 org team 下重建、1024 图标导出、
  `PRIVACY.md` 生效日期填写 + GitHub Pages 部署、截图、TestFlight、审核测试节点准备

**机场兼容性审计（2026-07-05）—— 已全部收口**（P0/P1 已修：ss-2022 明文 userinfo、
Clash vless+reality 参数、一枝红杏 `:倍率` 格式）：
- ✅ **零节点可见错误**：`SubscriptionPayload.formatRecognized` 区分「空」vs「格式不识别」，
  AppState.refreshSubscription 据此 toast（891b649）
- ✅ **SIP008 (JSON) 订阅格式**：`SIP008Parser` + SubscriptionParser 分支识别 `servers` 数组（891b649）
- ✅ **hysteria2 salamander obfs**：已修（v26.6.27 schema，obfs 走 `finalmask.udp` salamander mask）
- ✅ **裸 UTF-8 fragment 兜底**：`ProxyURLParser.fragmentEncoded` 预编码 + malformedURL 重试。
  实测 iOS17+/macOS14+ 的 Foundation 已宽松到裸 emoji/中文 fragment 不返回 nil，此兜底主要保严格
  Foundation（Linux swift-corelibs）不丢节点；happy path 零行为变化
- ✅ **SSR / TUIC 协议**：评估结论 = xray-core v26.6.27 无二者出站实现（SSR=auth_chain/obfs 插件族、
  TUIC=QUIC 系 sing-box 专属），加 converter 是死代码，故**不加协议**，改为 `unsupportedProtocol(name:)`
  给清晰「暂不支持该协议」提示（非静默丢弃）

**排队立项（按优先级）**：
1. ✅ **英文 i18n**（2026-07-03 完成：Localizable/AppShortcuts/InfoPlist/Widget 全量目录，
   en 100%；语言选项只放简中/English，繁日暂缓）
2. ✅ **App 内自动化玩法引导页**（2026-07-03 完成：设置 → 自动化 → 自动化玩法指南）
3. **节点倍率（rate/multiplier）纳入择优**（用户 2026-07-04 提）：从节点名 / 订阅元数据
   解析倍率（如「2x」「0.5倍」），延迟接近时优先低倍率节点；解析出的倍率也在节点列表展示。
   需改 Node 模型（Codable 迁移）+ 解析器 + 择优 tiebreaker + iCloud normalizer + 宣发文案
4. **App 内更新提醒**（用户 2026-07-04 提）：iTunes lookup API 查 App Store 最新版本号，
   高于当前则提示。轻量、无需服务端
5. **端侧 AI 动态规则决策表**（用户 2026-07-04 提，长期）：端侧 AI 可用后，
   用 AI 根据域名访问情况 / 耗时情况**动态维护一条决策表**，自动决定每个域名走哪条规则
   （代理 / 直连 / 哪个出口）。现有域名分析 + 规则命中统计已经是它的数据底座
6. **国内社交平台隐秘分享 / 裂变**（用户 2026-07-04 提，需产品决策）：邀请码 / 去敏感化落地页 /
   口令分享等，规避国内平台对 VPN 类内容的审查。方案待定
7. **Clash 导入扩展**：现支持 trojan/ss/vmess/vless/hysteria2，补 http/socks5/ssr/snell 等；
   顺带做其他客户端迁移导入
8. **Live Activity**（灵动岛 / 锁屏实时活动显示连接状态与流量）
9. **Focus 联动**（专注模式切换联动 VPN 开关）
10. **繁体中文 / 日语本地化**（结构就绪，补翻译即可）

**来源 App 标注（历史记录，build14起关闭；build20不随包嵌入）**：当时已启用——代码里 `FeatureFlags.sourceAppLabeling = true`
（此前文档写「已由 flag=false 搁置」有误，实际是 **opt-in**：设置 → macOS 集成一键启用 +
批准引导，不启用不打扰）。遗留 TODO 保留：关联键升级为**端口 + 时间窗**，进一步消除端口复用误标
（见 `FeatureFlags.swift` 注释）。

---

### S1 内核集成回顾 (2026-05-17)：
- `Frameworks/LibXray.xcframework`（379MB，3 个 slice：iOS device / iOS sim / macOS）
- `Sources/XrayCore/XrayCore.swift` Swift 包装层（version / isRunning / setTunFd / run / stop / convertShareLinks / ping）
- 3 项 XrayCoreTests 全过：libXray dlopen 成功、`XrayVersion()` 返回真版本、`ConvertShareLinksToXrayJson()` 真翻 trojan 链接成 xray JSON
- macOS App 链入 XrayCore、启动无 crash、首页系统卡显示 xray-core 版本
- `scripts/build-libxray.sh` 一键重建脚本
- 已经发现并规避 gomobile + Xcode 26 的 maccatalyst 重复 framework 路径 bug

📊 **当前规模**：
- Sources/XrayCore + Sources/XrayConfig 等多模块
- **206 单测全过**（当前）
- iOS + macOS 双平台编译通过
- 订阅 / 节点 / 规则 / 测速 / 日志 / 持久化 / QR / IP 信息 / macOS 系统集成

✅ **Apple 准备**：
- 付费 Apple Developer 账号
- Network Extensions capability 自助启用
- 4 个 Bundle ID 注册
- App Group `group.com.sbraveyoung.qingzhou` 创建并绑定到 4 个 ID

🎯 **S2 代码已完成 (2026-05-17)** —— 详细测试步骤见 [S2-TESTING.md](S2-TESTING.md)。
- `Sources/XrayCore/TunnelAppGroup.swift`：主 App ↔ Extension 共享 xray JSON 的 helper
- `Apps/Tunnel-Shared/PacketTunnelProvider.swift`：真接 xray-core
  - `setTunnelNetworkSettings(IP=10.0.10.1/24, DNS=8.8.8.8/1.1.1.1, MTU=1500)`
  - 从 NEPacketTunnelFlow 通过 KVC 拿 `socket.fileDescriptor`
  - `XrayCore.setTunFd(fd)` + `XrayCore.run(configJSON: ..., geoDir: ..., mphCachePath: ...)`
- `Sources/QingzhouCore/NodeEncoder.swift`：Node → 分享链接字符串
- `Sources/QingzhouApp/AppState.startTunnel()`：Node → share link → xray JSON → AppGroup → 启动 Extension
- 验证：iOS + macOS + Tunnel.appex 都 BUILD SUCCEEDED，206 单测全过

⏭️ **真机调试在你那边**：见 [S2-TESTING.md](S2-TESTING.md) 一步步跑。跑通了进 S3。
