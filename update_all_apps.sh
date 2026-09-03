#!/bin/bash

# ERPGenex - Update All Apps Script
# This script updates all ERPGenex applications from GitHub and rebuilds them

set -euo pipefail

GIT_TERMINAL_PROMPT=0
export GIT_TERMINAL_PROMPT

BENCH_DIR="/home/frappeuser/frappe-bench"
GITHUB_ORG="${GITHUB_ORG:-ErpGenex}"
ASKPASS_SCRIPT=""
prompt_github_login() {
    local username="${GITHUB_USERNAME:-}"
    local token="${GITHUB_TOKEN:-}"

    if [[ -n "$username" && -n "$token" ]]; then
        export GITHUB_USERNAME="$username"
        export GITHUB_TOKEN="$token"
        return 0
    fi

    read -rp "GitHub username: " username
    if [[ -z "$username" ]]; then
        echo "GitHub username is required."
        exit 1
    fi

    read -rsp "GitHub personal access token: " token
    echo
    if [[ -z "$token" ]]; then
        echo "GitHub token is required."
        exit 1
    fi

    GITHUB_USERNAME="$username"
    GITHUB_TOKEN="$token"
    export GITHUB_USERNAME
    export GITHUB_TOKEN
    ASKPASS_SCRIPT="$(mktemp /tmp/erpgenex-git-askpass-XXXXXX.sh)"
    cat > "$ASKPASS_SCRIPT" <<'EOF'
#!/bin/sh
case "$1" in
    *Username*|*username*)
        printf '%s\n' "$GITHUB_USERNAME"
        ;;
    *Password*|*password*|*Token*|*token*)
        printf '%s\n' "$GITHUB_TOKEN"
        ;;
    *)
        printf '%s\n' "$GITHUB_TOKEN"
        ;;
esac
EOF
    chmod 700 "$ASKPASS_SCRIPT"
    export GIT_ASKPASS="$ASKPASS_SCRIPT"
    export SSH_ASKPASS="$ASKPASS_SCRIPT"
    export GIT_TERMINAL_PROMPT=0
}

cleanup_askpass() {
    if [[ -n "${ASKPASS_SCRIPT:-}" && -f "$ASKPASS_SCRIPT" ]]; then
        rm -f "$ASKPASS_SCRIPT"
    fi
}

repo_url_for_app() {
    local app="$1"
    echo "https://github.com/${GITHUB_ORG}/${app}.git"
}

sync_existing_repo() {
    local app="$1"
    local repo_dir="apps/$app"

    cd "$repo_dir"
    if ! git remote get-url origin >/dev/null 2>&1; then
        echo "Skipping $app (no origin remote)"
        cd "$BENCH_DIR"
        return 0
    fi

    if git pull origin main; then
        echo "✓ $app updated successfully"
    else
        echo "✗ Failed to update $app (check remote URL or authentication)"
    fi
    cd "$BENCH_DIR"
}

APPS=(
    "omnexa_accounting"
    "omnexa_sales"
    "omnexa_procurement"
    "omnexa_inventory"
    "omnexa_hr"
    "omnexa_fixed_assets"
    "erpgenex_maintenance_core"
    "omnexa_projects_pm"
    "omnexa_services"
    "omnexa_entities"
    "omnexa_finance"
    "omnexa_finance_engine"
    "omnexa_credit_engine"
    "omnexa_credit_risk"
    "omnexa_vehicle_finance"
    "omnexa_consumer_finance"
    "omnexa_mortgage_finance"
    "omnexa_leasing_finance"
    "omnexa_factoring"
    "omnexa_sme_microfinance"
    "omnexa_sme_retail_finance"
    "omnexa_operational_risk"
    "omnexa_reporting_compliance"
    "omnexa_statutory_audit"
    "omnexa_alm"
    "erpgenex_property_mgmt"
    "erpgenex_realestate_sales"
    "erpgenex_realestate_dev"
    "omnexa_construction"
    "omnexa_engineering_consulting"
    "omnexa_eng_document_control"
    "omnexa_eng_workflow_engine"
    "omnexa_eng_platform_integrations"
    "omnexa_manufacturing"
    "omnexa_trading"
    "omnexa_healthcare"
    "omnexa_education"
    "omnexa_restaurant"
    "omnexa_tourism"
    "omnexa_car_rental"
    "omnexa_agriculture"
    "omnexa_nursery"
    "omnexa_intelligence_core"
    "omnexa_setup_intelligence"
    "omnexa_ai_employee"
    "omnexa_documents"
    "omnexa_edms"
    "omnexa_einvoice"
    "omnexa_n8n_bridge"
    "omnexa_backup"
    "omnexa_marketplace"
    "omnexa_onboarding"
    "omnexa_experience"
    "omnexa_theme_manager"
    "omnexa_user_academy"
    "erpgenex_saas"
    "erpgenex_theme_0426"
    "omnexa_core"
)

echo "=========================================="
echo "ERPGenex - Update All Apps"
echo "=========================================="
echo "Starting update process..."
echo ""

cd "$BENCH_DIR"
prompt_github_login
trap cleanup_askpass EXIT

# Update Frappe first (only if it has origin)
echo "Checking Frappe..."
cd apps/frappe
if git remote get-url origin >/dev/null 2>&1; then
    echo "Updating Frappe..."
    if git pull origin main; then
        echo "✓ Frappe updated successfully"
    else
        echo "✗ Failed to update Frappe"
    fi
else
    echo "Skipping Frappe (no origin remote)"
fi
cd "$BENCH_DIR"
echo ""

# Update all apps
for app in "${APPS[@]}"; do
    if [ -d "apps/$app/.git" ]; then
        if git -C "apps/$app" remote get-url origin >/dev/null 2>&1; then
            echo "Updating $app..."
            sync_existing_repo "$app"
        else
            echo "Skipping $app (no origin remote)"
        fi
    else
        echo "Skipping $app (not a git repository)"
    fi
done

echo ""
echo "=========================================="
echo "Building all apps..."
echo "=========================================="
bench build

echo ""
echo "=========================================="
echo "Restarting services..."
echo "=========================================="
bench restart

echo ""
echo "=========================================="
echo "Update completed successfully!"
echo "=========================================="
