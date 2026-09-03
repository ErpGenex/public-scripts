#!/usr/bin/env bash
# Remove invalid '# i18n:managed-catalog' header lines from Frappe JSON files.
# Frappe json.loads() fails if JSON files start with a comment line.
set -euo pipefail

BENCH_DIR="${BENCH_DIR:-/home/frappeuser/frappe-bench}"
MARKER='# i18n:managed-catalog'
count=0

while IFS= read -r -d '' file; do
  if head -n1 "$file" | grep -q "^${MARKER}"; then
    tail -n +2 "$file" > "${file}.tmp" && mv "${file}.tmp" "$file"
    count=$((count + 1))
    echo "fixed: $file"
  fi
done < <(find "$BENCH_DIR/apps" -name '*.json' -print0)

echo "Done. Fixed $count file(s)."
