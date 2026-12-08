#!/bin/sh
# 轻舟 macOS 正式发行版签名验收、公证装订与 DMG/ZIP 打包脚本
# POSIX /bin/sh 严格兼容（所有变量使用 ${VAR} 边界写法，满足 sh -n 与 Tools/check-scripts.sh）
set -eu

APP_PATH=""
OUT_DIR=""
VERSION=""
TEAM_ID=""
REQUIRE_DEV_ID=0
DO_NOTARIZE=0

usage() {
  cat <<'EOF'
Usage: sh scripts/package-macos-release.sh \
  --app <path/to/Qingzhou.app> \
  --out-dir <dist_dir> \
  --version <vX.Y.Z> \
  [--team-id <TEAM_ID>] \
  [--require-developer-id] \
  [--notarize]
EOF
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --app) APP_PATH="$2"; shift 2 ;;
    --out-dir) OUT_DIR="$2"; shift 2 ;;
    --version) VERSION="$2"; shift 2 ;;
    --team-id) TEAM_ID="$2"; shift 2 ;;
    --require-developer-id) REQUIRE_DEV_ID=1; shift 1 ;;
    --notarize) DO_NOTARIZE=1; shift 1 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "Unknown argument: ${1}" >&2; usage; exit 2 ;;
  esac
done

if [ -z "${APP_PATH}" ] || [ -z "${OUT_DIR}" ] || [ -z "${VERSION}" ]; then
  echo "Missing required arguments (--app, --out-dir, --version)." >&2
  usage
  exit 2
fi

if [ ! -d "${APP_PATH}" ]; then
  echo "App bundle not found: ${APP_PATH}" >&2
  exit 1
fi

mkdir -p "${OUT_DIR}"

echo "==> 1/5 Verifying code signature on ${APP_PATH}"
codesign --verify --deep --strict --verbose=2 "${APP_PATH}"
SIGN_INFO="$(codesign -dv --verbose=4 "${APP_PATH}" 2>&1)"
printf '%s\n' "${SIGN_INFO}" | grep -E 'Identifier=|Authority=|TeamIdentifier=|Signature=' || true

if printf '%s\n' "${SIGN_INFO}" | grep -q 'Signature=adhoc'; then
  echo "ERROR: Refusing ad-hoc signed bundle." >&2
  exit 1
fi

if [ -n "${TEAM_ID}" ]; then
  if ! printf '%s\n' "${SIGN_INFO}" | grep -q "TeamIdentifier=${TEAM_ID}"; then
    echo "ERROR: Expected TeamIdentifier=${TEAM_ID}" >&2
    exit 1
  fi
fi

if [ "${REQUIRE_DEV_ID}" -eq 1 ]; then
  if ! printf '%s\n' "${SIGN_INFO}" | grep -q 'Authority=Developer ID Application:'; then
    echo "ERROR: Expected Developer ID Application signing authority." >&2
    exit 1
  fi
fi

echo "==> 2/5 Verifying NetworkExtension & App Group entitlements"
check_ent() {
  TARGET_BIN="$1"
  NEED_TOKEN="$2"
  if [ ! -e "${TARGET_BIN}" ]; then
    echo "ERROR: Expected bundle target missing: ${TARGET_BIN}" >&2
    exit 1
  fi
  ENT_DUMP="$(codesign -d --entitlements - "${TARGET_BIN}" 2>&1 || true)"
  if ! printf '%s\n' "${ENT_DUMP}" | grep -q "${NEED_TOKEN}"; then
    echo "ERROR: Missing entitlement '${NEED_TOKEN}' in ${TARGET_BIN}" >&2
    exit 1
  fi
}

check_ent "${APP_PATH}" "packet-tunnel-provider"
check_ent "${APP_PATH}" "group.com.sbraveyoung.qingzhou"
check_ent "${APP_PATH}/Contents/PlugIns/Qingzhou-Tunnel-macOS.appex" "packet-tunnel-provider"
check_ent "${APP_PATH}/Contents/PlugIns/Qingzhou-Tunnel-macOS.appex" "group.com.sbraveyoung.qingzhou"
check_ent "${APP_PATH}/Contents/PlugIns/Qingzhou-Widget-macOS.appex" "group.com.sbraveyoung.qingzhou"

ZIP_VER="${OUT_DIR}/Qingzhou-macOS-${VERSION}.zip"
ZIP_CANON="${OUT_DIR}/Qingzhou-macOS.zip"
DMG_VER="${OUT_DIR}/Qingzhou-macOS-${VERSION}.dmg"
DMG_CANON="${OUT_DIR}/Qingzhou-macOS.dmg"

echo "==> 3/5 Archiving ZIP (${ZIP_VER})"
rm -f "${ZIP_VER}" "${ZIP_CANON}" "${DMG_VER}" "${DMG_CANON}"
ditto -c -k --sequesterRsrc --keepParent "${APP_PATH}" "${ZIP_VER}"

if [ "${DO_NOTARIZE}" -eq 1 ]; then
  if [ -z "${ASC_KEY_PATH:-}" ] || [ -z "${ASC_KEY_ID:-}" ] || [ -z "${ASC_ISSUER_ID:-}" ]; then
    echo "ERROR: --notarize requires ASC_KEY_PATH, ASC_KEY_ID, and ASC_ISSUER_ID env vars." >&2
    exit 1
  fi
  echo "==> Submitting app ZIP for Apple Notarization"
  xcrun notarytool submit "${ZIP_VER}" \
    --key "${ASC_KEY_PATH}" \
    --key-id "${ASC_KEY_ID}" \
    --issuer "${ASC_ISSUER_ID}" \
    --wait
  xcrun stapler staple "${APP_PATH}"
  xcrun stapler validate "${APP_PATH}"
  rm -f "${ZIP_VER}"
  ditto -c -k --sequesterRsrc --keepParent "${APP_PATH}" "${ZIP_VER}"
fi

cp "${ZIP_VER}" "${ZIP_CANON}"

echo "==> 4/5 Building macOS DMG (${DMG_VER})"
STAGE_DIR="$(mktemp -d /tmp/qingzhou-dmg-stage.XXXXXX)"
trap 'rm -rf "${STAGE_DIR}"' EXIT INT TERM
cp -R "${APP_PATH}" "${STAGE_DIR}/Qingzhou.app"
ln -s /Applications "${STAGE_DIR}/Applications"
hdiutil create \
  -volname "轻舟 Qingzhou" \
  -srcfolder "${STAGE_DIR}" \
  -ov \
  -format UDZO \
  "${DMG_VER}"

if [ "${DO_NOTARIZE}" -eq 1 ]; then
  echo "==> Submitting DMG for Apple Notarization & Stapling"
  xcrun notarytool submit "${DMG_VER}" \
    --key "${ASC_KEY_PATH}" \
    --key-id "${ASC_KEY_ID}" \
    --issuer "${ASC_ISSUER_ID}" \
    --wait
  xcrun stapler staple "${DMG_VER}"
  xcrun stapler validate "${DMG_VER}"
fi

cp "${DMG_VER}" "${DMG_CANON}"

echo "==> 5/5 Generating SHA256SUMS.txt"
(
  cd "${OUT_DIR}"
  rm -f SHA256SUMS.txt
  for art in *.dmg *.zip *.ipa; do
    [ -f "${art}" ] || continue
    shasum -a 256 "${art}" >> SHA256SUMS.txt
  done
)
cat "${OUT_DIR}/SHA256SUMS.txt"
echo "✅ macOS release packaging completed in ${OUT_DIR}"
