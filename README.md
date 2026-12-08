# 轻舟 / Qingzhou

**轻舟已过万重山。** 把你自己的节点用到极致的原生 iOS / macOS VPN 客户端，基于 [xray-core](https://github.com/XTLS/Xray-core) 与 Swift 6.0。

> Native iOS 17+ / macOS 14+ VPN client built with SwiftUI & xray-core — zero data collection, open-source, bring your own nodes.

[![Website](https://img.shields.io/badge/website-GitHub%20Pages-0C3A63)](https://qingzhou-app.github.io/qingzhou/)
[![Platform](https://img.shields.io/badge/platform-iOS%2017%2B%20%7C%20macOS%2014%2B-1C6CA8)]()
[![Swift](https://img.shields.io/badge/Swift-6.0-F05138)]()
[![Tests](https://img.shields.io/badge/tests-1%2C458%2B%20SwiftPM-15803D)]()
[![License](https://img.shields.io/badge/license-MIT-0F5C99)](LICENSE)

🌐 **官方网站 / Project Site**：https://qingzhou-app.github.io/qingzhou/ · 🎬 **双端原生交互演示视频**：https://qingzhou-app.github.io/qingzhou/#showcase · 📄 **隐私政策 / Privacy**：https://qingzhou-app.github.io/qingzhou/PRIVACY

---

## 下载与安装 / Download

所有正式版由 GitHub Actions 自动构建、通过 1,458+ 项自动化回归测试，并使用 Apple `Developer ID Application` 签名与 Apple 公证装订后发布至 [GitHub Releases](https://github.com/qingzhou-app/qingzhou/releases)：

- **macOS 14+ 公证安装包（推荐）**：[`Qingzhou-macOS.dmg`](https://github.com/qingzhou-app/qingzhou/releases/latest/download/Qingzhou-macOS.dmg)
- **macOS 14+ 便携压缩包**：[`Qingzhou-macOS.zip`](https://github.com/qingzhou-app/qingzhou/releases/latest/download/Qingzhou-macOS.zip)
- **SHA-256 校验文件**：[`SHA256SUMS.txt`](https://github.com/qingzhou-app/qingzhou/releases/latest/download/SHA256SUMS.txt)
- **全部历史版本与 iOS 获取说明**：[GitHub Releases](https://github.com/qingzhou-app/qingzhou/releases) · [自动化签名发版说明](docs/RELEASE.md)

---

## 核心特性与技术亮点

轻舟不提供、不转售任何节点服务——导入你自己的订阅或分享链接，剩下的交给轻舟：

1. **「静海玻璃」原生双端 UI 与实时可观测**
   - 100% 原生 SwiftUI（浅/深色独立设计令牌 `JinghaiPalette`、动态字体、减弱动态效果适配），iOS 5-Tab + macOS `NavigationSplitView` / 菜单栏常驻。
   - **60fps 轻舟踏浪实时流量波形**（Catmull-Rom 上下行曲线 + 物理/隧道双出口公网 IP 实测）与**交互式实时流量 DAG 路径拓扑图**（直观呈现 `TUN → 规则引擎 → 代理 / 多跳 / 直连 / 拦截` 字节占比与归属地）。
   - **连接明细与月度域名流量账本**：按路由筛选实时连接、跨会话统计日/月域名流量排行与规则溯源，支持一键补加规则与脱敏导出。
2. **7 大协议矩阵与多格式订阅生态**
   - 原生支持 **VLESS**（含 XTLS-RPRX-Vision / **REALITY**）、**VMess**、**Trojan**、**Shadowsocks**（SIP002 / Legacy / 2022）、**Hysteria2**（端口跳跃 `mport` / Salamander / Brutal / QUIC keepalive）、**WireGuard**（`wg://` / `wireguard://` / `.conf` / Clash YAML）与 **SOCKS5**。
   - 兼容标准 Base64 订阅、SIP008、Clash / Mihomo / Stash YAML、二维码扫码与剪贴板导入；智能多 UA 协商与节点指纹保活，自动识别倍率标签（`0.5x` / `2x`）。
3. **双维度测速、四维自动择优与零断流热切**
   - 独有隧道内**「经代理延迟」**终裁探测，真实走完协议握手与目标往返，识破出口绕路与「假活节点」（[原理解析](docs/proxied-latency.md)）。
   - 综合**延迟、稳定性、零额外流量消耗的被动观测带宽、节点倍率成本**四维打分，提供「速度优先 / 均衡 / 省流量」三档预设与「为什么选它」透明拆解，内置防抖黏性门槛与故障冷却。
   - 切节点或调规则按 SHA-256 摘要**零断流热替换**出站，支持可选流量心跳死链检测与首页一键故障切换。
4. **手机端到端加密远程控制 Mac（局域网 + 跨网救网）**
   - **零云端中转服务器**：256-bit 随机预共享密钥仅存本机钥匙串（不进 iCloud），扫码配对；每次会话采用 `X25519` 临时密钥协商 + `HKDF-SHA256` + `ChaCha20-Poly1305` AEAD 逐帧认证加密与防重放。
   - 同局域网通过 Bonjour（`_qingzhou-ctrl._tcp`）自动发现（手机开 VPN 亦可直连）；出门在外通过 Tailscale 虚拟网段（`100.64.0.0/10` / `fd7a:115c:a1e0::/48`）跨网直连。
   - 内置 Tailscale 控制面与数据面双逃逸规则：即使 Mac 因切错失效节点断网，手机仍可跨网连入触发**「一键测速择优」远程救活 Mac 网络**。
5. **精细化路由引擎、双栈 FakeDNS 与智能 QUIC**
   - 支持**规则分流、全局代理、无节点直连**三大模式（无代理节点亦可独立运行本机流量洞察与追踪器拦截）。
   - 内置 `geosite-cn` / `cn-domains` / `tracker-domains`，支持 `DOMAIN` / `IP-CIDR` / `GEOIP` / `GEOSITE` 与远程规则集热更新、完整 Geo 库升级、TUN 双栈 FakeDNS 劫持以及智能三档 QUIC 策略。
6. **macOS 双出口多跳分流与内核级 `pf` 断网开关**
   - 支持国内直连 + 海外「高速跳板（Hop）→ 固定独享落地（Exit）」双出口多跳链式转发与多跳 DAG 监控（[设计文档](docs/SPLIT-EXIT.md)）。
   - 可选配套开源本地守护工具 [`Tools/qingzhou-guard/`](Tools/qingzhou-guard/README.md)，通过 macOS `pf` 防火墙锚点阻断非隧道逃逸、防断流泄露，并支持随出口自动同步系统时区、指定 App 启动自动连 VPN。
7. **Apple 全生态集成与四语完整适配**
   - 主屏 / 锁屏 / iOS 18 控制中心 / macOS 通知中心小组件（深层心跳验活）、灵动岛 Live Activity、Siri & 快捷指令、专注模式联动、扩展独立托管定时自动关闭。
   - 简体中文、繁體中文、English、日本語四语 100% 完整本地化（5 套 `.xcstrings` 经 CI 零缺漏验证）。
8. **零数据收集、个人 iCloud 时光机与严苛架构隔离**
   - **不向开发者收集任何用户数据**（`PrivacyInfo.xcprivacy` 声明 `Data Not Collected`），无账号、无遥测、无任何统计/监控 SDK；日志导出与诊断转储自动脱敏。
   - 配置默认镜像至你自己的个人 iCloud Drive（最多保留 5 份滚动历史可随时回滚，访问历史与测速诊断打标 `isExcludedFromBackup` 仅留本机，可一键关闭）。

---

## 架构概览

10 个 Swift Package 模块 + 7 个 Xcode Target，严格自上而下依赖隔离；主 App 严禁链接 `LibXray`（85MB Go runtime），确保冷启动 `< 1s`：

```
┌──────────────────────────────────────────────────────────┐
│  Qingzhou-iOS / Qingzhou-macOS (SwiftUI, 0 LibXray, <1s) │
│  - 订阅/节点/规则/流量 DAG/月度域名分析/手机远程控制     │
│  - VPNTunnelManager + CloudVault + Widget / LiveActivity │
└──────────────────────────┬───────────────────────────────┘
                           │ providerConfiguration["nodeJSON"]
                           ▼
┌──────────────────────────────────────────────────────────┐
│  Qingzhou-Tunnel-iOS / macOS.appex (NEPacketTunnel, 50MB)│
│  - PacketTunnelProvider + socketpair TUN shim            │
│  - XrayConfig (纯 Swift 转换 / 双出口多跳 / Tailscale逃逸)│
│  - XrayCore (LibXray.xcframework / xray-core Go 内核)    │
└──────────────────────────────────────────────────────────┘
```

详见 [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md)。

---

## 编译与验证

```bash
git clone https://github.com/qingzhou-app/qingzhou.git
cd qingzhou

# 1. 构建 LibXray.xcframework（约 10 分钟、~380MB、仅首次需要）
./scripts/build-libxray.sh

# 2. 生成 Xcode 工程（修改 Apps/project.yml 或增删文件后执行）
brew install xcodegen
xcodegen generate --spec Apps/project.yml

# 3. 一键全量校验（xcodegen → 1,458+ swift test → iOS & macOS 双端构建）
./scripts/verify.sh

# 4. 打开工程真机运行
open Apps/Qingzhou.xcodeproj
```

详细编译、签名与真机调试指引见 [docs/BUILD.md](docs/BUILD.md) 与 [docs/IOS-LOGS.md](docs/IOS-LOGS.md)。

---

## 文档索引

- [项目官网 / GitHub Pages](https://qingzhou-app.github.io/qingzhou/) — 特性全景与实时拓扑交互演示
- [docs/why-qingzhou.md](docs/why-qingzhou.md) — 省流量、稳、顺手背后的工程取舍
- [docs/proxied-latency.md](docs/proxied-latency.md) — 经代理延迟：识破绕路与假活节点
- [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) — 模块拆分与架构取舍
- [docs/SPLIT-EXIT.md](docs/SPLIT-EXIT.md) — macOS 双出口多跳与防泄露分流方案
- [docs/BUILD.md](docs/BUILD.md) — 编译、签名与真机调试
- [docs/USAGE.md](docs/USAGE.md) — 使用指南
- [docs/PRIVACY.md](docs/PRIVACY.md) — 隐私政策（[在线版](https://qingzhou-app.github.io/qingzhou/PRIVACY)）
- [docs/IPV6.md](docs/IPV6.md) · [docs/QUIC.md](docs/QUIC.md) · [docs/FAILOVER.md](docs/FAILOVER.md) — 网络边界专题文档

---

## 协议 / License

本仓库代码基于 **MIT** 协议开源，见 [LICENSE](LICENSE)。

依赖的开源组件（主 Swift 包唯一三方依赖为 `Yams`）：

| 库 | 协议 | 用途 |
|---|---|---|
| [xray-core](https://github.com/XTLS/Xray-core) | MPL-2.0 | 代理协议核心 |
| [libXray](https://github.com/xtlsapi/libXray) | MIT | xray-core 的 iOS / macOS binding |
| [Yams](https://github.com/jpsim/Yams) | MIT | Clash / Mihomo YAML 解析 |

## 使用须知

- 17 岁以上用户使用。
- 不应用于任何违反当地法律法规的用途。
- 开发者不运营任何代理节点，不为通过本工具的流量负责。

## 支持这个项目 / Support

轻舟是免费开源项目，靠用户捐赠维持开发。如果它帮到了你：

[![爱发电](https://img.shields.io/badge/爱发电-支持一下-946ce6?logo=github-sponsors&logoColor=white)](https://afdian.com/a/qingzhou-app)
[![Ko-fi](https://img.shields.io/badge/Ko--fi-Buy%20me%20a%20coffee-ff5e5b?logo=ko-fi&logoColor=white)](https://ko-fi.com/qingzhou)

- 🇨🇳 大陆用户：[爱发电](https://afdian.com/a/qingzhou-app)（支付宝 / 微信）
- 🌍 Overseas: [Ko-fi](https://ko-fi.com/qingzhou) (credit card / PayPal)
- ₮ USDT (TRC-20): `TDczVRXsMNZ6ySqWipxqLfVgdqpnrpCoAE`

捐赠者如愿意留名，会列入下方鸣谢名单（默认匿名）。
Sponsors who opt in will be credited below (anonymous by default).

### 鸣谢 / Sponsors

感谢每一位支持者。Thank you to all our sponsors!

<!-- sponsors:start -->
<!-- sponsors:end -->

## 反馈

[GitHub Issues](https://github.com/qingzhou-app/qingzhou/issues)
