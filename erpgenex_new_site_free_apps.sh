#!/usr/bin/env bash

set -euo pipefail

GREEN='\033[0;32m'
YELLOW='\033[1;33m'
RED='\033[0;31m'
NC='\033[0m'

ERPGENEX_ORG="${ERPGENEX_ORG:-https://github.com/ErpGenex}"
ERPGENEX_BRANCH="${ERPGENEX_BRANCH:-develop}"

APPS_ORDER=(
  omnexa_core
  omnexa_accounting
  omnexa_hr
  omnexa_projects_pm
  omnexa_einvoice
  omnexa_customer_core
  omnexa_fixed_assets
  omnexa_experience
  omnexa_setup_intelligence
  omnexa_intelligence_core
  erpgenex_theme_0426
)

read -rp "Site name (example: erp.example.com): " SITE_NAME
if [[ -z "${SITE_NAME}" ]]; then
  echo -e "${RED}Site name is required.${NC}"
  exit 1
fi

read -rsp "MariaDB root password: " DB_ROOT_PASSWORD
echo
read -rsp "Admin password for ${SITE_NAME}: " ADMIN_PASSWORD
echo

echo -e "${YELLOW}Checking bench context...${NC}"
if [[ ! -d "sites" || ! -d "apps" ]]; then
  echo -e "${RED}Run this script from your bench root (folder containing apps/ and sites/).${NC}"
  exit 1
fi

echo -e "${YELLOW}Ensuring free ErpGenex apps exist under apps/...${NC}"
for app in "${APPS_ORDER[@]}"; do
  if [[ -d "apps/${app}" ]]; then
    echo -e "${GREEN}✓ ${app} already exists${NC}"
    continue
  fi

  repo_url="${ERPGENEX_ORG}/${app}.git"
  echo -e "${YELLOW}→ bench get-app ${repo_url} --branch ${ERPGENEX_BRANCH}${NC}"
  bench get-app "${repo_url}" --branch "${ERPGENEX_BRANCH}"
done

if [[ -d "sites/${SITE_NAME}" ]]; then
  echo -e "${YELLOW}Site ${SITE_NAME} already exists. Skipping new-site.${NC}"
else
  echo -e "${YELLOW}Creating new site ${SITE_NAME}...${NC}"
  bench new-site "${SITE_NAME}" \
    --db-root-password "${DB_ROOT_PASSWORD}" \
    --admin-password "${ADMIN_PASSWORD}"
fi

echo -e "${YELLOW}Setting omnexa_platform=erpgenex...${NC}"
bench --site "${SITE_NAME}" set-config omnexa_platform erpgenex

if bench --site "${SITE_NAME}" list-apps 2>/dev/null | rg -x "erpnext" >/dev/null; then
  echo -e "${YELLOW}ERPNext detected on site. Uninstalling...${NC}"
  bench --site "${SITE_NAME}" uninstall-app erpnext --yes --no-backup || true
fi

echo -e "${YELLOW}Installing free apps in dependency order...${NC}"
for app in "${APPS_ORDER[@]}"; do
  if bench --site "${SITE_NAME}" list-apps 2>/dev/null | rg -x "${app}" >/dev/null; then
    echo -e "${GREEN}✓ ${app} already installed on ${SITE_NAME}${NC}"
    continue
  fi

  echo -e "${YELLOW}→ bench --site ${SITE_NAME} install-app ${app}${NC}"
  bench --site "${SITE_NAME}" install-app "${app}"
done

echo -e "${YELLOW}Running migrate/build/clear-cache...${NC}"
bench --site "${SITE_NAME}" migrate
bench build
bench --site "${SITE_NAME}" clear-cache

echo -e "${GREEN}Done. ErpGenex free apps installed on ${SITE_NAME}.${NC}"
echo -e "${GREEN}Check installed apps:${NC} bench --site ${SITE_NAME} list-apps"
