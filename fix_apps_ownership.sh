#!/usr/bin/env bash
# Fix app directory ownership after running git/bench commands as root.
# Run once as root on the external server:
#   sudo bash public-scripts/fix_apps_ownership.sh

set -euo pipefail

BENCH_DIR="${BENCH_DIR:-/home/frappeuser/frappe-bench}"
OWNER="${BENCH_OWNER:-frappeuser}"

if [[ "$(id -un)" != "root" ]]; then
  echo "Run as root: sudo bash $0"
  exit 1
fi

if ! id "$OWNER" &>/dev/null; then
  echo "User not found: $OWNER"
  exit 1
fi

echo "Fixing ownership: $BENCH_DIR/apps -> ${OWNER}:${OWNER}"
chown -R "${OWNER}:${OWNER}" "$BENCH_DIR/apps"
chown -R "${OWNER}:${OWNER}" "$BENCH_DIR/sites" 2>/dev/null || true
chown -R "${OWNER}:${OWNER}" "$BENCH_DIR/logs" 2>/dev/null || true
chown -R "${OWNER}:${OWNER}" "$BENCH_DIR/public-scripts" 2>/dev/null || true
echo "Done."
