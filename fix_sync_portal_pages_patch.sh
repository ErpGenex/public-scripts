#!/usr/bin/env bash
# Mark sync_standard_portal_pages as done when migrate fails only on Patch Log write.
# Use after confirming JS sync succeeded (patch body is file-only).
set -euo pipefail

BENCH_DIR="${BENCH_DIR:-/home/frappeuser/frappe-bench}"
SITE="${BENCH_SITE:-erpgenex.local.site}"
PATCH="omnexa_core.patches.sync_standard_portal_pages"

cd "$BENCH_DIR"
bench restart

bench --site "$SITE" mariadb <<SQL
INSERT INTO \`tabPatch Log\` (name, patch, skipped, creation, modified, owner, modified_by, docstatus)
SELECT SUBSTRING(REPLACE(UUID(), '-', ''), 1, 10),
       '${PATCH}',
       0,
       NOW(),
       NOW(),
       'Administrator',
       'Administrator',
       0
FROM DUAL
WHERE NOT EXISTS (
  SELECT 1 FROM \`tabPatch Log\`
  WHERE patch='${PATCH}' AND skipped=0
);
SQL

echo "Patch log updated. Running migrate..."
bench --site "$SITE" migrate
