# 轻舟 / Qingzhou — 视觉与交互设计规范（DESIGN.md）

> 本文档从现有代码反推提炼，不推翻现有视觉方向，作为后续所有 SwiftUI 视图（iOS 17+ / macOS 14+ / WidgetKit）改造与新增的唯一设计契约。

---

## 1. 视觉方向与主题机制（Style A「静海玻璃 / Jinghai Maritime Glass」）

- **品牌溯源**：源自 `docs/icon/qingzhou-jinghai-blue.svg`（深海靛蓝 `#0C3A63 → #1C6CA8`、月牙暖金 `#F4E7C2`、纯白轻舟、海面微澜 `#CFE6F5`）及 iOS 启动背景 `Apps/iOS/Resources/Assets.xcassets/LaunchBackground.colorset`（`#0C3A63`）。
- **主题定义源码**：`Sources/QingzhouApp/Theme/QingzhouTheme.swift`（核心结构体 `JinghaiPalette`）。
- **主题注入链路**：
  - `VPNiOSApp.swift` 与 `VPNMacApp.swift` 根据 `state.settings.theme`（`.system` / `.light` / `.dark`）向根场景注入 `.preferredColorScheme`。
  - `RootView.swift` 在根节点统一注入 `.tint(palette.accent)`，并根据平台分支构建导航骨架：
    - **iOS**：5-Tab `TabView`（首页、节点、订阅、规则、设置）+ `NavigationStack`；连接明细由首页流量卡 push，日志由设置页 push。
    - **macOS**：`NavigationSplitView`（最小主窗 `880×560`，左侧分组侧栏含品牌头与底部玻璃状态卡）+ 独立 `Settings` 窗口（最小 `560×520`）+ `MenuBarExtra`。

---

## 2. 色板 Design Tokens（`JinghaiPalette`）

| 分类 | Token 名称 | 深色模式（Dark） | 浅色模式（Light） | 语义与使用场景 |
|---|---|---|---|---|
| **画布与环境光** | `canvasBase` | `#061321` | `#ECF4FB` | 底层全屏画布底色 |
| | `canvasGlowTop` | `#155485`（36%） | `#BAE2FF`（50%） | 左上角径向环境光晕（`x: 0.16, y: 0.08`） |
| | `canvasGlowBottom` | `#0C3A63`（42%） | `#D6ECFC`（42%） | 右下角径向环境光晕（`x: 0.86, y: 0.88`） |
| **磨砂玻璃面与描边** | `cardFill` | `#0E2640`（72%） | `#FFFFFF`（84%） | 叠加于 `.ultraThinMaterial` 之上的主卡片填色 |
| | `cardElevated` | `#133254`（78%） | `#F4F9FE`（96%） | 卡片内嵌子块、波形底板、模式切换胶囊容器 |
| | `cardBorderTop` | `#BAE0FF`（28%） | `#0C3A63`（20%） | 1pt 渐变内描边起点（`topLeading`） |
| | `cardBorderBottom` | `#BAE0FF`（12%） | `#0C3A63`（9%） | 1pt 渐变内描边终点（`bottomTrailing`）及基准网格线 |
| | `shadowColor` | `#020A16`（36%） | `#0C3A63`（8%） | 玻璃卡片与 Hero 悬浮投影 |
| **深海 Hero 横幅** | `heroGradientStart` | `#0C3A63` | `#0C3A63` | Hero 主控制条斜向渐变起点（`topLeading`） |
| | `heroGradientEnd` | `#185C92` | `#1C6CA8` | Hero 主控制条斜向渐变终点（`bottomTrailing`） |
| | `heroText` | `#F4F9FF` | `#FFFFFF` | Hero 内主状态标题文字 |
| | `heroSubtext` | `#CBE3F7` | `#D6ECFC` | Hero 内次级摘要、节点协议与会话统计行 |
| | `heroMoonGold` | `#F4E7C2` | `#F4E7C2` | 定时关闭倒计时、锁屏/锁定提示 |
| **品牌与语义色** | `accent` / `accentSoft` | `#38BDF8`（16%） | `#0F5C99`（11%） | 主交互、链接、图标徽章托底、主选高亮 |
| | `moonAccent` | `#F4E7C2` | `#A86D10` | 月牙点缀色、多跳「跳板节点」语义色 |
| | `connected` / `connectedSoft` | `#22C55E`（17%） | `#15803D`（12%） | 已连接、Root 中继、国内直连、低延迟 |
| | `warning` / `warningSoft` | `#F59E0B`（18%） | `#B45309`（13%） | 切换中、中等延迟、配置未就绪提示 |
| | `danger` | `#F87171` | `#DC2626` | 报错、高延迟、拒绝拦截（`REJECT`） |
| | `offline` / `offlineSoft` | `#94A3B8`（16%） | `#475569`（12%） | 未连接、未测速、禁用态占位 |
| **文本与数据可视化** | `primaryText` | `#F0F7FF` | `#0D253D` | 常规正文、实体主名称、关键数值 |
| | `secondaryText` | `#9AC0E2` | `#43627D` | 辅助标签、主机端口、相对时间与空态说明 |
| | `waveDown` | `#38BDF8` | `#0F6DB8` | 实时下行速率、下行波形与面积填充 |
| | `waveUp` | `#F4E7C2` | `#B87B14` | 实时上行速率、上行波形与面积填充 |
| | `boatPrimary` | `#FFFFFF` | `#0C3A63` | 波形轻舟主帆与船体 |
| | `boatSecondary` | `#F4E7C2` | `#1C6CA8` | 波形轻舟前帆 |
| | `boatWake` | `#CFE6F5`（58%） | `#0F6DB8`（42%） | 轻舟船底水波尾迹 |

- **延迟语义阈值（`JinghaiPalette.latencyColor(for:)`）**：`< 200 ms` → `connected`；`200–499 ms` → `warning`；`≥ 500 ms` → `danger`。

---

## 3. 字号与排版层级（Typography Scale）

全局遵循原生 SF Pro / SF Mono 与系统 Dynamic Type 缩放，按视图层高频分布收敛为以下 7 级：

| 层级 | SwiftUI 字体修饰符 | 典型用途 |
|---|---|---|
| **Hero 状态主标** | `.title3.bold()` | 首页 Hero「VPN 已连接 / 未连接」 |
| **实体主名称** | `.headline` | 当前节点名、订阅名、节点行标题、侧栏品牌名 |
| **卡片标题** | `.subheadline.weight(.semibold)` | `Card` 标题、`SplitExitPipelineCard` 标题、弹窗标题 |
| **核心实时读数** | `.callout.monospaced().weight(.semibold)` | 实时上下行速率、分流管道节点主 IP/名称 |
| **表单与输入正文** | `.body` / `.body.monospaced()` | 常规列表正文；规则/订阅 URL 输入框使用 `.monospaced()` |
| **次级指标与行辅文** | `.caption` / `.caption.monospaced()` | 副标题、测速延时胶囊、节点协议与 `host:port` |
| **微徽章与元信息** | `.caption2` / `.caption2.monospaced()` | 胶囊徽章、时间戳、表单底部说明、`systemMetadataStrip` 标签 |

- **排版纪律**：
  - 所有数字读数（速率、字节、延迟、倒计时、端口、版本号）必须带 `.monospaced()` 或 `.monospacedDigit()`，防止实时刷新跳动。
  - 适配四语（简体中文 / 繁体中文 / English / 日本語），禁止使用 `Text("a" + "b")` 字符串拼接（会绕过 `LocalizedStringKey` 查表）。
  - 列表行主名称须限制 `.lineLimit(1)` 并为右侧关键状态胶囊附加 `.layoutPriority(1)`。
  - **文案零废话纪律**：所有界面与官网文案须遵守 `AGENTS.md` §7「产品界面零废话铁律」（禁布局/交互自白、禁默认机制与合规自夸、禁内部研发黑话、禁负面约束与墓碑文案、执行删字检验），改动后须通过 `python3 scripts/check-ui-copy.py` 校验。

---

## 4. 间距、圆角与动效规范（Spacing, Radius & Motion）

### 圆角阶梯（均使用 `RoundedRectangle(..., style: .continuous)`）
- `JinghaiPalette.heroCornerRadius`：**`20pt`**（首页深海 Hero 控制卡）
- `JinghaiPalette.cardCornerRadius`：**`18pt`**（标准 `.jinghaiGlassCard()`、告警横幅）
- `JinghaiPalette.innerCornerRadius`：**`12pt`**（卡片内嵌模块、波形画布、`TrafficDAGView` 框、侧栏底部状态卡）
- `JinghaiPalette.stripCornerRadius`：**`14pt`**（`systemMetadataStrip` 等次级容器条带）
- **辅助微圆角 Token**：`JinghaiPalette.iconBadgeCornerRadius`（**`7pt`**，`24×24pt` 图标底托）、`JinghaiPalette.badgeCornerRadius`（**`6pt`**，协议/路由标签底托）、`JinghaiPalette.microCornerRadius`（**`4pt`**，微型图例/节点徽章）、`Capsule()`（状态胶囊、分段开关、Toast 浮层）

### 间距与布局网格
- **首页布局**：主纵向栈与 `LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: 14)], spacing: 14)` 统一 **`14pt`**；底部 `systemMetadataStrip` 网格 `adaptive(minimum: 125)` 间距 **`8pt / 10pt`**；外边距采用系统 `.padding()`。
- **容器内边距**：Hero `16pt`；通用 `Card` 与横幅 `14pt`；内嵌块 `horizontal: 10, vertical: 8–9pt`；胶囊 `horizontal: 8, vertical: 3–3.5pt`。
- **内部元素间距**：紧邻微件 `4pt`，常规组内 `6pt / 8pt`，卡片标题与内容区 `10pt / 12pt`。
- **阴影与描边**：`jinghaiGlassCard` 使用 `1pt` 渐变内描边 + `.shadow(color: palette.shadowColor, radius: 14, y: 6)`；Hero 使用 `1pt Color.white.opacity(0.22)` 描边 + `.shadow(color: palette.shadowColor, radius: 18, y: 8)`。

### 动效与减弱动态效果
- 状态切换弹簧：`.spring(duration: 0.35)`（Hero 开关态、Toast 浮层 `0.3s`）；微交互过渡：`.easeOut(duration: 0.15–0.16)`。
- `Canvas` 帧率：`TrafficWaveform` 为 `1/60s`，`TrafficDAGView` 为 `1/24s`。
- 所有动画与循环帧渲染必须检查 `@Environment(\.accessibilityReduceMotion)`，开启减弱动态效果时降级为静态渲染或 `nil` 动画。

---

## 5. 核心基础组件清单

| 组件名 | 所在文件 | 职责与复用规范 |
|---|---|---|
| `JinghaiCanvasBackground` | `Theme/QingzhouTheme.swift` | 深浅双态海洋大气背景（底色 + 双径向光晕） |
| `.jinghaiGlassCard(cornerRadius:)` | `Theme/QingzhouTheme.swift` | 磨砂玻璃修饰符（`.ultraThinMaterial` + `cardFill` + 渐变描边 + 投影） |
| `JinghaiPillBadge` | `Theme/QingzhouTheme.swift` | 统一胶囊徽章（支持可选 SF Symbol 与等宽字体） |
| `JinghaiSailboatEmblem` / `JinghaiWaveWatermark` / `JinghaiMiniBoatDrawer` | `Theme/QingzhouTheme.swift` | 品牌矢量轻舟徽章、Hero 水纹水印、波形踏浪小船 Canvas 绘制器 |
| `Card<Content>` | `Theme/JinghaiComponents.swift` | 通用静海玻璃卡片容器（`24×24` 主题软色图标块 + 标题 + 内容） |
| `JinghaiSettingsIconBadge` / `JinghaiSectionHeader` | `Theme/JinghaiComponents.swift` | 设置页圆角图标徽章与带语义图标的分区标题 |
| `.jinghaiListSurface()` | `Theme/JinghaiComponents.swift` | 为 `List` / `Form` 隐藏系统裸底并注入 `JinghaiCanvasBackground` |
| `JinghaiRouteBadge` | `Theme/JinghaiComponents.swift` | 统一路由语义胶囊（代理 / 直连 / 拒绝 / 混合），适配浅/深色 `JinghaiPalette` |
| `SubscriptionURLFormatter` | `Theme/JinghaiComponents.swift` | 订阅链接脱敏显示工具（保留域名/端口/路径，查询参数折叠为 `?…`） |
| `TrafficWaveform` | `HomeView.swift` | Catmull-Rom 平滑曲线 + 上包络轻舟实景流量波形 |
| `SplitExitPipelineCard` / `TrafficDAGView` | `Theme/SplitExitPipelineCard.swift` / `Theme/TrafficDAGView.swift` | 多跳链路与出口溯源可视化（交互式 DAG 图 / 响应式卡片双视图） |
| `FailoverBanner` / `DoHNoticeBanner` | `FailoverBanner.swift` / `DoHNoticeBanner.swift` | 节点故障一键切换告警条 / DoH 裸 IP 科普可关闭提示条 |
| `ToastCapsule` / `.toastOverlay(state:)` | `QuickRuleActions.swift` | 顶部胶囊轻提示（sheet 视图需显式再挂一层以防被遮挡） |
| `.quickRuleActions(host:state:)` | `QuickRuleActions.swift` | 跨平台域名一键加规则菜单（iOS 长按+左滑 / macOS 右键） |
| **图标体系** | 全局 | 100% 使用系统 SF Symbols 与 `Canvas` 矢量轻舟图形，禁止使用 Emoji 作为功能图标 |

---

## 6. 样式债务整改状态（全量设计系统收敛基线）

1. **全应用与小组件主题覆盖（已收敛）**：主 App 全部页面（`HomeView`、`NodesView`、`NodeDetailView`、`SubscriptionsView`、`RulesView`、`ConnectionsView`、`DomainAnalysisView`、`DomainDetailView`、`DomainTrafficView`、`LogsView`、`SettingsView` 及各 `Settings/*.swift`、`SplitExit*`、`AutomationGuideView`、`StatusBarMenu`、`DoHNoticeBanner`）与 `Apps/Widget-Shared/`（`QingzhouStatusWidget`、`QingzhouLiveActivity`）均已接入 `.jinghaiListSurface()` 与 `JinghaiPalette`；`TrafficDAGView` 警告态节点/连线已接入 `palette.warning`。
2. **语义色收敛与延迟分级函数统一（已收敛）**：`JinghaiPalette` 扩展 `heroStatus*`、`toggleTrack*`、`dangerSoft`、`trackerAccent/Soft`、`directLatencyColor(for:)`、`proxiedLatencyColor(for:)`、`routeColor(for:)`，消除各视图与横幅的裸系统色及双重延迟阈值实现。
3. **原生交互控件、触控热区与无障碍（已收敛）**：`TunnelToggleStyle`、`ProxyModeSegmentedControl`、`NodeRow` 与域名行已改为原生 `Button`；iOS 开关、列表微调与横幅/DAG 关闭按钮补充 44pt 触控热区或 `.accessibilityLabel`；高风险删除操作统一接入 `.confirmationDialog` 二次确认。
4. **`HomeView.swift` 硬编码 Hex 清零（已收敛）**：Hero 状态圆点与开关轨道色全部迁移至 `JinghaiPalette` 语义 Token。
5. **Dynamic Type 字体规范（已收敛）**：移除固定 `8–10pt` 像素字号，全面改为 `.caption2` / `.caption` 等语义字体；`SplitExitPipelineCard` 顶部使用 `ViewThatFits` 自适应布局且切换条与胶囊保持单行，消除竖向折字。
6. **圆角与间距 Token 化（已收敛）**：补充 `stripCornerRadius`、`iconBadgeCornerRadius`、`badgeCornerRadius`、`microCornerRadius` 命名 Token。
7. **共享组件归属、空态与浮层一致化（已收敛）**：`Card<Content>` 已下沉至 `Theme/JinghaiComponents.swift`；`ToastCapsule` 与 `.toastOverlay` 接入 `JinghaiPalette` 及 `accessibilityReduceMotion`（并在节点/订阅详情与二维码 Sheet 内独立挂载）；节点、订阅、规则搜索与云备份补齐 `ContentUnavailableView`。
   - **真机验收边界**：`Apps/Tunnel-Shared/` 隧道扩展与桌面/小组件真机运行态不在 iOS 模拟器验收覆盖内，装包后须在真机开关一次 VPN 完成扩展替换实测。
