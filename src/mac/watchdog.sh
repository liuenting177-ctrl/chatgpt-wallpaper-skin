#!/usr/bin/env bash
# watchdog.sh - keeps the skin working for ANY launch entry on macOS
# (Dock, Spotlight, Launchpad, Applications folder, Raycast, etc.).
#
# Chromium/Electron cannot attach --remote-debugging-port to an already-running
# instance, so this daemon polls for a portless ChatGPT process and relaunches
# it with the flag, while keeping serve.cjs and agent.cjs alive.

set -u

SKIN_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib.sh
source "$SKIN_ROOT/lib.sh"

POLL_SEC="${1:-0.5}"
LOG_NAME="watchdog.log"
PID_FILE="$SKIN_ROOT/watchdog.pid"

if ! skin_load_config; then
  skin_log "$LOG_NAME" "cannot load config.json - exiting"
  exit 1
fi

# Single-instance guard using PID file + process verification
if [ -f "$PID_FILE" ]; then
  old_pid="$(cat "$PID_FILE" 2>/dev/null || true)"
  if [ -n "$old_pid" ] && [ "$old_pid" != "$$" ] && kill -0 "$old_pid" 2>/dev/null; then
    old_cmd="$(ps -p "$old_pid" -o command= 2>/dev/null || true)"
    if [[ "$old_cmd" == *"watchdog.sh"* ]]; then
      exit 0
    fi
  fi
fi
printf '%s\n' "$$" > "$PID_FILE"
trap 'rm -f "$PID_FILE"' EXIT

skin_log "$LOG_NAME" "watchdog started (pid=$$ poll=${POLL_SEC}s app=$SKIN_APP_PATH media=$SKIN_MEDIA_PORT cdp=$SKIN_CDP_PORT)"

cooldown_until=0
helper_cooldown_until=0
last_helper_check=0
app_was_up=0
kill_times=()

while true; do
  now="$(date +%s)"
  browser_line="$(skin_get_app_browser_proc "$SKIN_APP_EXEC" || true)"

  # ---- optional desktop pet on rising edge
  if [ -n "$SKIN_PET_EXE" ] && [ -e "$SKIN_PET_EXE" ]; then
    app_up=0
    [ -n "$browser_line" ] && app_up=1
    if [ "$app_up" -eq 1 ] && [ "$app_was_up" -eq 0 ]; then
      pet_match="${SKIN_PET_PROC:-$(basename "$SKIN_PET_EXE" .app)}"
      if ! pgrep -f "$pet_match" >/dev/null 2>&1; then
        if [[ "$SKIN_PET_EXE" == *.app ]]; then
          open -a "$SKIN_PET_EXE" >/dev/null 2>&1 || true
        else
          nohup "$SKIN_PET_EXE" >/dev/null 2>&1 &
        fi
        skin_log "$LOG_NAME" "app just started -> launching desktop pet ($SKIN_PET_EXE)"
      fi
    fi
    app_was_up="$app_up"
  fi

  # ---- portless ChatGPT detected -> replace with skinned instance
  if [ -n "$browser_line" ] && [ "$now" -gt "$cooldown_until" ] && [[ "$browser_line" != *"--remote-debugging-port"* ]]; then
    # Safety valve: 4 corrections in 2 minutes -> back off 5 minutes
    recent=()
    for t in "${kill_times[@]+"${kill_times[@]}"}"; do
      if [ $((now - t)) -lt 120 ]; then
        recent+=("$t")
      fi
    done
    kill_times=("${recent[@]+"${recent[@]}"}")

    if [ "${#kill_times[@]}" -ge 4 ]; then
      skin_log "$LOG_NAME" "4 corrections in 2 minutes -> backing off for 5 minutes"
      cooldown_until=$((now + 300))
      sleep "$POLL_SEC"
      continue
    fi

    kill_times+=("$now")
    browser_pid="$(printf '%s' "$browser_line" | awk '{print $1}')"
    skin_log "$LOG_NAME" "portless app pid $browser_pid -> replacing with a skinned instance"
    cooldown_until=$((now + 15))

    skin_stop_app "$SKIN_APP_PATH"
    if ! skin_launch_app_with_cdp "$SKIN_APP_PATH" "$SKIN_CDP_PORT"; then
      skin_log "$LOG_NAME" "open -a failed -> falling back to start.sh --restart-app"
      /bin/bash "$SKIN_ROOT/start.sh" --restart-app --no-watchdog >/dev/null 2>&1 || true
    fi
  fi

  # ---- keep helpers (serve.cjs, agent.cjs) alive every 3s while app is running
  if [ $((now - last_helper_check)) -ge 3 ]; then
    last_helper_check="$now"
    if [ -n "$browser_line" ] && [ "$now" -gt "$helper_cooldown_until" ]; then
      agent_pids="$(skin_get_agent_pids || true)"
      media_up=0
      skin_test_port "$SKIN_MEDIA_PORT" && media_up=1 || true

      if [ -z "$agent_pids" ] || [ "$media_up" -eq 0 ]; then
        skin_log "$LOG_NAME" "helper missing (media=$media_up agent=$([ -n "$agent_pids" ] && echo 1 || echo 0)) -> starting helpers"
        helper_cooldown_until=$((now + 20))

        if [ "$media_up" -eq 0 ] && [ -n "$SKIN_NODE_BIN" ] && [ -f "$SKIN_VIDEO_PATH" ]; then
          nohup "$SKIN_NODE_BIN" "$SKIN_ROOT/serve.cjs" --port "$SKIN_MEDIA_PORT" --config "$SKIN_CONFIG_PATH" \
            >/dev/null 2>>"$SKIN_ROOT/media.log" &
        fi
        if [ -z "$agent_pids" ] && [ -n "$SKIN_NODE_BIN" ]; then
          nohup "$SKIN_NODE_BIN" "$SKIN_ROOT/agent.cjs" --config "$SKIN_CONFIG_PATH" \
            >/dev/null 2>>"$SKIN_ROOT/agent.log" &
        fi
      fi

      # Deduplicate agent.cjs if a race spawned more than one
      agent_count="$(printf '%s\n' "$agent_pids" | sed '/^$/d' | wc -l | tr -d ' ')"
      if [ "$agent_count" -gt 1 ]; then
        keep_pid="$(printf '%s\n' "$agent_pids" | head -n 1)"
        for extra_pid in $(printf '%s\n' "$agent_pids" | tail -n +2); do
          kill "$extra_pid" >/dev/null 2>&1 || true
          skin_log "$LOG_NAME" "killed duplicate agent pid $extra_pid (kept $keep_pid)"
        done
      fi
    fi
  fi

  sleep "$POLL_SEC"
done
