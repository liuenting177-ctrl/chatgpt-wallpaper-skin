#!/usr/bin/env bash
# uninstall.sh - removes the ChatGPT Wallpaper Skin on macOS.
#
#   ./uninstall.sh            stop everything, remove LaunchAgent, keep files
#   ./uninstall.sh --purge    ... and delete the install folder afterwards

set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PURGE=0
INSTALL_DIR=""

while [ $# -gt 0 ]; do
  case "$1" in
    --purge|-Purge) PURGE=1 ;;
    --install-dir|-InstallDir)
      INSTALL_DIR="$2"
      shift
      ;;
    -h|--help)
      echo "Usage: $0 [--purge] [--install-dir <path>]"
      exit 0
      ;;
  esac
  shift
done

if [ -n "$INSTALL_DIR" ]; then
  SKIN_ROOT="$INSTALL_DIR"
elif [ -f "$SCRIPT_DIR/config.json" ]; then
  SKIN_ROOT="$SCRIPT_DIR"
else
  SKIN_ROOT="$HOME/Library/Application Support/ChatGptWallpaperSkin"
fi

# shellcheck source=lib.sh
source "$SCRIPT_DIR/lib.sh"

echo "uninstalling from $SKIN_ROOT"

# 1. unload and remove LaunchAgent first so nothing respawns mid-cleanup
if [ -f "$SKIN_LAUNCHD_PLIST" ]; then
  launchctl bootout "gui/$(id -u)" "$SKIN_LAUNCHD_PLIST" >/dev/null 2>&1 || true
  rm -f "$SKIN_LAUNCHD_PLIST"
  echo "  removed LaunchAgent $SKIN_LAUNCHD_PLIST"
fi

# 2. stop background processes
for pid in $(skin_get_watchdog_pids 0); do
  kill "$pid" >/dev/null 2>&1 || true
  echo "  stopped watchdog pid $pid"
done

for pid in $(skin_get_agent_pids); do
  kill "$pid" >/dev/null 2>&1 || true
  echo "  stopped agent pid $pid"
done

for pid in $(skin_get_media_pids); do
  kill "$pid" >/dev/null 2>&1 || true
  echo "  stopped media server pid $pid"
done

echo ""
echo "The injector and media server are gone. Quit and reopen ChatGPT to get the stock window back."

# 3. optional purge
if [ "$PURGE" -eq 1 ] && [ -d "$SKIN_ROOT" ]; then
  if [ "$SKIN_ROOT" = "/" ] || [ "$SKIN_ROOT" = "$HOME" ]; then
    echo "Refusing to purge unsafe path: $SKIN_ROOT" >&2
    exit 1
  fi
  rm -rf "$SKIN_ROOT"
  echo "  deleted install folder: $SKIN_ROOT"
fi
