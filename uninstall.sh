#!/usr/bin/env bash
# uninstall.sh - convenience entry point in the repository root for macOS.
set -euo pipefail
REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
exec /bin/bash "$REPO_DIR/src/mac/uninstall.sh" "$@"
