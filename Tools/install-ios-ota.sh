#!/bin/sh
# 一条命令：编译签名 Qingzhou-iOS Release → 打包 IPA → 生成 OTA manifest 与安装页 → 发布到 devgate /_builds/qingzhou-ios/。
#
# 用法（在桌面「终端」Aqua 会话里执行，无需 USB 数据线）：
#   sh Tools/install-ios-ota.sh                         # 编译并发布无线安装页
#   sh Tools/install-ios-ota.sh --check                 # 只做预检，不编译、不写产物
#   sh Tools/install-ios-ota.sh --host <tailscale-host> # 手动指定 Tailscale HTTPS 域名
#
# 兼容性说明：全文使用 POSIX sh 语法（不用数组、不用进程替换），
# 且所有变量统一写作 ${VAR}，保证 `sh Tools/check-scripts.sh` 零告警。

set -eu

MODE="build"
HOST_OVERRIDE=""

while [ "$#" -gt 0 ]; do
  case "${1}" in
    --check)
      MODE="check"
      shift
      ;;
    --host)
      if [ "$#" -lt 2 ] || [ -z "${2}" ]; then
        echo "缺少 --host 参数值" >&2
        exit 2
      fi
      HOST_OVERRIDE="${2}"
      shift 2
      ;;
    -h|--help)
      echo "用法：sh Tools/install-ios-ota.sh [--check] [--host <tailscale-host>]"
      exit 0
      ;;
    *)
      echo "未知参数：${1}（可用：--check、--host <domain>）" >&2
      exit 2
      ;;
  esac
done

REPO="$(cd "$(dirname "$0")/.." && pwd)"
TS="$(date +%Y%m%d-%H%M%S)"
BUILD_TIME="$(date '+%Y-%m-%d %H:%M:%S')"
BUILD_DIR="/tmp/qingzhou-ios-ota-build-${TS}"
BUILD_LOG="/tmp/qingzhou-ios-ota-build-${TS}.log"
STAGE_DIR="/tmp/qingzhou-ios-ota-stage-${TS}"
OUT_ROOT="${HOME}/.local-preview/builds"
OUT_DIR="${OUT_ROOT}/qingzhou-ios"
ICON_SRC="${REPO}/Apps/iOS/Resources/Assets.xcassets/AppIcon.appiconset/icon_1024.png"
CADDY_PANEL_URL="http://127.0.0.1:18080/_panel"

log() {
  printf '%s %s\n' "$(date '+%F %T')" "$*"
}

logtail() {
  file="${1}"
  lines="${2:-40}"
  tail -n "${lines}" "${file}" 2>/dev/null | while IFS= read -r l; do
    printf '    %s\n' "${l}"
  done
}

curl_direct() {
  env -u http_proxy -u https_proxy -u ALL_PROXY -u all_proxy -u HTTP_PROXY -u HTTPS_PROXY \
    curl --noproxy '*' "$@"
}

resolve_devgate_host() {
  if [ -n "${HOST_OVERRIDE}" ]; then
    printf '%s\n' "${HOST_OVERRIDE}"
    return 0
  fi

  TS_BIN=""
  if command -v tailscale >/dev/null 2>&1; then
    TS_BIN="$(command -v tailscale)"
  elif [ -x "/Applications/Tailscale.app/Contents/MacOS/Tailscale" ]; then
    TS_BIN="/Applications/Tailscale.app/Contents/MacOS/Tailscale"
  fi

  if [ -n "${TS_BIN}" ]; then
    DETECTED="$("${TS_BIN}" status --json 2>/dev/null | python3 -c '
import json, sys
try:
    data = json.load(sys.stdin)
    dns = (data.get("Self") or {}).get("DNSName", "")
    print(dns.rstrip("."))
except Exception:
    pass
' 2>/dev/null || true)"
    if [ -n "${DETECTED}" ]; then
      printf '%s\n' "${DETECTED}"
      return 0
    fi
  fi

  if [ -f "${HOME}/.local-preview/Caddyfile" ]; then
    DETECTED="$(python3 -c '
import re, sys
text = open(sys.argv[1], encoding="utf-8", errors="ignore").read()
m = re.search(r"([a-zA-Z0-9.-]+\.ts\.net)", text)
if m:
    print(m.group(1))
' "${HOME}/.local-preview/Caddyfile" 2>/dev/null || true)"
    if [ -n "${DETECTED}" ]; then
      printf '%s\n' "${DETECTED}"
      return 0
    fi
  fi

  return 1
}

log "===== 轻舟 iOS 无线 OTA 打包开始 ${TS}（模式：${MODE}）====="
log "仓库：${REPO}"

# ---------- 1. 预检 ----------
log "--- 1/5 预检"
for tool in xcodegen xcodebuild codesign ditto plutil sips security curl python3 shasum; do
  command -v "${tool}" >/dev/null 2>&1 || { log "❌ 缺少命令：${tool}"; exit 1; }
done
[ -f "${REPO}/Apps/project.yml" ] || { log "❌ 找不到 Apps/project.yml：${REPO}"; exit 1; }
[ -f "${ICON_SRC}" ] || { log "❌ 找不到应用图标源文件：${ICON_SRC}"; exit 1; }

if ! security find-identity -v -p codesigning 2>/dev/null | grep -q "Apple Development"; then
  log "❌ 找不到有效的 Apple Development 签名身份"
  exit 1
fi

PROFILE_CHECK_OUT="$(python3 - <<'PY'
import datetime
import glob
import os
import plistlib
import subprocess
import sys

targets = [
    "com.sbraveyoung.qingzhou.ios",
    "com.sbraveyoung.qingzhou.ios.tunnel",
    "com.sbraveyoung.qingzhou.ios.widget",
]
dirs = [
    os.path.expanduser("~/Library/Developer/Xcode/UserData/Provisioning Profiles"),
    os.path.expanduser("~/Library/MobileDevice/Provisioning Profiles"),
]
files = []
for d in dirs:
    if os.path.isdir(d):
        files.extend(glob.glob(os.path.join(d, "*.mobileprovision")))

now = datetime.datetime.now(datetime.timezone.utc)
best = {}

for path in files:
    try:
        raw = subprocess.check_output(
            ["security", "cms", "-D", "-i", path],
            stderr=subprocess.DEVNULL,
        )
        pl = plistlib.loads(raw)
    except Exception:
        continue

    exp = pl.get("ExpirationDate")
    if exp is None:
        continue
    if exp.tzinfo is None:
        exp = exp.replace(tzinfo=datetime.timezone.utc)
    if exp <= now:
        continue

    devices = pl.get("ProvisionedDevices") or []
    if not devices:
        continue

    ent = pl.get("Entitlements") or {}
    app_id = ent.get("application-identifier", "")
    team_ids = pl.get("TeamIdentifier") or []
    team = team_ids[0] if team_ids else ""

    for bid in targets:
        if app_id.endswith("." + bid):
            ne = ent.get("com.apple.developer.networking.networkextension") or []
            groups = ent.get("com.apple.security.application-groups") or []
            ok_ne = "packet-tunnel-provider" in ne
            ok_grp = "group.com.sbraveyoung.qingzhou" in groups
            prev = best.get(bid)
            if prev is None or exp > prev["exp"]:
                best[bid] = {
                    "exp": exp,
                    "team": team,
                    "dev_count": len(devices),
                    "ok_ne": ok_ne,
                    "ok_grp": ok_grp,
                }

if not best:
    print("FAIL:本机未找到任何有效的 iOS Development 描述文件（需含已注册真机 UDID）")
    sys.exit(1)

missing = []
bad_ent = []
for bid in targets:
    info = best.get(bid)
    if info is None:
        missing.append(bid)
    else:
        exp_str = info["exp"].strftime("%Y-%m-%d")
        print(
            "PROFILE:%s|team=%s|devices=%d|exp=%s|ne=%s|grp=%s"
            % (
                bid,
                info["team"],
                info["dev_count"],
                exp_str,
                "OK" if info["ok_ne"] else "MISSING",
                "OK" if info["ok_grp"] else "MISSING",
            )
        )
        if not info["ok_ne"] or not info["ok_grp"]:
            bad_ent.append(bid)

if bad_ent:
    print("FAIL:描述文件缺少 VPN 或 App Group 权限：" + ",".join(bad_ent))
    sys.exit(1)

if missing:
    print("WARN:以下描述文件未在本地缓存，编译时将尝试自动拉取：" + ",".join(missing))
PY
)" || {
  log "❌ 描述文件预检失败"
  printf '%s\n' "${PROFILE_CHECK_OUT}"
  exit 1
}

printf '%s\n' "${PROFILE_CHECK_OUT}" | while IFS= read -r line; do
  case "${line}" in
    PROFILE:*)
      log "    描述文件：${line#PROFILE:}"
      ;;
    WARN:*)
      log "    ⚠️ ${line#WARN:}"
      ;;
    *)
      [ -n "${line}" ] && log "    ${line}"
      ;;
  esac
done

DEVGATE_HOST="$(resolve_devgate_host || true)"
if [ -z "${DEVGATE_HOST}" ]; then
  log "❌ 无法解析 Tailscale 域名，请使用 --host <your-mac.ts.net> 指定"
  exit 1
fi

if [ -d "${OUT_ROOT}" ]; then
  [ -w "${OUT_ROOT}" ] || { log "❌ 输出目录不可写：${OUT_ROOT}"; exit 1; }
elif [ -d "${HOME}/.local-preview" ]; then
  [ -w "${HOME}/.local-preview" ] || { log "❌ 目录不可写：${HOME}/.local-preview"; exit 1; }
else
  log "❌ 找不到 devgate 目录：${HOME}/.local-preview"
  exit 1
fi

LOCAL_CODE="$(curl_direct -sS -m 5 -o /dev/null -w '%{http_code}' "${CADDY_PANEL_URL}" 2>/dev/null || echo "000")"
if [ "${LOCAL_CODE}" != "200" ]; then
  log "❌ 本地 devgate 网关不可达：${CADDY_PANEL_URL} → HTTP ${LOCAL_CODE}"
  exit 1
fi

HTTPS_PANEL_URL="https://${DEVGATE_HOST}/_panel"
HTTPS_CODE="$(curl_direct -sS -m 8 -o /dev/null -w '%{http_code}' "${HTTPS_PANEL_URL}" 2>/dev/null || echo "000")"
if [ "${HTTPS_CODE}" != "200" ]; then
  log "❌ Tailscale HTTPS 网关不可达：${HTTPS_PANEL_URL} → HTTP ${HTTPS_CODE}"
  exit 1
fi

PROJ_VER="$(awk -F'"' '/^[[:space:]]*MARKETING_VERSION:/ {print $2; exit}' "${REPO}/Apps/project.yml")"
PROJ_BUILD="$(awk -F'"' '/^[[:space:]]*CURRENT_PROJECT_VERSION:/ {print $2; exit}' "${REPO}/Apps/project.yml")"
log "    目标版本：轻舟 iOS ${PROJ_VER:-未知} (${PROJ_BUILD:-未知})"
log "    Tailscale HTTPS：https://${DEVGATE_HOST}（本地 ${LOCAL_CODE} / 远端 ${HTTPS_CODE}）"
log "    输出目录：${OUT_DIR}"
log "    OK"

if [ "${MODE}" = "check" ]; then
  log "===== 预检通过（--check 到此结束，未编译、未写入产物）====="
  exit 0
fi

# ---------- 2. 编译签名 Qingzhou-iOS Release ----------
log "--- 2/5 编译签名 Qingzhou-iOS Release（自动开发签名，耗时约 1-2 分钟）"
( cd "${REPO}" && xcodegen generate --spec Apps/project.yml >/dev/null 2>&1 )

if ! ( cd "${REPO}" && xcodebuild \
  -project Apps/Qingzhou.xcodeproj \
  -scheme Qingzhou-iOS \
  -configuration Release \
  -destination 'generic/platform=iOS' \
  -derivedDataPath "${BUILD_DIR}" \
  -allowProvisioningUpdates \
  build >"${BUILD_LOG}" 2>&1 ); then
  log "❌ 编译或签名失败"
  if grep -qE "errSecInternalComponent|User interaction is not allowed" "${BUILD_LOG}" 2>/dev/null; then
    log "⚠️ 检测到非桌面会话钥匙串限制（errSecInternalComponent）：请在 Mac 桌面「终端」里执行 sh Tools/install-ios-ota.sh"
  fi
  logtail "${BUILD_LOG}" 40
  log "完整日志：${BUILD_LOG}"
  rm -rf "${BUILD_DIR}" "${STAGE_DIR}"
  exit 1
fi

APP_BUNDLE="${BUILD_DIR}/Build/Products/Release-iphoneos/Qingzhou-iOS.app"
[ -d "${APP_BUNDLE}" ] || { log "❌ 构建产物不存在：${APP_BUNDLE}"; exit 1; }

for prof in \
  "${APP_BUNDLE}/embedded.mobileprovision" \
  "${APP_BUNDLE}/PlugIns/Qingzhou-Tunnel-iOS.appex/embedded.mobileprovision" \
  "${APP_BUNDLE}/PlugIns/Qingzhou-Widget-iOS.appex/embedded.mobileprovision"; do
  if [ ! -f "${prof}" ]; then
    log "❌ 缺少嵌入式描述文件：${prof}"
    exit 1
  fi
done

if ! codesign --verify --deep --strict "${APP_BUNDLE}" >/dev/null 2>&1; then
  log "❌ 代码签名深度校验失败：${APP_BUNDLE}"
  exit 1
fi

SIGN_INFO="$(codesign -dv --verbose=2 "${APP_BUNDLE}" 2>&1 || true)"
TEAM_ID="$(printf '%s\n' "${SIGN_INFO}" | awk -F= '/^TeamIdentifier=/{print $2; exit}')"
if printf '%s\n' "${SIGN_INFO}" | grep -q "Signature=adhoc" || [ -z "${TEAM_ID}" ] || [ "${TEAM_ID}" = "not set" ]; then
  log "❌ 检测到临时签名或缺少 TeamIdentifier，无法无线安装到 iPhone"
  exit 1
fi

for target_bin in \
  "${APP_BUNDLE}" \
  "${APP_BUNDLE}/PlugIns/Qingzhou-Tunnel-iOS.appex" \
  "${APP_BUNDLE}/PlugIns/Qingzhou-Widget-iOS.appex"; do
  ENT_XML="$(codesign -d --entitlements :- "${target_bin}" 2>/dev/null || true)"
  if ! printf '%s\n' "${ENT_XML}" | grep -q "packet-tunnel-provider"; then
    log "❌ 缺少 packet-tunnel-provider 权限：${target_bin}"
    exit 1
  fi
  if ! printf '%s\n' "${ENT_XML}" | grep -q "group.com.sbraveyoung.qingzhou"; then
    log "❌ 缺少 group.com.sbraveyoung.qingzhou 权限：${target_bin}"
    exit 1
  fi
done

BUNDLE_ID="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "${APP_BUNDLE}/Info.plist")"
SHORT_VER="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "${APP_BUNDLE}/Info.plist")"
BUILD_VER="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "${APP_BUNDLE}/Info.plist")"
log "    OK：${BUNDLE_ID} ${SHORT_VER} (${BUILD_VER})，Team=${TEAM_ID}"

# ---------- 3. 打包 IPA ----------
log "--- 3/5 打包 IPA"
rm -rf "${STAGE_DIR}"
mkdir -p "${STAGE_DIR}/Payload" "${OUT_DIR}"
ditto "${APP_BUNDLE}" "${STAGE_DIR}/Payload/Qingzhou-iOS.app"

IPA_NAME="Qingzhou-iOS-${SHORT_VER}-${BUILD_VER}.ipa"
IPA_VER="${OUT_DIR}/${IPA_NAME}"
IPA_LATEST="${OUT_DIR}/Qingzhou-iOS.ipa"
rm -f "${IPA_VER}" "${IPA_LATEST}"
ditto -c -k --sequesterRsrc --keepParent "${STAGE_DIR}/Payload" "${IPA_VER}"
cp -f "${IPA_VER}" "${IPA_LATEST}"

IPA_BYTES="$(wc -c < "${IPA_VER}" | tr -d '[:space:]')"
IPA_MB="$(python3 -c 'import sys; print(f"{int(sys.argv[1]) / (1024 * 1024):.1f} MB")' "${IPA_BYTES}")"
IPA_SHA256="$(shasum -a 256 "${IPA_VER}" | awk '{print $1}')"
IPA_SHA_SHORT="$(printf '%s' "${IPA_SHA256}" | cut -c1-12)"
log "    OK：${IPA_VER}（${IPA_MB}，SHA-256 ${IPA_SHA_SHORT}...）"

# ---------- 4. 生成 OTA manifest.plist、图标与手机安装页 ----------
log "--- 4/5 生成 OTA manifest.plist、图标与手机安装页"
sips -z 57 57 "${ICON_SRC}" --out "${OUT_DIR}/icon-57.png" >/dev/null
sips -z 512 512 "${ICON_SRC}" --out "${OUT_DIR}/icon-512.png" >/dev/null

BASE_URL="https://${DEVGATE_HOST}/_builds/qingzhou-ios"
MANIFEST_NAME="manifest-${SHORT_VER}-${BUILD_VER}.plist"
MANIFEST_VER="${OUT_DIR}/${MANIFEST_NAME}"
MANIFEST_LATEST="${OUT_DIR}/manifest.plist"

cat > "${MANIFEST_VER}" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>items</key>
    <array>
        <dict>
            <key>assets</key>
            <array>
                <dict>
                    <key>kind</key>
                    <string>software-package</string>
                    <key>url</key>
                    <string>${BASE_URL}/${IPA_NAME}</string>
                </dict>
                <dict>
                    <key>kind</key>
                    <string>display-image</string>
                    <key>url</key>
                    <string>${BASE_URL}/icon-57.png</string>
                </dict>
                <dict>
                    <key>kind</key>
                    <string>full-size-image</string>
                    <key>url</key>
                    <string>${BASE_URL}/icon-512.png</string>
                </dict>
            </array>
            <key>metadata</key>
            <dict>
                <key>bundle-identifier</key>
                <string>${BUNDLE_ID}</string>
                <key>bundle-version</key>
                <string>${SHORT_VER}</string>
                <key>kind</key>
                <string>software</string>
                <key>platform-identifier</key>
                <string>com.apple.platform.iphoneos</string>
                <key>title</key>
                <string>轻舟</string>
            </dict>
        </dict>
    </array>
</dict>
</plist>
EOF

cp -f "${MANIFEST_VER}" "${MANIFEST_LATEST}"
plutil -lint "${MANIFEST_VER}" >/dev/null
plutil -lint "${MANIFEST_LATEST}" >/dev/null

python3 - "${OUT_DIR}/index.html" "${BASE_URL}/${MANIFEST_NAME}" "${BASE_URL}/${IPA_NAME}" \
  "${SHORT_VER}" "${BUILD_VER}" "${IPA_MB}" "${IPA_SHA_SHORT}" "${BUILD_TIME}" <<'PY'
import html
import sys
import urllib.parse

out_path, manifest_url, ipa_url, short_ver, build_ver, ipa_mb, sha_short, build_time = sys.argv[1:9]
itms_href = "itms-services://?action=download-manifest&url=" + urllib.parse.quote(manifest_url, safe="")

page = f"""<!doctype html>
<html lang="zh-Hans">
<head>
  <meta charset="utf-8" />
  <meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover" />
  <title>轻舟 iOS 无线安装</title>
  <style>
    :root {{
      --bg: #F3F7FA;
      --bg-glow: rgba(10, 126, 164, 0.10);
      --card: rgba(255, 255, 255, 0.80);
      --border: rgba(15, 39, 60, 0.10);
      --text: #0D1F2D;
      --muted: #4A6478;
      --accent: #0A7EA4;
      --accent-hover: #086888;
      --pill-bg: rgba(10, 126, 164, 0.10);
      --shadow: 0 18px 48px rgba(13, 31, 45, 0.08);
    }}
    @media (prefers-color-scheme: dark) {{
      :root {{
        --bg: #08131F;
        --bg-glow: rgba(56, 189, 248, 0.14);
        --card: rgba(15, 29, 44, 0.78);
        --border: rgba(148, 197, 226, 0.16);
        --text: #EEF6FB;
        --muted: #9AB4C8;
        --accent: #38BDF8;
        --accent-hover: #22A7E0;
        --pill-bg: rgba(56, 189, 248, 0.14);
        --shadow: 0 22px 54px rgba(0, 0, 0, 0.42);
      }}
    }}
    * {{ box-sizing: border-box; }}
    body {{
      margin: 0;
      min-height: 100dvh;
      font-family: -apple-system, BlinkMacSystemFont, "PingFang SC", "Helvetica Neue", sans-serif;
      color: var(--text);
      background:
        radial-gradient(circle at 20% 0%, var(--bg-glow), transparent 55%),
        var(--bg);
      padding: max(20px, env(safe-area-inset-top)) 16px max(28px, env(safe-area-inset-bottom));
      display: flex;
      justify-content: center;
      align-items: center;
      line-height: 1.55;
    }}
    .card {{
      width: 100%;
      max-width: 440px;
      background: var(--card);
      border: 1px solid var(--border);
      border-radius: 24px;
      padding: 24px 20px;
      backdrop-filter: blur(20px);
      -webkit-backdrop-filter: blur(20px);
      box-shadow: var(--shadow);
    }}
    .hero {{
      display: flex;
      align-items: center;
      gap: 16px;
      margin-bottom: 18px;
    }}
    .icon {{
      width: 68px;
      height: 68px;
      border-radius: 16px;
      border: 1px solid var(--border);
      flex-shrink: 0;
    }}
    h1 {{
      margin: 0 0 6px;
      font-size: 21px;
      font-weight: 700;
      letter-spacing: -0.01em;
    }}
    .pill {{
      display: inline-block;
      padding: 3px 10px;
      border-radius: 999px;
      background: var(--pill-bg);
      color: var(--accent);
      font-size: 13px;
      font-weight: 600;
    }}
    .meta {{
      display: grid;
      grid-template-columns: repeat(2, minmax(0, 1fr));
      gap: 8px 12px;
      padding: 12px 14px;
      border-radius: 14px;
      border: 1px solid var(--border);
      margin-bottom: 18px;
      font-size: 13px;
      color: var(--muted);
    }}
    .meta strong {{
      display: block;
      color: var(--text);
      font-weight: 600;
      margin-top: 2px;
      font-variant-numeric: tabular-nums;
    }}
    .cta {{
      display: flex;
      align-items: center;
      justify-content: center;
      width: 100%;
      min-height: 52px;
      padding: 14px 18px;
      border-radius: 14px;
      background: var(--accent);
      color: #FFFFFF;
      text-decoration: none;
      font-size: 16px;
      font-weight: 700;
      transition: background 0.16s ease, transform 0.12s ease;
    }}
    @media (prefers-color-scheme: dark) {{
      .cta {{ color: #04131E; }}
    }}
    .cta:active {{
      background: var(--accent-hover);
      transform: scale(0.99);
    }}
    @media (prefers-reduced-motion: reduce) {{
      .cta {{ transition: none; }}
      .cta:active {{ transform: none; }}
    }}
    .secondary {{
      display: flex;
      align-items: center;
      justify-content: center;
      width: 100%;
      min-height: 44px;
      margin-top: 10px;
      color: var(--accent);
      text-decoration: none;
      font-size: 14px;
      font-weight: 600;
    }}
    .steps {{
      margin: 18px 0 0;
      padding: 14px 16px 14px 32px;
      border-radius: 14px;
      border: 1px solid var(--border);
      font-size: 13.5px;
      color: var(--muted);
    }}
    .steps li {{ margin-bottom: 8px; }}
    .steps li:last-child {{ margin-bottom: 0; }}
    .steps strong {{ color: var(--text); }}
  </style>
</head>
<body>
  <main class="card">
    <section class="hero">
      <img class="icon" src="icon-512.png" alt="轻舟图标" />
      <div>
        <h1>轻舟 iOS</h1>
        <span class="pill">v{html.escape(short_ver)} (Build {html.escape(build_ver)})</span>
      </div>
    </section>

    <section class="meta" aria-label="安装包信息">
      <div>包体积<strong>{html.escape(ipa_mb)}</strong></div>
      <div>校验摘要<strong>{html.escape(sha_short)}</strong></div>
      <div>构建时间<strong>{html.escape(build_time)}</strong></div>
      <div>签名方式<strong>Apple Development</strong></div>
    </section>

    <a class="cta" href="{html.escape(itms_href, quote=True)}">一键无线安装到 iPhone</a>
    <a class="secondary" href="{html.escape(ipa_url, quote=True)}">直接下载 IPA 文件</a>

    <ol class="steps">
      <li>iPhone 开启 <strong>Tailscale</strong>（会自动断开旧版轻舟 VPN，正好避免替换隧道扩展冲突），并用系统 <strong>Safari</strong> 打开本页。</li>
      <li>点击上方「一键无线安装到 iPhone」，在系统弹窗点「安装」，回到主屏幕等待图标更新完成。</li>
      <li>如首次安装开发签名包提示需要开启开发者模式，请前往「设置 → 隐私与安全性 → 开发者模式」打开；安装完成后在轻舟内重新开启 VPN（会自动接管并断开 Tailscale）。</li>
    </ol>
  </main>
</body>
</html>
"""

with open(out_path, "w", encoding="utf-8") as fh:
    fh.write(page)
PY

rm -rf "${BUILD_DIR}" "${BUILD_LOG}" "${STAGE_DIR}"

# 仅保留最近 3 个历史版本 IPA 与 manifest，避免 ~/.local-preview/builds 无限膨胀
prune_old_artifacts() {
  pattern="$1"
  keep_count=3
  idx=0
  for file_path in $(ls -1t "${OUT_DIR}"/${pattern} 2>/dev/null || true); do
    [ -f "${file_path}" ] || continue
    idx=$((idx + 1))
    if [ "${idx}" -gt "${keep_count}" ]; then
      rm -f "${file_path}"
    fi
  done
}
prune_old_artifacts "Qingzhou-iOS-*.ipa"
prune_old_artifacts "manifest-*.plist"

if [ -x "${HOME}/.local/bin/devgate" ]; then
  "${HOME}/.local/bin/devgate" sync-herdr >/dev/null 2>&1 || true
fi
log "    OK：${OUT_DIR}/index.html 与 ${MANIFEST_VER}"

# ---------- 5. HTTPS 可达性自检 ----------
log "--- 5/5 HTTPS 可达性自检"
LOCAL_MANIFEST_URL="http://127.0.0.1:18080/_builds/qingzhou-ios/${MANIFEST_NAME}"
REMOTE_PAGE_URL="${BASE_URL}/"

LOCAL_M_CODE="$(curl_direct -sS -m 5 -o /dev/null -w '%{http_code}' "${LOCAL_MANIFEST_URL}" 2>/dev/null || echo "000")"
REMOTE_P_CODE="$(curl_direct -sS -m 8 -o /dev/null -w '%{http_code}' "${REMOTE_PAGE_URL}" 2>/dev/null || echo "000")"
log "    本地 manifest：${LOCAL_MANIFEST_URL} → HTTP ${LOCAL_M_CODE}"
log "    Tailscale 安装页：${REMOTE_PAGE_URL} → HTTP ${REMOTE_P_CODE}"

if [ "${LOCAL_M_CODE}" != "200" ] || [ "${REMOTE_P_CODE}" != "200" ]; then
  log "❌ 网关可达性自检未通过，请确认 devgate 与 Tailscale 正在运行"
  exit 1
fi

log "===== 发布完成 ====="
log "请在 iPhone（已开 Tailscale）用 Safari 打开："
log "    ${REMOTE_PAGE_URL}"
