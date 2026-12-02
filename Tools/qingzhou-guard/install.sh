#!/bin/sh
# 安装断网开关的组件（**不启用拦截**）。
#
# 用法： sudo sh install.sh
#
# 这一步只做「装上去」：
#   * root 中继二进制 + 认证文件（转发与控制凭据分离，随机生成，仅 root 可读）
#   * LaunchDaemon com.sbraveyoung.qingzhou.guard（开机自启 + 崩溃自拉）
#   * pf 规则文件（放在目录里，**不加载**）
#
# 之所以不顺手启用：本方案的拦截规则一旦生效，uid 501 的所有出站都会被拒。
# 只有把代理的出站（exit / hop / direct）都串到中继上，网络才不中断。
# 串好、验证过之后再跑 enable.sh —— 顺序错了就是整机断网。

set -u
BASE="/Library/Application Support/qingzhou-guard"
PLIST="/Library/LaunchDaemons/com.sbraveyoung.qingzhou.guard.plist"
HERE="$(cd "$(dirname "$0")" && pwd)"
PORT="${QINGZHOU_GUARD_PORT:-10808}"
CONTROL_PORT="${QINGZHOU_GUARD_CONTROL_PORT:-10809}"

if [ "$(id -u)" -ne 0 ]; then
  echo "需要 root：sudo sh \"$0\"" >&2
  exit 1
fi

echo "==> 目录 $BASE"
install -d -m 755 -o root -g wheel "$BASE"

echo "==> 中继二进制"
if [ -x "$HERE/build/qingzhou-relay" ]; then
  install -m 755 -o root -g wheel "$HERE/build/qingzhou-relay" "$BASE/qingzhou-relay"
elif [ -x "$BASE/qingzhou-relay" ]; then
  echo "    复用已安装的二进制"
else
  echo "    找不到 build/qingzhou-relay，先跑一次 build-relay.sh（不需要 sudo）" >&2
  exit 1
fi

echo "==> pf 规则与运行脚本"
install -m 644 -o root -g wheel "$HERE/pf/qingzhou-guard.conf" "$BASE/qingzhou-guard.conf"
install -m 755 -o root -g wheel "$HERE/guard-run.sh" "$BASE/guard-run.sh"
install -m 755 -o root -g wheel "$HERE/off.sh" "$BASE/off.sh"
install -m 755 -o root -g wheel "$HERE/enable.sh" "$BASE/enable.sh"
install -m 755 -o root -g wheel "$HERE/uninstall.sh" "$BASE/uninstall.sh"
install -m 755 -o root -g wheel "$HERE/diagnose.sh" "$BASE/diagnose.sh"
printf '%s' "$PORT" > "$BASE/port"
chmod 644 "$BASE/port"
printf '%s' "$CONTROL_PORT" > "$BASE/control-port"
chmod 644 "$BASE/control-port"

echo "==> 中继认证（转发与控制凭据分离，仅 root 可读）"
OLD_UMASK="$(umask)"
umask 077
FU=""
FP=""
CU=""
CP=""
NEED_WRITE_AUTH=0

if [ -f "$BASE/relay-auth" ]; then
  FU="$(grep -E '^forward:' "$BASE/relay-auth" | head -1 | cut -d: -f2)"
  FP="$(grep -E '^forward:' "$BASE/relay-auth" | head -1 | cut -d: -f3-)"
  CU="$(grep -E '^control:' "$BASE/relay-auth" | head -1 | cut -d: -f2)"
  CP="$(grep -E '^control:' "$BASE/relay-auth" | head -1 | cut -d: -f3-)"
  if [ -z "$FU" ] || [ -z "$FP" ]; then
    # 安全迁移旧版单行 <user>:<pass> 凭据为转发凭据
    LEGACY_LINE="$(grep -v '^[[:space:]]*#' "$BASE/relay-auth" | grep -v -E '^(forward|control):' | grep ':' | head -1 || true)"
    if [ -n "$LEGACY_LINE" ]; then
      FU="$(printf '%s' "$LEGACY_LINE" | cut -d: -f1)"
      FP="$(printf '%s' "$LEGACY_LINE" | cut -d: -f2-)"
    fi
    [ -z "$FU" ] && FU="$(openssl rand -hex 8)"
    [ -z "$FP" ] && FP="$(openssl rand -hex 16)"
    NEED_WRITE_AUTH=1
  fi
  if [ -z "$CU" ] || [ -z "$CP" ] || { [ "$CU" = "$FU" ] && [ "$CP" = "$FP" ]; }; then
    CU="$(openssl rand -hex 8)"
    CP="$(openssl rand -hex 16)"
    while [ "$CU" = "$FU" ] && [ "$CP" = "$FP" ]; do
      CU="$(openssl rand -hex 8)"
      CP="$(openssl rand -hex 16)"
    done
    NEED_WRITE_AUTH=1
  fi
  if [ "$NEED_WRITE_AUTH" -eq 0 ]; then
    echo "    已存在分离凭据，保留原凭据"
  else
    echo "    已迁移并补全分离凭据：$BASE/relay-auth"
  fi
else
  FU="$(openssl rand -hex 8)"
  FP="$(openssl rand -hex 16)"
  CU="$(openssl rand -hex 8)"
  CP="$(openssl rand -hex 16)"
  while [ "$CU" = "$FU" ] && [ "$CP" = "$FP" ]; do
    CU="$(openssl rand -hex 8)"
    CP="$(openssl rand -hex 16)"
  done
  NEED_WRITE_AUTH=1
  echo "    已生成分离凭据：$BASE/relay-auth"
fi

if [ "$NEED_WRITE_AUTH" -eq 1 ]; then
  {
    printf '# 中继凭据（仅 root 可读）：转发（SOCKS5）与控制（10809）凭据严格分离。\n'
    printf 'forward:%s:%s\n' "$FU" "$FP"
    printf 'control:%s:%s\n' "$CU" "$CP"
  } > "$BASE/relay-auth"
  chmod 600 "$BASE/relay-auth"
  chown root:wheel "$BASE/relay-auth"
fi

# App 需要读取转发与控制凭据（分别用于 xray relay 出站与控制端口 AUTH）；
# root 的 relay-auth 是 600，App 读不到，所以另写一份到该用户的 App Group 容器（属主=用户，600）。
echo "==> 把凭据同步给 App（App Group）"
TARGET_USER="${SUDO_USER:-$(stat -f %Su /dev/console)}"
# ⚠️ 不能用 `eval echo ~$TARGET_USER`：短用户名（sbrave）≠ home 目录名（sbraveyoung）
TARGET_HOME="$(dscl . -read "/Users/${TARGET_USER}" NFSHomeDirectory 2>/dev/null | awk '{print $2}')"
if [ -z "$TARGET_HOME" ]; then
  TARGET_HOME="/Users/${TARGET_USER}"
fi
GROUP_DIR="$TARGET_HOME/Library/Group Containers/group.com.sbraveyoung.qingzhou"
if [ -d "$GROUP_DIR" ]; then
  if printf '%s\0%s\0%s\0%s\0%s\0%s' "$PORT" "$FU" "$FP" "$CONTROL_PORT" "$CU" "$CP" | python3 - "$GROUP_DIR/guard-relay.json" "$TARGET_USER" <<'PY'
import json, os, pwd, secrets, sys

out_path, target_user = sys.argv[1], sys.argv[2]
fields = sys.stdin.buffer.read().split(b"\0")
if len(fields) != 6:
    sys.exit(1)
port, fu, fp, cport, cu, cp = (b.decode("utf-8") for b in fields)
payload = {
    "host": "127.0.0.1",
    "port": int(port),
    "username": fu,
    "password": fp,
    "controlPort": int(cport),
    "controlUsername": cu,
    "controlPassword": cp,
}
raw = json.dumps(payload, separators=(",", ":")).encode("utf-8")
parent = os.path.dirname(out_path)
tmp_path = os.path.join(parent, f".guard-relay.{os.getpid()}.{secrets.token_hex(6)}.tmp")
fd = os.open(tmp_path, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600)
try:
    with os.fdopen(fd, "wb") as f:
        f.write(raw)
        f.flush()
        os.fsync(f.fileno())
    try:
        pw = pwd.getpwnam(target_user)
        os.chown(tmp_path, pw.pw_uid, -1)
    except KeyError:
        pass
    os.chmod(tmp_path, 0o600)
    os.replace(tmp_path, out_path)
except Exception:
    try:
        os.unlink(tmp_path)
    except OSError:
        pass
    raise
PY
  then
    chown "$TARGET_USER" "$GROUP_DIR/guard-relay.json" 2>/dev/null || true
    chmod 600 "$GROUP_DIR/guard-relay.json" 2>/dev/null || true
    echo "    已写入 ${GROUP_DIR}/guard-relay.json（属主 ${TARGET_USER}）"
  else
    echo "    ⚠️ 写入 guard-relay.json 失败" >&2
    umask "$OLD_UMASK"
    exit 1
  fi
else
  echo "    ⚠️ 未找到 App Group 容器（先运行一次轻舟 App 再重跑本脚本），否则 App 读不到凭据"
fi
umask "$OLD_UMASK"

echo "==> LaunchDaemon"
cat > "$PLIST" <<PLISTEOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>com.sbraveyoung.qingzhou.guard</string>
    <key>ProgramArguments</key>
    <array>
        <string>$BASE/guard-run.sh</string>
    </array>
    <key>RunAtLoad</key>
    <true/>
    <key>KeepAlive</key>
    <true/>
    <key>ThrottleInterval</key>
    <integer>10</integer>
    <key>StandardOutPath</key>
    <string>/var/log/qingzhou-guard.log</string>
    <key>StandardErrorPath</key>
    <string>/var/log/qingzhou-guard.log</string>
</dict>
</plist>
PLISTEOF
chmod 644 "$PLIST"
chown root:wheel "$PLIST"

echo "==> 加载（仅启动中继，不加载 pf 规则）"
# bootout 是异步的：紧接着 bootstrap 会撞上"正在注销"而失败。
# 必须等服务真的从 launchd 消失，再引导，且失败重试 —— 重复安装时尤其容易踩。
launchctl bootout system "$PLIST" 2>/dev/null || true
for i in 1 2 3 4 5; do
  launchctl print system/com.sbraveyoung.qingzhou.guard >/dev/null 2>&1 || break
  sleep 1
done

LOADED=0
for i in 1 2 3; do
  if launchctl bootstrap system "$PLIST" 2>/dev/null; then LOADED=1; break; fi
  launchctl load -w "$PLIST" 2>/dev/null && { LOADED=1; break; }
  sleep 2
done

sleep 2
if launchctl print system/com.sbraveyoung.qingzhou.guard >/dev/null 2>&1; then
  echo "    服务已加载"
  LOADED=1
else
  echo "    ⚠️ 服务未加载，检查 /var/log/qingzhou-guard.log" >&2
  echo "    手动补一次：sudo launchctl bootstrap system \"$PLIST\"" >&2
fi
[ "$LOADED" -eq 1 ] || exit 1

echo
echo "中继监听：127.0.0.1:${PORT}（控制端口：${CONTROL_PORT}，凭据见 ${BASE}/relay-auth）"
echo "本地自测："
echo "  U=\$(grep '^forward:' \"$BASE/relay-auth\" | cut -d: -f2); P=\$(grep '^forward:' \"$BASE/relay-auth\" | cut -d: -f3-)"
echo "  curl -sS -o /dev/null -w '%{http_code}\\n' --proxy \"socks5h://\$U:\$P@127.0.0.1:$PORT\" https://example.com/"
echo
echo "下一步（顺序不能颠倒）："
echo "  1. 在轻舟里把 exit / hop / direct 三个出站都串到这个中继（见 Tools/qingzhou-guard/README.md）"
echo "  2. 确认代理仍能正常上网"
echo "  3. 再跑： sudo sh \"$BASE/enable.sh\""
echo
echo "⚠️ 现在还没拦任何流量，机器网络与之前完全一样。"
