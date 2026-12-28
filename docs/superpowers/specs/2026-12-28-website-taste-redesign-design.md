# 轻舟官网全站重设计（Taste Skill 2.6）与统一品牌图标设计规格

- **日期**：2026-12-28
- **状态**：已获用户确认，执行中
- **基线**：`main` @ `7726e51f`（保留工作区已有 40 项未提交改动与 3 项未跟踪文件不动）

---

## 1. 目标与范围

将 `docs/` 公开站点从“仅首页手工 HTML + 其余页面退化为 `jekyll-theme-cayman` / 本地 404”升级为**全站 19 页同构站点**，并同步重设计 iOS / macOS / Launch Screen / App 内徽章共享的**「深海航图 · 折帆轻舟」**品牌图标语言。

### 页面清单（19 页，零死链）
1. 产品首页：`docs/index.html`（中英双语 + 深浅双态，9 节不对称叙事节奏）
2. 文档总览：`docs/docs.html`（4 分组索引 + 实时检索过滤与计数对账）
3. 核心专题（3 页，由 `.md` 单一真源生成）：`PRIVACY.html`、`why-qingzhou.html`、`proxied-latency.html`
4. 公开技术与编译文档（14 页，由 `.md` 单一真源生成）：
   `BUILD.html`、`USAGE.html`、`CONTRIBUTING.html`、`ARCHITECTURE.html`、`SPLIT-EXIT.html`、`NODE-SCORING.html`、`NODE-SELECTION.html`、`SELECTION-REPLAY.html`、`FAILOVER.html`、`DNS.html`、`IPV6.html`、`QUIC.html`、`DOMAIN-TRAFFIC.html`、`IOS-LOGS.html`

### 非目标
- 不公开含内部集成分支记录与死链的 `docs/ROADMAP.md`（从 `docs/_config.yml` 排除，仓库内源文件保留）。
- 不修改现有 SwiftUI 业务页面或未授权的 `git commit` / `git push` / 线上发布。
- 不伪造功能、测速数字、命令行或第三方依赖 CDN 外链。

---

## 2. 视觉方向（Taste Skill 2.6「深海航图编辑风」）

- **资产来源**：复用 Taste Skill 2.6 自托管字体 `Figtree`（`docs/site/font.css` + `docs/site/OFL.txt`）与原生 `popover` 折叠菜单（`docs/site/menu.css` + `docs/site/menu.js`）。`brand` 与主题/语言按钮置于 `nav[data-ts-menu]` 之外。
- **色板来源**：取自 `docs/icon/qingzhou-jinghai-blue.svg`：
  - 深色：`#061321` 底面、`#0B1E33` 次表层、`#0F2742` 浮层、`#EEF6FF` 正文、`#9AC0E2` 辅文、`#38BDF8` 航道青、`#F4E7C2` 月牙暖金。
  - 浅色：`#F4F7FA` 纸白底面、`#EAF1F8` 次表层、`#FFFFFF` 浮层、`#0B1F33` 正文、`#3A5773` 辅文、`#0B5389` 深海靛、`#8A5608` 暖金。
  - 双态正文对比度 ≥ 4.5:1，非文本控件 ≥ 3:1。
- **反 AI 模板感约束**：禁用大写英文 Eyebrow、发光状态绿点胶囊、全页毛玻璃卡片墙、`01/02/03` 编号卡、Chip 标签云、装饰性分隔线与三列均分卡阵。
- **首页 9 节结构**：`ts-viewport` 首屏（含唯一保留静海玻璃工具质感的可交互工作台，演示数据显式标注）→ 工程基线偏移判断 → 16:9 双端实机视频与章节联动 → 经代理延迟 vs 直连 TCP 同轴对照 → 7 协议/分流/本地存储清单 → macOS 双出口多跳大幅尺度切换 → 手机端到端加密遥控时序轨道 → 10 模块进程隔离与三步本地签名编译 → 不等重技术札记与全站文档入口（`dispatch`）。
- **子页阅读体验**：`65ch` 书刊阅读栏宽、桌面侧栏/移动折叠 TOC、横向滚动宽表与 ASCII 图容器、代码块一键复制、面包屑、源文件直链与同组上下篇导览。

---

## 3. 单一真源生成器（`scripts/build-site.py`）

- 仅依赖 Python 3 标准库，支持：默认生成、`--check`（零漂移校验）、`--self-test`（解析、锚点、链接重写与零死链测试）。
- Markdown 渲染支持 YAML frontmatter 剥离、CJK+ASCII GitHub 兼容标题锚点去重、GFM 表格（外包 `.table-scroll`）、代码块（ASCII 图不挂复制按钮）、引用、嵌套列表、任务框、行内样式。
- 链接重写：站内 17 篇公开 `.md` 互链自动重写为 `.html#anchor`；越界 `../` 或已排除文件（`S2-TESTING.md`、`fixtures/selection-scenarios.example.json` 等）自动重写为 `https://github.com/qingzhou-app/qingzhou/blob/main/...`。
- Markdown 正文包裹在 `<article class="doc-prose" data-doc-markdown="true">`，使 `scripts/check-ui-copy.py` 严查 19 页外壳/营销文案，同时保持工程文档与法定披露原文边界。
- `docs/_config.yml` 移除 `theme: jekyll-theme-cayman`，排除 `ROADMAP.md` 与 `*.md`。

---

## 4. 统一品牌图标重设计（「深海航图 · 折帆轻舟」）

- **源矢量**：`docs/icon/qingzhou-jinghai-blue.svg`（1024×1024）与 `docs/icon/qingzhou-launch-logo.svg`（660×840）。
- **造型**：斜向深海渐变（`#06182B` → `#0C3A63` → `#165A8F`）与柔和右上月光晕；双曲风帆以干净的负空间桅杆切口区分主帆（亮白微渐变）与前帆（月雾淡蓝），配前掠轻舟流线船体、右上几何月牙暖金（`#F4E7C2`）与单道收敛水线/倒影（无裁边波浪、无文字、无 Q、无锁/盾/地球）。
- **多端导出（`scripts/gen_app_icon.swift`）**：
  - iOS `AppIcon.appiconset/icon_1024.png`：1024×1024 sRGB 无透明通道（`hasAlpha: no`）。
  - macOS `AppIcon.appiconset/icon_*.png`（10 尺寸）：Apple HIG 连续圆角方标（824×824 居中 + 柔和底影 + 1px 顶高光内描边）。
  - iOS `LaunchLogo.imageset/launch-logo{@1x,@2x,@3x}.png`：220×280 / 440×560 / 660×840 透明底。
- **App 内同步**：更新 `Sources/QingzhouApp/Theme/QingzhouTheme.swift` 中的 `JinghaiSailboatEmblem` 以 1:1 匹配新图标几何轮廓。

---

## 5. 规范同步与验证门禁

- 规则源 `.rulesync/rules/overview.md` §1/§4/§5 更新并运行 `rulesync generate`：客户端归 `ui-ux-pro-max` + `DESIGN.md`，Web 站归 `design-taste-frontend` + `look.mjs` + `scripts/build-site.py --check`。
- 新增 `Tests/QingzhouAppTests/WebsiteBuildTests.swift`（先红后绿）覆盖 19 页存在性、零死链、零 `cayman`、图标像素/无透明校验、`build-site.py --self-test/--check`。
- 将 `python3 scripts/build-site.py --check` 接入 `scripts/verify.sh`、`Tools/verify-local.sh`、`.github/workflows/ci.yml`。
- 实跑 Taste Skill `look.mjs --full` 检查 `index.html`（含 `--task` 交互）、`docs.html`、`PRIVACY.html`、`ARCHITECTURE.html`、`why-qingzhou.html` 五档视口截图并目测修瑕。
- 实跑 `./scripts/verify.sh`、`gate test` 收据、本地 `devgate reg` 预览与跨模型独立复核。
