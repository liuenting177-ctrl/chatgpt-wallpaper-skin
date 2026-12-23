#!/usr/bin/env bash
# start.sh - bring the ChatGPT Wallpaper Skin up (or take it down) on macOS.
#
#   ./start.sh                 ensure media server + skinned app + agent + watchdog
#   ./start.sh --restart-app   if ChatGPT is already running without the debug port,
#                              restart it (unsent input is lost)
#   ./start.sh --stop          stop agent / media server / watchdog
#   ./start.sh --no-watchdog   do not start the background watchdog

set -euo pipefail

SKIN_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib.sh
source "$SKIN_ROOT/lib.sh"

RESTART_APP=0
DO_STOP=0
NO_WATCHDOG=0

while [ $# -gt 0 ]; do
  case "$1" in
    --restart-app|-RestartApp) RESTART_APP=1 ;;
    --stop|-Stop) DO_STOP=1 ;;
    --no-watchdog|-NoWatchdog) NO_WATCHDOG=1 ;;
    -h|--help)
      echo "Usage: $0 [--restart-app] [--stop] [--no-watchdog]"
      exit 0
      ;;
    *)
      echo "Unknown option: $1" >&2
      exit 1
      ;;
  esac
  shift
done

ERROR_FILE="$SKIN_ROOT/last-error.txt"
fail() {
  local msg="$1"
  printf '%s  start.sh failed: %s\n' "$(skin_now)" "$msg" > "$ERROR_FILE" 2>/dev/null || true
  printf 'ERROR: %s\n' "$msg" >&2
  exit 1
}

skin_load_config || fail "failed to load config.json"

# ---------------------------------------------------------------- stop
if [ "$DO_STOP" -eq 1 ]; then
  if [ -f "$SKIN_LAUNCHD_PLIST" ]; then
    launchctl bootout "gui/$(id -u)" "$SKIN_LAUNCHD_PLIST" >/dev/null 2>&1 || true
  fi
  for pid in $(skin_get_watchdog_pids 0); do
    kill "$pid" >/dev/null 2>&1 || true
    echo "stopped watchdog pid $pid"
  done
  for pid in $(skin_get_agent_pids); do
    kill "$pid" >/dev/null 2>&1 || true
    echo "stopped agent pid $pid"
  done
  for pid in $(skin_get_media_pids); do
    kill "$pid" >/dev/null 2>&1 || true
    echo "stopped media server pid $pid"
  done
  echo "done. Quit and reopen $SKIN_APP_NAME to get the unskinned app back."
  exit 0
fi

# ---------------------------------------------------------------- sanity checks
if [ -z "$SKIN_VIDEO_PATH" ] || [ ! -f "$SKIN_VIDEO_PATH" ]; then
  fail "videoPath does not exist: ${SKIN_VIDEO_PATH:-<empty>}  ->  fix videoPath in config.json, or re-run install.sh --video <path>."
fi

if [ -z "$SKIN_NODE_BIN" ]; then
  fail "Node.js >= 22 not found. Re-run install.sh or set nodePath in config.json."
fi

if [ ! -d "$SKIN_APP_PATH" ] || [ ! -x "$SKIN_APP_EXEC" ]; then
  fail "ChatGPT.app not found at $SKIN_APP_PATH. Install ChatGPT for macOS or update appPath in config.json."
fi

# ---------------------------------------------------------------- 1. media server
if skin_test_url "http://127.0.0.1:${SKIN_MEDIA_PORT}/health"; then
  echo "media server: already up on $SKIN_MEDIA_PORT"
else
  nohup "$SKIN_NODE_BIN" "$SKIN_ROOT/serve.cjs" --port "$SKIN_MEDIA_PORT" --config "$SKIN_CONFIG_PATH" \
    >/dev/null 2>>"$SKIN_ROOT/media.log" &
  waited=0
  while [ "$waited" -lt 40 ]; do
    sleep 0.2
    waited=$((waited + 1))
    if skin_test_url "http://127.0.0.1:${SKIN_MEDIA_PORT}/health"; then
      break
    fi
  done
  if ! skin_test_url "http://127.0.0.1:${SKIN_MEDIA_PORT}/health"; then
    fail "media server did not start on port $SKIN_MEDIA_PORT (see media.log). Run doctor.sh for a checklist."
  fi
  echo "media server: started on $SKIN_MEDIA_PORT"
fi

# ---------------------------------------------------------------- 2. app with CDP
browser_line="$(skin_get_app_browser_proc "$SKIN_APP_EXEC" || true)"
cdp_up=0
skin_test_url "http://127.0.0.1:${SKIN_CDP_PORT}/json/version" && cdp_up=1 || true

if [ -n "$browser_line" ] && [ "$cdp_up" -eq 0 ]; then
  if [ "$RESTART_APP" -eq 0 ]; then
    echo "$SKIN_APP_NAME is running without the debug port, so the skin cannot attach."
    echo "Quit it and run this script again, or run with --restart-app to restart it now"
    echo "(unsent input in that window is lost)."
    exit 2
  fi
  echo "restarting $SKIN_APP_NAME with the debug port..."
  skin_stop_app "$SKIN_APP_PATH"
  browser_line=""
fi

if [ -z "$browser_line" ]; then
  ok=0
  for attempt in 1 2; do
    skin_launch_app_with_cdp "$SKIN_APP_PATH" "$SKIN_CDP_PORT"
    echo "launch attempt $attempt via $SKIN_APP_PATH"
    waited=0
    while [ "$waited" -lt 80 ]; do
      sleep 0.25
      waited=$((waited + 1))
      if skin_test_url "http://127.0.0.1:${SKIN_CDP_PORT}/json/version"; then
        ok=1
        break
      fi
    done
    [ "$ok" -eq 1 ] && break

    portless="$(skin_get_app_browser_proc "$SKIN_APP_EXEC" || true)"
    if [ -n "$portless" ] && [[ "$portless" != *"--remote-debugging-port"* ]]; then
      echo "a portless instance won the race -> restarting it"
      skin_stop_app "$SKIN_APP_PATH"
      sleep 1
    fi
  done

  if [ "$ok" -ne 1 ]; then
    fail "debug port $SKIN_CDP_PORT never answered. Is $SKIN_APP_NAME starting at all?"
  fi
  echo "app: running with --remote-debugging-port=$SKIN_CDP_PORT"
else
  echo "app: already running with debug port $SKIN_CDP_PORT"
fi

# ---------------------------------------------------------------- 3. agent
agent_pids="$(skin_get_agent_pids || true)"
if [ -n "$agent_pids" ]; then
  echo "agent: already running (pid $(echo "$agent_pids" | tr '\n' ' ' | sed 's/ $//'))"
else
  nohup "$SKIN_NODE_BIN" "$SKIN_ROOT/agent.cjs" --config "$SKIN_CONFIG_PATH" \
    >/dev/null 2>>"$SKIN_ROOT/agent.log" &
  sleep 1.2
  agent_pids="$(skin_get_agent_pids || true)"
  if [ -n "$agent_pids" ]; then
    echo "agent: started (pid $(echo "$agent_pids" | tr '\n' ' ' | sed 's/ $//'))"
  else
    fail "agent did not start - see agent.log"
  fi
fi

# ---------------------------------------------------------------- 4. watchdog
if [ "$NO_WATCHDOG" -eq 1 ]; then
  echo "watchdog: skipped (--no-watchdog)"
else
  wd_pids="$(skin_get_watchdog_pids 0 || true)"
  if [ -n "$wd_pids" ]; then
    echo "watchdog: already running (pid $(echo "$wd_pids" | tr '\n' ' ' | sed 's/ $//'))"
  elif [ -f "$SKIN_LAUNCHD_PLIST" ]; then
    launchctl bootstrap "gui/$(id -u)" "$SKIN_LAUNCHD_PLIST" >/dev/null 2>&1 || \
      launchctl kickstart -k "gui/$(id -u)/$SKIN_LAUNCHD_LABEL" >/dev/null 2>&1 || true
    sleep 0.8
    wd_pids="$(skin_get_watchdog_pids 0 || true)"
    if [ -n "$wd_pids" ]; then
      echo "watchdog: started via launchd (pid $(echo "$wd_pids" | tr '\n' ' ' | sed 's/ $//'))"
    else
      echo "watchdog: launchd agent loaded (check launchd.log if it does not come up)"
    fi
  else
    nohup /bin/bash "$SKIN_ROOT/watchdog.sh" >/dev/null 2>>"$SKIN_ROOT/watchdog.log" &
    sleep 0.8
    wd_pids="$(skin_get_watchdog_pids 0 || true)"
    if [ -n "$wd_pids" ]; then
      echo "watchdog: started (pid $(echo "$wd_pids" | tr '\n' ' ' | sed 's/ $//'))"
    else
      echo "watchdog: did not start (the skin still works until you quit the app)"
    fi
  fi
fi

rm -f "$ERROR_FILE"
echo "skin is up. Look tweaks go in glass.css (hot-reloaded), scrim in config.json."
