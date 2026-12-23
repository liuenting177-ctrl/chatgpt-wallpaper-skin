#!/usr/bin/env bash
# Shared helpers for the ChatGPT Wallpaper Skin macOS scripts.
# Source this file from scripts in the install directory:
#   source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

SKIN_ROOT="${SKIN_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)}"
SKIN_CONFIG_PATH="$SKIN_ROOT/config.json"
SKIN_LAUNCHD_LABEL="com.chatgpt-wallpaper-skin.watchdog"
SKIN_LAUNCHD_PLIST="$HOME/Library/LaunchAgents/${SKIN_LAUNCHD_LABEL}.plist"

skin_now() {
  date '+%Y-%m-%d %H:%M:%S'
}

skin_log() {
  local log_name="${1:-skin.log}"
  local msg="${2:-}"
  printf '%s %s\n' "$(skin_now)" "$msg" >> "$SKIN_ROOT/$log_name" 2>/dev/null || true
}

skin_node_major() {
  local bin="$1"
  [ -x "$bin" ] || return 1
  local ver
  ver="$("$bin" -v 2>/dev/null)" || return 1
  ver="${ver#v}"
  printf '%s' "${ver%%.*}"
}

skin_node_supported() {
  local bin="$1"
  local major
  major="$(skin_node_major "$bin")" || return 1
  [ -n "$major" ] && [ "$major" -ge 22 ] 2>/dev/null
}

skin_find_node() {
  local preferred="${1:-}"
  local app_path="${2:-/Applications/ChatGPT.app}"
  local candidates=()

  [ -n "$preferred" ] && candidates+=("$preferred")
  candidates+=(
    "$SKIN_ROOT/runtime/bin/node"
    "$(command -v node 2>/dev/null || true)"
    "/opt/homebrew/bin/node"
    "/usr/local/bin/node"
    "$app_path/Contents/Resources/cua_node/bin/node"
  )

  # Also check nvm installations (newest first)
  if [ -d "$HOME/.nvm/versions/node" ]; then
    local nvm_bin
    while IFS= read -r nvm_bin; do
      [ -n "$nvm_bin" ] && candidates+=("$nvm_bin")
    done < <(ls -1d "$HOME/.nvm/versions/node"/*/bin/node 2>/dev/null | sort -Vr)
  fi

  local c
  for c in "${candidates[@]}"; do
    if [ -n "$c" ] && skin_node_supported "$c"; then
      printf '%s' "$c"
      return 0
    fi
  done
  return 1
}

skin_config_get() {
  local key="$1"
  local default_val="${2:-}"
  local node_bin="${SKIN_NODE_BIN:-$(skin_find_node "" "/Applications/ChatGPT.app" || true)}"

  if [ ! -f "$SKIN_CONFIG_PATH" ]; then
    printf '%s' "$default_val"
    return 1
  fi

  if [ -n "$node_bin" ]; then
    "$node_bin" -e '
      const fs = require("fs");
      const cfg = JSON.parse(fs.readFileSync(process.argv[1], "utf8").replace(/^\uFEFF/, ""));
      const v = cfg[process.argv[2]];
      process.stdout.write(v === undefined || v === null ? process.argv[3] : String(v));
    ' "$SKIN_CONFIG_PATH" "$key" "$default_val" 2>/dev/null
    return $?
  fi

  if command -v python3 >/dev/null 2>&1; then
    python3 -c '
import json, sys
with open(sys.argv[1], "r", encoding="utf-8-sig") as f:
    cfg = json.load(f)
v = cfg.get(sys.argv[2], None)
sys.stdout.write(sys.argv[3] if v is None else str(v))
' "$SKIN_CONFIG_PATH" "$key" "$default_val" 2>/dev/null
    return $?
  fi

  printf '%s' "$default_val"
  return 1
}

skin_load_config() {
  if [ ! -f "$SKIN_CONFIG_PATH" ]; then
    echo "config.json not found in $SKIN_ROOT - run install.sh first." >&2
    return 1
  fi

  SKIN_APP_PATH="$(skin_config_get appPath "/Applications/ChatGPT.app")"
  SKIN_APP_NAME="$(skin_config_get appName "ChatGPT")"
  SKIN_APP_EXEC="$(skin_config_get appExec "$SKIN_APP_PATH/Contents/MacOS/ChatGPT")"
  SKIN_MEDIA_PORT="$(skin_config_get mediaPort "8756")"
  SKIN_CDP_PORT="$(skin_config_get cdpPort "9333")"
  SKIN_VIDEO_PATH="$(skin_config_get videoPath "")"
  SKIN_SCRIM="$(skin_config_get scrim "0.22")"
  SKIN_PET_EXE="$(skin_config_get petExe "")"
  SKIN_PET_PROC="$(skin_config_get petProcessName "")"
  local cfg_node
  cfg_node="$(skin_config_get nodePath "")"
  SKIN_NODE_BIN="$(skin_find_node "$cfg_node" "$SKIN_APP_PATH" || true)"
}

skin_test_port() {
  local port="$1"
  if command -v nc >/dev/null 2>&1; then
    nc -z -w 1 127.0.0.1 "$port" >/dev/null 2>&1
    return $?
  fi
  curl --noproxy '*' -sf --max-time 1 "http://127.0.0.1:${port}/" >/dev/null 2>&1
}

skin_test_url() {
  local url="$1"
  local code
  code="$(curl --noproxy '*' -s -o /dev/null -w '%{http_code}' --max-time 2 "$url" 2>/dev/null)" || code="000"
  [ "$code" -ge 200 ] 2>/dev/null && [ "$code" -lt 400 ] 2>/dev/null
}

# Prints "<pid> <full command>" for the ChatGPT Electron main (browser) process.
skin_get_app_browser_proc() {
  local exec_path="${1:-$SKIN_APP_EXEC}"
  ps -axo pid=,command= 2>/dev/null | awk -v target="$exec_path" '
    index($0, target) > 0 && $0 !~ /--type=/ && $0 !~ /Helper/ {
      print $0
      exit
    }
  '
}

skin_get_app_pids() {
  local app_path="${1:-$SKIN_APP_PATH}"
  ps -axo pid=,command= 2>/dev/null | awk -v macos="$app_path/Contents/MacOS/" -v fw="$app_path/Contents/Frameworks/" '
    (index($0, macos) > 0 || index($0, fw) > 0) && $0 !~ /serve\.cjs|agent\.cjs/ { print $1 }
  '
}

skin_get_agent_pids() {
  ps -axo pid=,command= 2>/dev/null | awk -v root="$SKIN_ROOT" '
    index($0, "agent.cjs") > 0 && $0 !~ /awk/ { print $1 }
  '
}

skin_get_media_pids() {
  ps -axo pid=,command= 2>/dev/null | awk -v root="$SKIN_ROOT" '
    index($0, "serve.cjs") > 0 && $0 !~ /awk/ { print $1 }
  '
}

skin_get_watchdog_pids() {
  local self_pid="${1:-0}"
  ps -axo pid=,command= 2>/dev/null | awk -v self="$self_pid" '
    index($0, "watchdog.sh") > 0 && $0 !~ /awk/ && $1 != self { print $1 }
  '
}

skin_stop_app() {
  local app_path="${1:-$SKIN_APP_PATH}"
  local pids
  pids="$(skin_get_app_pids "$app_path")"
  [ -z "$pids" ] && return 0

  # Graceful quit first so Electron flushes state cleanly
  osascript -e "tell application \"$SKIN_APP_NAME\" to quit" >/dev/null 2>&1 || true

  local i=0
  while [ "$i" -lt 20 ]; do
    pids="$(skin_get_app_pids "$app_path")"
    [ -z "$pids" ] && return 0
    sleep 0.15
    i=$((i + 1))
  done

  # Fallback to SIGTERM then SIGKILL
  kill $pids >/dev/null 2>&1 || true
  sleep 0.5
  pids="$(skin_get_app_pids "$app_path")"
  if [ -n "$pids" ]; then
    kill -9 $pids >/dev/null 2>&1 || true
    sleep 0.3
  fi
}

skin_launch_app_with_cdp() {
  local app_path="${1:-$SKIN_APP_PATH}"
  local cdp_port="${2:-$SKIN_CDP_PORT}"
  open -a "$app_path" --args "--remote-debugging-port=${cdp_port}"
}
