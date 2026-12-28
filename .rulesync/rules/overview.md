---
root: true
targets: ["*"]
description: "轻舟 / Qingzhou 项目工程契约与产品界面零废话铁律"
globs: ["**/*"]
---

# 轻舟 / Qingzhou — 项目工程契约（AGENTS.md）

iOS 17+ / macOS 14+ 原生 SwiftUI VPN 客户端，基于 xray-core（经 `LibXray.xcframework` Go 绑定）。
Swift 6.0 严格并发；业务逻辑位于 SPM 包（`Sources/`），App 与扩展 Target 位于 Xcode 工程（`Apps/project.yml`，XcodeGen 生成）。

---

## 1. 命令速查（启动 / 构建 / 静态检查 / 单测）

```bash
# 首次环境准备（约 10 分钟、~380MB、不入库；缺失时 XrayCore 与 Xcode 工程无法编译）
./scripts/build-libxray.sh

# 工程生成与启动（改动 Apps/project.yml 或增删文件后必跑）
xcodegen generate --spec Apps/project.yml
open Apps/Qingzhou.xcodeproj                      # ⌘R 跑 Qingzhou-iOS（真机）或 Qingzhou-macOS

# SPM 编译类型检查与单元测试（覆盖 11 个测试 Target，不含 appex）
swift build                                       # 编译与 Swift 6 类型/并发检查
swift test                                        # 全量 SPM 单测与本地端到端套件
swift test --filter XrayConfigTests               # 仅跑单个测试 Target
swift test --filter NodeConverterTests/testVMess  # 仅跑单个测试用例
# 受限沙箱内模块缓存不可写时，将缓存指向 /tmp：
# CLANG_MODULE_CACHE_PATH=/tmp/qz-clang-cache SWIFTPM_MODULECACHE_OVERRIDE=/tmp/qz-swift-cache \
#   swift test --disable-sandbox --cache-path /tmp/qz-spm-cache

# 真实 Xcode Target 无签名构建（覆盖 Tunnel/Widget 扩展与更严格的并发检查）
./scripts/verify.sh                               # 串联 ui-copy → xcodegen → swift test → iOS & macOS xcodebuild
xcodebuild -project Apps/Qingzhou.xcodeproj -scheme Qingzhou-iOS -configuration Debug -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build
xcodebuild -project Apps/Qingzhou.xcodeproj -scheme Qingzhou-macOS -configuration Debug -destination 'generic/platform=macOS' CODE_SIGNING_ALLOWED=NO build

# 静态检查 / Lint（本机未装 swiftlint/swiftformat，以 CI 校验集为准）
sh Tools/check-scripts.sh                         # 检查 shell 脚本中 $VAR 紧跟非 ASCII 字符
python3 scripts/extract-geosite-cn.py --check     # 校验 geosite-cn.txt 与 geosite.dat 一致
python3 scripts/check-ui-copy.py                  # 校验产品界面零废话铁律与 rulesync 规则源同步
python3 scripts/build-site.py --check             # 校验 docs/ 全站静态 HTML 与 Markdown 单一真源一致
rulesync generate --check                         # 校验 .rulesync/rules/overview.md 与 AGENTS.md/CLAUDE.md 一致
plutil -lint Apps/App-Shared/PrivacyInfo.xcprivacy # 校验隐私清单 plist 格式
gofmt -l scripts/patches/                         # 检查 Go 补丁格式（输出须为空）
sed 's/__TUN_DEV__/lo0/g' Tools/qingzhou-guard/pf/qingzhou-guard.conf | pfctl -n -f -  # 校验 pf 语法
```

---

## 2. SDD 与工程纪律（`superpowers` / `openspec` 管辖）

- **先规范后编码**：任何非琐碎功能、跨模块修改或重构，必须先通过 `openspec` / `superpowers`（`brainstorming` + `writing-plans`）输出简短 Spec/Plan，经用户确认后再写业务代码。
- **严格 TDD**：新增功能与缺陷修复必须先编写失败测试（Red），再做最小实现转绿（Green），最后重构（Refactor）；禁止跳过测试直接改核心逻辑。
- **实跑证据验收**：完成前必须运行真实测试、静态检查及受影响 Target 的构建命令，以真实输出作为验收依据；禁止口头宣称「已完成 / 应该能过」。

---

## 3. 外部依赖查证（`context7` 管辖）

- 涉及 Apple 平台框架（SwiftUI iOS 17+/macOS 14+、`NetworkExtension`、`WidgetKit`、`ActivityKit`、`AppIntents`、Swift 6 并发）、唯一三方 Swift 依赖 `Yams`（5.1+）或 `xray-core` 配置结构时，优先调用 `context7`（`resolve-library-id` → `query-docs`）核验最新文档。
- 禁止凭记忆编写已弃用 API（如 `NavigationView`、`ObservableObject` 混用或旧版并发写法）。

---

## 4. UI 审美与人体工学交互（按端分工）

- **SwiftUI 原生客户端（`ui-ux-pro-max` + `DESIGN.md`）**：
  - 主力 UI Skill 为 `ui-ux-pro-max`（使用 `--stack swiftui`），严格遵守 `DESIGN.md` 与 `Sources/QingzhouApp/Theme/QingzhouTheme.swift` 中的「静海玻璃」Design Tokens（`JinghaiPalette` / `JinghaiCanvasBackground` / `.jinghaiGlassCard()` / `JinghaiPillBadge`）；禁止硬编码随意色值、紫蓝渐变模板与假大空占位文案。
  - 所有视图必须覆盖空态（带明确指引或 `ContentUnavailableView`）、加载态、报错态与极值文本截断（`.lineLimit` + `.layoutPriority`）；支持 Dynamic Type（禁止新增 8–10pt 固定像素字号）、减弱动态效果（`accessibilityReduceMotion`）、浅/深色独立无障碍对比度（正文 ≥ 4.5:1，非文本控件 ≥ 3:1）及触控热区（iOS 交互控件 ≥ 44×44pt）；禁止用 `.onTapGesture` 替代原生 `Button`。
- **Web 官网与文档站（`docs/`，`design-taste-frontend`）**：
  - 主力 UI Skill 为 `design-taste-frontend`（Taste Skill 2.6），采用「深海航图编辑风」：品牌色取自 `docs/icon/qingzhou-jinghai-blue.svg`，反模板感与反全页卡片墙，子页统一走 `scripts/build-site.py` 从 `docs/*.md` 单一真源生成同构 HTML（改动后须通过 `python3 scripts/build-site.py --check`）。
- **平台 UI 红线**：
  - Launch Screen 仅维护 `Apps/iOS/Resources/LaunchScreen.storyboard`，禁止改用 `Info.plist` 的 `UILaunchScreen` dict（会全屏拉伸）；修改后需删 App 并重启真机清缓存。
  - Toolbar 内禁止放 `NavigationLink`（iOS 会出现双返回按钮），统一用 `.navigationDestination(isPresented:)`。
  - `Form` 内 `.sheet` 必须挂在 `Form` 顶层且绑定稳定 `Bool`（挂进 `Section` 会在 cell 复用时打断弹窗）。
  - 图标源文件位于 `docs/icon/*.svg`，通过 `scripts/gen_app_icon.swift` 统一渲染 iOS / macOS / LaunchLogo 各尺寸 PNG。

---

## 5. 确定性验证与安全门禁（Harness & HITL）

- **UI 实跑渲染核验**：SwiftUI 界面改动完成后，必须调用 `XcodeBuildMCP`（`build_run_sim` / `screenshot` / `snapshot_ui`）在模拟器实际渲染截屏（核对浅/深色、不同尺寸、无障碍树与控制台报错）；若改动 `docs/` Web 静态页，则运行 `python3 scripts/build-site.py --check`、`python3 scripts/check-ui-copy.py` 与 Taste Skill 的 `look.mjs --full` 多视口核验（`1440 / 1024 / 768 / 390 / 320`、减弱动态效果及关键交互 `--task`）并逐张目测截图。
- **扩展与真机验收**：`Apps/Tunnel-Shared/` 等扩展代码不在 `swift test` 覆盖内，改后必须用 `xcodebuild` 编译；VPN 隧道扩展无法在模拟器运行，须真机验证且装包后关开一次 VPN 替换旧扩展进程。
- **HITL 人工确认门禁**：凡涉及 `git push`、创建/合并 PR、发版归档、改写 GitHub / Apple Developer / App Store Connect 等外部服务、或执行 `sudo`（如 `Tools/qingzhou-guard/` 安装与 pf 启停）等运维操作，一律先汇报完整方案待用户确认，禁止自行执行。

---

## 6. 仓库核心架构与必避工程红线

- **头号红线 — 改配置必改 `Apps/project.yml`**：`xcodegen generate` 每次均按 `entitlements.properties` 与 `info.properties` 覆写 `.entitlements` 和 `Info.plist`；直接改生成文件会在下次生成时丢失。
- **规则源红线 — 改 Agent 规范必改 `.rulesync/rules/overview.md`**：`AGENTS.md` 与 `CLAUDE.md` 由 `.rulesync/rules/overview.md` 经 `rulesync generate` 生成，禁止只改生成物；改动后须运行 `rulesync generate` 与 `rulesync generate --check`。
- **SPM 模块依赖隔离（自上而下）**：完整模块为 `QingzhouCore` / `QingzhouProtocols` / `QingzhouSubscription` / `QingzhouRules` / `QingzhouSpeedTest` / `QingzhouLogging` / `QingzhouApp` / `XrayConfig` / `XrayCore`。`QingzhouCore` 为无 IO/UI 公共底座；`XrayConfig` 纯 Swift 不依赖 `LibXray`；**`QingzhouApp` 严禁依赖 `XrayCore`**（85MB Go runtime 会拖慢主 App 冷启动 1–3 秒），分享链接转 xray 配置留在 `Apps/Tunnel-Shared/PacketTunnelProvider.swift`。
- **7 个 Xcode Target**：`Qingzhou-iOS` / `Qingzhou-macOS`（薄壳主 App）、`Qingzhou-Tunnel-iOS` / `Qingzhou-Tunnel-macOS`（PacketTunnel appex，经 `providerConfiguration["nodeJSON"]` 传配置）、`Qingzhou-Widget-iOS` / `Qingzhou-Widget-macOS`（WidgetKit + 交互 Intent）、`Qingzhou-Filter-macOS`（已从发行包下线的 SYSX 内容过滤系统扩展，激活铁律见 `project.yml` 注释）。
- **App Group 跨进程通信**：`group.com.sbraveyoung.qingzhou` 必须配在 `project.yml` 对应 Target 的 `entitlements.properties` 且在 Apple 后台关联 App ID；流量统计（`traffic-stats.json`）、域名载荷账本与 xray access log 均经此共享（假示例数据已删）。`Filter-macOS` 以 root 运行，必须走 XPC（`group.com.sbraveyoung.qingzhou.filter`）。
- **文档索引**：架构 `docs/ARCHITECTURE.md`｜编译签名 `docs/BUILD.md`｜真机日志 `docs/IOS-LOGS.md`｜IPv6 边界（改 DNS/FakeDNS 前必读）`docs/IPV6.md`｜QUIC 阻断（改路由前必读）`docs/QUIC.md`｜分流方案 `docs/SPLIT-EXIT.md`｜视觉规范 `DESIGN.md`。

---

## 7. 产品界面零废话铁律（直接把体验做对，别在界面里自我解释或自夸）

做产品与 UI 时，**严禁在用户界面中添加自我解释、交互自白、默认机制自夸或内部工程黑话等冗余文案**——设计怎么组织、默认怎么保护隐私、底层怎么实现，直接按正确方式落地即可，无需特意在界面上写出来告诉用户。

1. **禁写布局与交互方式的自白**：禁止「按场景聚合」「按连接次数排序」「点击查看详情」「点击修改…」「每维右侧是…」等描述布局或可点击性的废话。
2. **禁写默认状态与底层合规机制的自夸小字**：禁止在开关或设置项下写「默认关闭，不跨应用跟踪」「不影响…功能」「本地处理安全可靠」「默认参数已针对日常使用优化」等自证清白小字；完整法定披露归入 `docs/PRIVACY.md` 正文，控件本身表意充分时零副标题。
3. **禁暴露内部研发/架构黑话**：禁止在空态、报错或规则提示中出现「本机规则模拟」「IPIfNonMatch」「geosite 分类白名单」「V4 投影」「结构化维度」及内核版本号等内部术语。
4. **禁将负面开发约束与功能缺席写进界面（防指令泄漏）**：砍掉或隧道不支持的手动选项直接不呈现，严禁在页面、空态、角标或提示里留下「未实现」「暂不支持」「暂未开放」「已按要求隐藏」「已过滤」「不包含」「仅展示 / 仅显示前…」或版本升级免责等“墓碑文案”；约束执行回执与取舍理由只能写在聊天回复或工程文档中。
5. **删字检验**：凡删掉某句副标题、提示语或标签后，用户仍能一眼看懂并顺畅操作，这句话就是废话，必须删除。每次改动 UI 或文案后必须通过 `python3 scripts/check-ui-copy.py` 门禁。
