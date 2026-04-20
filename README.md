## ErpGenex public scripts

This repository contains public installation / provisioning scripts for ErpGenex.

### Scripts

- `erpgenex_full_installer.sh`
  - Full bench install flow (Frappe + ErpGenex option).
- `erpgenex_new_site_free_apps.sh`
  - Create a new site then install all free ErpGenex apps in the required order.

### Usage

Run from your bench root (the folder that contains `apps/` and `sites/`).

```bash
bash erpgenex_new_site_free_apps.sh
```

Optional overrides:

```bash
ERPGENEX_ORG=https://github.com/ErpGenex ERPGENEX_BRANCH=develop bash erpgenex_new_site_free_apps.sh
```
