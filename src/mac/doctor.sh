#!/usr/bin/env bash
# doctor.sh - read-only diagnostics for ChatGPT Wallpaper Skin on macOS.
#
#   ./doctor.sh [--root <install-dir>]

set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SKIN_ROOT="$SCRIPT_DIR"

while [ $# -gt 0 ]; do
  case "$1" in
    --root|-Root)
      SKIN_ROOT="$2"
      shift
      ;;
    -h|--help)
      echo "Usage: $0 [--root <install-dir>]"
      exit 0
      ;;
  esac
  shift
done

# shellcheck source=lib.sh
source "$SCRIPT_DIR/lib.sh"

BAD=0
ok()   { printf '  \033[32m[ok]\033[0m %s\n' "$1"; }
bad()  { printf '  \033[31m[!!]\033[0m %s\n' "$1"; BAD=$((BAD + 1)); }
note() { printf '  \033[90m[--]\033[0m %s\n' "$1"; }
head() { printf '\n\033[36m%s\033[0m\n' "$1"; }

echo "ChatGPT Wallpaper Skin (macOS) - doctor  ($(skin_now))"
echo "install dir: $SKIN_ROOT"

# ---------------------------------------------------------------- 1. config
head "1. config"
if [ -f "$SKIN_CONFIG_PATH" ] && skin_load_config 2>/dev/null; then
  ver="$(skin_config_get version "?")"
  ok "config.json parses (version $ver)"
else
  bad "config.json missing or unreadable in $SKIN_ROOT"
  SKIN_VIDEO_PATH=""
  SKIN_NODE_BIN=""
  SKIN_APP_PATH="/Applications/ChatGPT.app"
  SKIN_APP_EXEC="$SKIN_APP_PATH/Contents/MacOS/ChatGPT"
  SKIN_MEDIA_PORT="8756"
  SKIN_CDP_PORT="9333"
fi

if [ -n "$SKIN_VIDEO_PATH" ] && [ -f "$SKIN_VIDEO_PATH" ]; then
  size_bytes="$(stat -f%z "$SKIN_VIDEO_PATH" 2>/dev/null || echo 0)"
  size_mb="$(awk -v b="$size_bytes" 'BEGIN { printf "%.1f", b / 1048576 }')"
  ok "wallpaper exists: $SKIN_VIDEO_PATH (${size_mb} MB)"
else
  bad "wallpaper missing: ${SKIN_VIDEO_PATH:-<empty>}"
fi

if [ -n "$SKIN_NODE_BIN" ]; then
  nver="$("$SKIN_NODE_BIN" -v 2>/dev/null || echo unknown)"
  ok "node: $SKIN_NODE_BIN ($nver)"
else
  bad "Node.js >= 22 not found (required for built-in WebSocket)"
fi

if [ -d "$SKIN_APP_PATH" ] && [ -x "$SKIN_APP_EXEC" ]; then
  app_ver="$(plutil -extract CFBundleShortVersionString raw "$SKIN_APP_PATH/Contents/Info.plist" 2>/dev/null || echo unknown)"
  ok "app bundle: $SKIN_APP_PATH (version $app_ver)"
else
  bad "ChatGPT.app not found at $SKIN_APP_PATH"
fi

# ---------------------------------------------------------------- 2. processes and ports
head "2. processes and ports"
browser_line="$(skin_get_app_browser_proc "$SKIN_APP_EXEC" || true)"
if [ -z "$browser_line" ]; then
  note "the app is not running (nothing to attach to)"
elif [[ "$browser_line" == *"--remote-debugging-port"* ]]; then
  bpid="$(printf '%s' "$browser_line" | awk '{print $1}')"
  ok "app running with debug port (pid $bpid)"
else
  bpid="$(printf '%s' "$browser_line" | awk '{print $1}')"
  bad "app running WITHOUT debug port (pid $bpid) - watchdog should replace it within seconds"
fi

if skin_test_port "$SKIN_MEDIA_PORT"; then
  ok "media server listening on $SKIN_MEDIA_PORT"
else
  bad "media server not listening on $SKIN_MEDIA_PORT"
fi

if skin_test_url "http://127.0.0.1:${SKIN_MEDIA_PORT}/health"; then
  ok "media server answers /health"
else
  bad "media server does not answer /health"
fi

if skin_test_url "http://127.0.0.1:${SKIN_CDP_PORT}/json/version"; then
  ok "debug port $SKIN_CDP_PORT answers"
else
  bad "debug port $SKIN_CDP_PORT does not answer"
fi

agent_pids="$(skin_get_agent_pids || true)"
if [ -n "$agent_pids" ]; then
  ok "injector running (pid $(echo "$agent_pids" | tr '\n' ',' | sed 's/,$//'))"
else
  bad "injector (agent.cjs) is not running"
fi

wd_pids="$(skin_get_watchdog_pids 0 || true)"
if [ -n "$wd_pids" ]; then
  ok "watchdog running (pid $(echo "$wd_pids" | tr '\n' ',' | sed 's/,$//'))"
else
  bad "watchdog is not running"
fi

# ---------------------------------------------------------------- 3. autostart
head "3. autostart (launchd)"
if [ -f "$SKIN_LAUNCHD_PLIST" ]; then
  ok "LaunchAgent plist: $SKIN_LAUNCHD_PLIST"
  if launchctl print "gui/$(id -u)/$SKIN_LAUNCHD_LABEL" >/dev/null 2>&1; then
    ok "LaunchAgent loaded ($SKIN_LAUNCHD_LABEL)"
  else
    bad "LaunchAgent plist exists but is not loaded"
  fi
else
  bad "LaunchAgent plist missing ($SKIN_LAUNCHD_PLIST)"
fi

# ---------------------------------------------------------------- 4. logs
head "4. logs"
if [ -f "$SKIN_ROOT/last-error.txt" ]; then
  bad "last-error.txt exists - the last start failed:"
  sed 's/^/       /' "$SKIN_ROOT/last-error.txt"
else
  ok "no last-error.txt (the last start did not fail)"
fi

for name in watchdog.log agent.log media.log launchd.log; do
  if [ -f "$SKIN_ROOT/$name" ]; then
    last="$(tail -n 1 "$SKIN_ROOT/$name" 2>/dev/null || true)"
    note "$name: $last"
  else
    note "$name: missing"
  fi
done

# ---------------------------------------------------------------- verdict
echo ""
if [ "$BAD" -eq 0 ]; then
  printf '\033[32mVERDICT: everything looks healthy.\033[0m\n'
else
  printf '\033[31mVERDICT: %d problem(s) above.\033[0m\n' "$BAD"
  printf '\033[33m  Most fixes are one of:\n'
  printf '    "%s/start.sh"                 start whatever is missing\n' "$SKIN_ROOT"
  printf '    "%s/start.sh" --restart-app   also restart ChatGPT with the debug port\n' "$SKIN_ROOT"
  printf '    ./install.sh --video <path>   rewrite config.json with a valid video\033[0m\n'
fi
echo ""
exit "$([ "$BAD" -gt 0 ] && echo 1 || echo 0)"
