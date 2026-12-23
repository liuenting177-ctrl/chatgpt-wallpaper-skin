#!/usr/bin/env bash
# install.sh - installs the ChatGPT Wallpaper Skin on macOS.
#
#   ./install.sh                         interactive: pick wallpaper in Finder dialog
#   ./install.sh --video ~/clip.mp4      same, without the dialog
#   ./install.sh --scrim 0.25            darken overlay (0 = raw, 1 = black)
#   ./install.sh --no-autostart          do not install the LaunchAgent
#   ./install.sh --skip-launch           install only, do not start the skin now
#   ./install.sh --install-dir <path>    install somewhere else
#   ./install.sh --app <path>            custom ChatGPT.app path

set -euo pipefail

if [ "$(uname -s)" != "Darwin" ]; then
  echo "This installer is for macOS. On Windows, run install.cmd or install.ps1." >&2
  exit 1
fi

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SRC_DIR="$REPO_DIR/src"
MAC_SRC_DIR="$REPO_DIR/src/mac"

VIDEO=""
SCRIM="0.22"
INSTALL_DIR="$HOME/Library/Application Support/ChatGptWallpaperSkin"
APP_PATH="/Applications/ChatGPT.app"
NO_AUTOSTART=0
SKIP_LAUNCH=0

while [ $# -gt 0 ]; do
  case "$1" in
    -v|--video|-Video) VIDEO="$2"; shift ;;
    -s|--scrim|-Scrim) SCRIM="$2"; shift ;;
    -d|--install-dir|-InstallDir) INSTALL_DIR="$2"; shift ;;
    --app) APP_PATH="$2"; shift ;;
    --no-autostart|-NoAutostart) NO_AUTOSTART=1 ;;
    --skip-launch|-SkipLaunch) SKIP_LAUNCH=1 ;;
    -h|--help)
      sed -n '2,10p' "$0"
      exit 0
      ;;
    *)
      echo "Unknown option: $1" >&2
      exit 1
      ;;
  esac
  shift
done

step() { printf '\n\033[36m[%s] %s\033[0m\n' "$1" "$2"; }
say()  { printf '    %s\n' "$1"; }
warn() { printf '    \033[33m! %s\033[0m\n' "$1"; }

SKIN_ROOT="$INSTALL_DIR"
# shellcheck source=src/mac/lib.sh
source "$MAC_SRC_DIR/lib.sh"

# ---------------------------------------------------------------- 0. sanity
step 0 "Checking this Mac"
say "install dir : $INSTALL_DIR"
say "macOS       : $(sw_vers -productVersion 2>/dev/null || uname -r) ($(uname -m))"

# ---------------------------------------------------------------- 1. find ChatGPT.app
step 1 "Looking for the ChatGPT desktop app"
if [ ! -d "$APP_PATH" ] && [ -d "$HOME/Applications/ChatGPT.app" ]; then
  APP_PATH="$HOME/Applications/ChatGPT.app"
fi
APP_EXEC="$APP_PATH/Contents/MacOS/ChatGPT"

if [ ! -d "$APP_PATH" ] || [ ! -x "$APP_EXEC" ]; then
  echo "ChatGPT.app was not found at $APP_PATH." >&2
  echo "Install the ChatGPT desktop app for macOS first, or pass --app /path/to/ChatGPT.app." >&2
  exit 1
fi

APP_BUNDLE_ID="$(plutil -extract CFBundleIdentifier raw "$APP_PATH/Contents/Info.plist" 2>/dev/null || echo unknown)"
APP_VERSION="$(plutil -extract CFBundleShortVersionString raw "$APP_PATH/Contents/Info.plist" 2>/dev/null || echo unknown)"
say "app         : $APP_PATH"
say "bundle id   : $APP_BUNDLE_ID ($APP_VERSION)"

if [ ! -f "$APP_PATH/Contents/Resources/app.asar" ]; then
  warn "app.asar not found inside $APP_PATH."
  warn "Only the Electron-based ChatGPT desktop app (com.openai.codex) supports CDP injection."
fi

# ---------------------------------------------------------------- 2. Node.js >= 22
step 2 "Checking Node.js >= 22 (required for built-in WebSocket)"
NODE_BIN="$(skin_find_node "" "$APP_PATH" || true)"

if [ -n "$NODE_BIN" ]; then
  say "node        : $NODE_BIN ($("$NODE_BIN" -v))"
else
  say "Node.js >= 22 not found - downloading a portable copy (one time)"
  arch="$(uname -m)"
  node_arch="arm64"
  [ "$arch" = "x86_64" ] && node_arch="x64"

  ver="$(curl -fsSL --max-time 30 https://nodejs.org/dist/index.json | python3 -c '
import json, sys
data = json.load(sys.stdin)
for item in data:
    v = item.get("version", "")
    if item.get("lts") and int(v.lstrip("v").split(".")[0]) >= 22:
        print(v)
        break
')"
  if [ -z "$ver" ]; then
    echo "Could not resolve a Node.js >= 22 LTS release. Install Node.js 22+ from https://nodejs.org and re-run." >&2
    exit 1
  fi

  tarball="/tmp/node-${ver}-darwin-${node_arch}.tar.gz"
  url="https://nodejs.org/dist/${ver}/node-${ver}-darwin-${node_arch}.tar.gz"
  say "downloading : $url"
  curl -fL --max-time 600 "$url" -o "$tarball"

  mkdir -p "$INSTALL_DIR/runtime/bin"
  tmp_dir="/tmp/node-${ver}-extract"
  rm -rf "$tmp_dir"
  mkdir -p "$tmp_dir"
  tar -xzf "$tarball" -C "$tmp_dir"
  cp "$tmp_dir"/node-*/bin/node "$INSTALL_DIR/runtime/bin/node"
  chmod +x "$INSTALL_DIR/runtime/bin/node"
  rm -rf "$tarball" "$tmp_dir"

  NODE_BIN="$INSTALL_DIR/runtime/bin/node"
  say "node        : $NODE_BIN (portable $ver)"
fi

# ---------------------------------------------------------------- 3. wallpaper video
step 3 "Choosing the wallpaper video"
if [ -z "$VIDEO" ] && command -v osascript >/dev/null 2>&1; then
  VIDEO="$(osascript <<'OSA' 2>/dev/null || true
try
  set f to choose file with prompt "Pick a wallpaper video for ChatGPT (mp4 / webm / mov)" of type {"public.mpeg-4", "com.apple.quicktime-movie", "org.webmproject.webm", "public.movie"}
  POSIX path of f
on error
  ""
end try
OSA
)"
fi

if [ -z "$VIDEO" ]; then
  say "no file picked - paste (or drag & drop) the path to a video file:"
  printf '    video path: '
  read -r VIDEO
  # Strip surrounding quotes and unescape dragged-in spaces
  VIDEO="${VIDEO%\"}"
  VIDEO="${VIDEO#\"}"
  VIDEO="${VIDEO%\'}"
  VIDEO="${VIDEO#\'}"
  VIDEO="${VIDEO//\\ / }"
  VIDEO="${VIDEO/#\~/$HOME}"
fi

if [ -z "$VIDEO" ] || [ ! -f "$VIDEO" ]; then
  echo "video not found: $VIDEO" >&2
  exit 1
fi

VIDEO="$("$NODE_BIN" -e 'const fs=require("fs"); process.stdout.write(fs.realpathSync(process.argv[1]));' "$VIDEO")"
size_bytes="$(stat -f%z "$VIDEO" 2>/dev/null || echo 0)"
size_mb="$(awk -v b="$size_bytes" 'BEGIN { printf "%.1f", b / 1048576 }')"
say "video       : $VIDEO (${size_mb} MB)"
if [ "$size_bytes" -gt $((300 * 1024 * 1024)) ]; then
  warn "this clip is large; a 15-40s loop at 1440p is usually plenty and starts faster"
fi

# ---------------------------------------------------------------- 4. copy files
step 4 "Copying files"
mkdir -p "$INSTALL_DIR"
cp "$SRC_DIR/serve.cjs" "$SRC_DIR/agent.cjs" "$SRC_DIR/glass.css" "$INSTALL_DIR/"
cp "$MAC_SRC_DIR/lib.sh" "$MAC_SRC_DIR/start.sh" "$MAC_SRC_DIR/watchdog.sh" "$MAC_SRC_DIR/doctor.sh" "$MAC_SRC_DIR/uninstall.sh" "$INSTALL_DIR/"
chmod +x "$INSTALL_DIR/lib.sh" "$INSTALL_DIR/start.sh" "$INSTALL_DIR/watchdog.sh" "$INSTALL_DIR/doctor.sh" "$INSTALL_DIR/uninstall.sh"
say "8 files -> $INSTALL_DIR"

# ---------------------------------------------------------------- 5. config.json
step 5 "Writing config.json"
"$NODE_BIN" -e '
const fs = require("fs");
const scrim = Number(process.argv[6]);
const cfg = {
  version: 1,
  platform: "darwin",
  appName: "ChatGPT",
  appPath: process.argv[2],
  appExec: process.argv[3],
  appBundleId: process.argv[4],
  mediaPort: 8756,
  cdpPort: 9333,
  videoPath: process.argv[5],
  videoObjectFit: "cover",
  scrim: Number.isFinite(scrim) ? scrim : 0.22,
  cssFile: "glass.css",
  cssExtraFile: "",
  petExe: "",
  petProcessName: "",
  nodePath: process.argv[7]
};
fs.writeFileSync(process.argv[1], JSON.stringify(cfg, null, 2) + "\n", "utf8");
' "$INSTALL_DIR/config.json" "$APP_PATH" "$APP_EXEC" "$APP_BUNDLE_ID" "$VIDEO" "$SCRIM" "$NODE_BIN"
say "$INSTALL_DIR/config.json"

# ---------------------------------------------------------------- 6. autostart (launchd)
step 6 "Autostart (LaunchAgent so any launch entry gets the skin)"
if [ "$NO_AUTOSTART" -eq 1 ]; then
  say "skipped (--no-autostart)"
else
  mkdir -p "$HOME/Library/LaunchAgents"
  launchctl bootout "gui/$(id -u)" "$SKIN_LAUNCHD_PLIST" >/dev/null 2>&1 || true

  "$NODE_BIN" -e '
const fs = require("fs");
const esc = s => s.replace(/&/g,"&amp;").replace(/</g,"&lt;").replace(/>/g,"&gt;");
const label = esc(process.argv[2]);
const dir = esc(process.argv[3]);
const plist = `<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>${label}</string>
  <key>ProgramArguments</key>
  <array>
    <string>/bin/bash</string>
    <string>${dir}/watchdog.sh</string>
  </array>
  <key>WorkingDirectory</key>
  <string>${dir}</string>
  <key>RunAtLoad</key>
  <true/>
  <key>KeepAlive</key>
  <true/>
  <key>ThrottleInterval</key>
  <integer>5</integer>
  <key>StandardOutPath</key>
  <string>${dir}/launchd.log</string>
  <key>StandardErrorPath</key>
  <string>${dir}/launchd.log</string>
</dict>
</plist>
`;
fs.writeFileSync(process.argv[1], plist, "utf8");
' "$SKIN_LAUNCHD_PLIST" "$SKIN_LAUNCHD_LABEL" "$INSTALL_DIR"

  launchctl bootstrap "gui/$(id -u)" "$SKIN_LAUNCHD_PLIST" >/dev/null 2>&1 || true
  say "LaunchAgent : $SKIN_LAUNCHD_PLIST"
fi

# ---------------------------------------------------------------- 7. start it
step 7 "Starting the skin"
if [ "$SKIP_LAUNCH" -eq 1 ]; then
  say "skipped (--skip-launch)"
else
  /bin/bash "$INSTALL_DIR/start.sh" --restart-app
fi

printf '\n\033[32mDone.\033[0m\n\n'
echo "  - From now on, open ChatGPT the way you always do; the skin appears within a few seconds."
echo "  - Look tweaks: edit \"$INSTALL_DIR/glass.css\" (hot-reloaded in ~3s)."
echo "  - Brightness of artwork vs. text: \"scrim\" in config.json (0 = raw clip, 1 = black)."
echo "  - Diagnostics: \"$INSTALL_DIR/doctor.sh\""
echo "  - Uninstall: \"$INSTALL_DIR/uninstall.sh\" (or ./uninstall.sh --purge)"
