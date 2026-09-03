#!/usr/bin/env bash
# One-shot update for an external ERPGenex bench server.
#
# Usage on the external server:
#   export BENCH_DIR=/home/frappeuser/frappe-bench
#   export BENCH_SITE=erpgenex.local.site   # default on external server
#   export GITHUB_TOKEN=ghp_xxxx
#   bash public-scripts/update_external_server.sh
#
# Optional:
#   export GITHUB_ORG=ErpGenex
#   export GITHUB_USERNAME=your_user
#   bash public-scripts/update_external_server.sh --apps-only

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BENCH_DIR="${BENCH_DIR:-$(cd "$SCRIPT_DIR/.." && pwd)}"
export BENCH_DIR
export BENCH_SITE="${BENCH_SITE:-erpgenex.local.site}"

if [[ -z "${GITHUB_TOKEN:-}" ]]; then
  echo "ERROR: set GITHUB_TOKEN before running on an external server."
  echo "  export GITHUB_TOKEN=ghp_xxxx"
  exit 1
fi

echo "Site: ${BENCH_SITE}"
echo "Bench: ${BENCH_DIR}"
echo ""

exec bash "$SCRIPT_DIR/clone_all_apps.sh" "$@"
