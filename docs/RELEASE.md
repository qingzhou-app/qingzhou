# 轻舟 / Qingzhou 自动化签名与 GitHub Releases 发行指南

本仓库通过 [`.github/workflows/release.yml`](../.github/workflows/release.yml) 与 [`scripts/package-macos-release.sh`](../scripts/package-macos-release.sh) 实现 **macOS 14+ 自动签名、Apple 公证装订、DMG/ZIP 打包、SHA-256 校验与 GitHub Releases 发布**（并支持可选的 iOS `.ipa` 签名导出）。

## 1. 所需 GitHub Repository Secrets

在仓库 `Settings → Secrets and variables → Actions` 配置以下密钥：

| Secret 名称 | 必填 | 说明 |
|---|---|---|
| `MACOS_CERT_P12_BASE64` | 是 | `Developer ID Application` 证书（`.p12`）的 Base64 编码 |
| `MACOS_CERT_PASSWORD` | 是 | 导出上述 `.p12` 文件时设置的密码 |
| `ASC_KEY_ID` | 推荐 | App Store Connect API Key ID（用于自动拉取 Developer ID 描述文件与 Apple 公证） |
| `ASC_ISSUER_ID` | 推荐 | App Store Connect API Issuer UUID |
| `ASC_KEY_P8_BASE64` | 推荐 | `AuthKey_<KEY_ID>.p8` 私钥的 Base64 编码 |
| `APPLE_TEAM_ID` | 可选 | Apple Developer Team ID（留空时自动读取 `Apps/project.yml` 中的 `DEVELOPMENT_TEAM`） |
| `MACOS_PROVISIONING_PROFILES_TAR_BASE64` | 可选 | 若不配置 ASC API Key，可将含 Developer ID `.provisionprofile` 的 `tar.gz` 转为 Base64 传入 |
| `IOS_CERT_P12_BASE64` / `IOS_CERT_PASSWORD` | 可选 | 配置后将同时归档并导出签名版 `Qingzhou-iOS.ipa` |
| `IOS_EXPORT_METHOD` | 可选 | iOS 导出方式，默认 `release-testing`（可设为 `ad-hoc` / `app-store-connect`） |

## 2. 本地导出 Secrets（示例命令）

在已安装签名证书的本机 macOS 终端执行：

```sh
# 1. 将钥匙串中导出的 Developer ID .p12 转为单行 Base64（直接复制进剪贴板）
base64 -i ~/Desktop/DeveloperID.p12 | tr -d '\n' | pbcopy

# 2. 将 App Store Connect API Key (.p8) 转为单行 Base64
base64 -i ~/Downloads/AuthKey_XXXXXXXXXX.p8 | tr -d '\n' | pbcopy

# 3. （可选）打包离线 Provisioning Profiles 目录
tar -czf - -C ~/Library/MobileDevice/"Provisioning Profiles" . | base64 | tr -d '\n' | pbcopy
```

## 3. 触发发版

- **方式 A（打标签自动发版，推荐）**：
  ```sh
  git tag v1.0.0
  git push origin v1.0.0
  ```
  含连字符的标签（如 `v1.0.0-rc.1`）会自动标记为 GitHub Pre-release。
- **方式 B（手动触发）**：在 GitHub `Actions → Release → Run workflow` 输入版本号（如 `v1.0.0`），可按需切换是否执行 Apple 公证或直接发布 Release。

## 4. 发行产物与用户端校验

每次 Release 会同时上传**带版本号**与**固定最新路径（canonical）**两套文件名，便于官网下载链接永久指向最新版本：

- `Qingzhou-macOS.dmg` / `Qingzhou-macOS-<version>.dmg`（拖拽安装至 `/Applications`）
- `Qingzhou-macOS.zip` / `Qingzhou-macOS-<version>.zip`（便携归档）
- `SHA256SUMS.txt`（全部安装包 SHA-256 摘要）

下载后可在终端校验完整性、签名与 Apple 公证状态：

```sh
shasum -a 256 -c SHA256SUMS.txt
codesign --verify --deep --strict --verbose=2 /Applications/Qingzhou.app
spctl -a -vvv -t install /Applications/Qingzhou.app
```
