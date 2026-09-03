#!/usr/bin/env bash
# One-shot update for an external ERPGenex bench server.
#
# Usage on the external server:
#   export GITHUB_TOKEN=ghp_xxxx          # valid PAT, or use: gh auth login
#   bash public-scripts/update_external_server.sh
#
# Site defaults to erpgenex.local.site

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BENCH_DIR="${BENCH_DIR:-$(cd "$SCRIPT_DIR/.." && pwd)}"
export BENCH_DIR
export BENCH_SITE="${BENCH_SITE:-erpgenex.local.site}"

if [[ "$(id -un)" == "root" ]]; then
  git config --global --add safe.directory '*' 2>/dev/null || true
  git config --global --add safe.directory "${BENCH_DIR}/apps" 2>/dev/null || true
  echo "NOTE: running as root — prefer: su - frappeuser"
fi

if [[ -z "${GITHUB_TOKEN:-}" ]] && command -v gh >/dev/null 2>&1; then
  GH_TOKEN="$(gh auth token 2>/dev/null || true)"
  if [[ -n "$GH_TOKEN" ]]; then
    export GITHUB_TOKEN="$GH_TOKEN"
    echo "Using GitHub token from: gh auth token"
  fi
fi

if [[ -z "${GITHUB_TOKEN:-}" ]]; then
  echo "ERROR: No valid GitHub token."
  echo ""
  echo "Option A — create PAT: https://github.com/settings/tokens"
  echo "  Classic scopes: repo + read:org"
  echo "  export GITHUB_TOKEN=ghp_xxxx"
  echo ""
  echo "Option B — GitHub CLI on server:"
  echo "  gh auth login"
  echo ""
  echo "Option C — skip API (still needs git auth for private repos):"
  echo "  bash public-scripts/clone_all_apps.sh --known-apps --apps-only"
  exit 1
fi

echo "Site: ${BENCH_SITE}"
echo "Bench: ${BENCH_DIR}"
echo ""

exec bash "$SCRIPT_DIR/clone_all_apps.sh" "$@"
