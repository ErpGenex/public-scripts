#!/bin/bash
# Update all ErpGenEx apps from GitHub, then build / migrate / restart.
#
# External server (non-interactive):
#   export BENCH_DIR=/home/frappeuser/frappe-bench
#   export BENCH_SITE=erpgenex.local.site
#   export GITHUB_ORG=ErpGenex
#   export GITHUB_TOKEN=ghp_xxxx
#   ./public-scripts/clone_all_apps.sh
#
# Or use the wrapper:
#   bash public-scripts/update_external_server.sh
#
# Apps only (no bench restart):
#   ./public-scripts/clone_all_apps.sh --apps-only
#
# List repos without updating:
#   GITHUB_TOKEN=ghp_xxx ./public-scripts/clone_all_apps.sh --list-only

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BENCH_DIR="${BENCH_DIR:-$(cd "$SCRIPT_DIR/.." && pwd)}"
export BENCH_DIR

exec python3 "$SCRIPT_DIR/clone_all_apps.py" "$@"
