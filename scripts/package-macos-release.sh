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

normalize_version() {
  ver="$1"
  ver="${ver#v}"
  ver="${ver%%-*}"
  case "${ver}" in
    *.*.*) printf '%s' "${ver}" ;;
    *.*) printf '%s.0' "${ver}" ;;
    *) printf '%s.0.0' "${ver}" ;;
  esac
}

verify_component_signature() {
  TARGET_BIN="$1"
  codesign --verify --strict --verbose=2 "${TARGET_BIN}"
  COMP_INFO="$(codesign -dv --verbose=4 "${TARGET_BIN}" 2>&1)"
  printf '%s\n' "${COMP_INFO}" | grep -E 'Identifier=|Authority=|TeamIdentifier=|Signature=|Timestamp=|flags=' || true

  if printf '%s\n' "${COMP_INFO}" | grep -q 'Signature=adhoc'; then
    echo "ERROR: Refusing ad-hoc signed component: ${TARGET_BIN}" >&2
    exit 1
  fi
  if [ -n "${TEAM_ID}" ]; then
    if ! printf '%s\n' "${COMP_INFO}" | grep -q "TeamIdentifier=${TEAM_ID}"; then
      echo "ERROR: Expected TeamIdentifier=${TEAM_ID} on ${TARGET_BIN}" >&2
      exit 1
    fi
  fi
  if [ "${REQUIRE_DEV_ID}" -eq 1 ]; then
    if ! printf '%s\n' "${COMP_INFO}" | grep -q 'Authority=Developer ID Application:'; then
      echo "ERROR: Expected Developer ID Application signing authority on ${TARGET_BIN}" >&2
      exit 1
    fi
    if ! printf '%s\n' "${COMP_INFO}" | grep -Eq 'flags=.*runtime'; then
      echo "ERROR: Missing Hardened Runtime flag on ${TARGET_BIN}" >&2
      exit 1
    fi
    if ! printf '%s\n' "${COMP_INFO}" | grep -q 'Timestamp='; then
      echo "ERROR: Missing secure signing Timestamp on ${TARGET_BIN}" >&2
      exit 1
    fi
  fi
}

submit_notary() {
  ARTIFACT_PATH="$1"
  NOTARY_JSON="$(mktemp /tmp/qingzhou-notary.XXXXXX.json)"
  NOTARY_RC=0
  xcrun notarytool submit "${ARTIFACT_PATH}" \
    --key "${ASC_KEY_PATH}" \
    --key-id "${ASC_KEY_ID}" \
    --issuer "${ASC_ISSUER_ID}" \
    --wait \
    --output-format json > "${NOTARY_JSON}" || NOTARY_RC=$?

  SUBMISSION_ID="$(python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print(d.get("id",""))' "${NOTARY_JSON}" 2>/dev/null || true)"
  SUBMISSION_STATUS="$(python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print(d.get("status",""))' "${NOTARY_JSON}" 2>/dev/null || true)"
  cat "${NOTARY_JSON}"
  rm -f "${NOTARY_JSON}"

  if [ "${NOTARY_RC}" -ne 0 ] || [ "${SUBMISSION_STATUS}" != "Accepted" ]; then
    echo "ERROR: Apple Notarization failed (rc=${NOTARY_RC}, status=${SUBMISSION_STATUS}, id=${SUBMISSION_ID})." >&2
    if [ -n "${SUBMISSION_ID}" ]; then
      echo "==> Fetching notarytool log for ${SUBMISSION_ID}" >&2
      xcrun notarytool log "${SUBMISSION_ID}" \
        --key "${ASC_KEY_PATH}" \
        --key-id "${ASC_KEY_ID}" \
        --issuer "${ASC_ISSUER_ID}" >&2 || true
    fi
    exit 1
  fi
}

echo "==> 1/5 Verifying bundle versions and per-component code signatures"
EXPECTED_NORM_VER="$(normalize_version "${VERSION}")"
APP_SHORT_VER="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "${APP_PATH}/Contents/Info.plist")"
APP_BUILD_VER="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "${APP_PATH}/Contents/Info.plist")"
APP_NORM_VER="$(normalize_version "${APP_SHORT_VER}")"
if [ "${APP_NORM_VER}" != "${EXPECTED_NORM_VER}" ]; then
  echo "ERROR: ${APP_PATH} CFBundleShortVersionString '${APP_SHORT_VER}' (normalized ${APP_NORM_VER}) != --version '${VERSION}' (normalized ${EXPECTED_NORM_VER})." >&2
  exit 1
fi
if [ -z "${APP_BUILD_VER}" ]; then
  echo "ERROR: Missing CFBundleVersion in ${APP_PATH}/Contents/Info.plist." >&2
  exit 1
fi

for appex in "${APP_PATH}/Contents/PlugIns"/*.appex; do
  [ -d "${appex}" ] || continue
  EXT_SHORT_VER="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "${appex}/Contents/Info.plist")"
  EXT_BUILD_VER="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "${appex}/Contents/Info.plist")"
  if [ "$(normalize_version "${EXT_SHORT_VER}")" != "${EXPECTED_NORM_VER}" ] || [ "${EXT_BUILD_VER}" != "${APP_BUILD_VER}" ]; then
    echo "ERROR: Extension version mismatch in ${appex}: ${EXT_SHORT_VER} (${EXT_BUILD_VER}) vs app ${APP_SHORT_VER} (${APP_BUILD_VER})." >&2
    exit 1
  fi
  verify_component_signature "${appex}"
done

verify_component_signature "${APP_PATH}"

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
  submit_notary "${ZIP_VER}"
  xcrun stapler staple "${APP_PATH}"
  xcrun stapler validate "${APP_PATH}"
  spctl -a -t exec -vv "${APP_PATH}"
  rm -f "${ZIP_VER}"
  ditto -c -k --sequesterRsrc --keepParent "${APP_PATH}" "${ZIP_VER}"
fi

cp "${ZIP_VER}" "${ZIP_CANON}"

echo "==> 4/5 Building macOS DMG (${DMG_VER})"
STAGE_DIR="$(mktemp -d /tmp/qingzhou-dmg-stage.XXXXXX)"
trap 'rm -rf "${STAGE_DIR}"' EXIT INT TERM
ditto "${APP_PATH}" "${STAGE_DIR}/Qingzhou.app"
ln -s /Applications "${STAGE_DIR}/Applications"
hdiutil create \
  -volname "轻舟 Qingzhou" \
  -srcfolder "${STAGE_DIR}" \
  -ov \
  -format UDZO \
  "${DMG_VER}"

if [ "${DO_NOTARIZE}" -eq 1 ]; then
  echo "==> Submitting DMG for Apple Notarization & Stapling"
  submit_notary "${DMG_VER}"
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
