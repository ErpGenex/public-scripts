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

### Update external server from GitHub

Pull every app in the [ErpGenex](https://github.com/ErpGenex/) organization, then build, migrate, clear cache, and restart bench.

```bash
cd /home/frappeuser/frappe-bench

# 1) Refresh public-scripts (once, or when scripts change)
git -C public-scripts pull origin main || git clone https://github.com/ErpGenex/public-scripts.git public-scripts

# 2) Set your site + GitHub token (read access to org repos)
export BENCH_DIR=/home/frappeuser/frappe-bench
export BENCH_SITE=erpgenex.local.site
export GITHUB_ORG=ErpGenex
export GITHUB_TOKEN=ghp_xxxx

# 3) Full update
bash public-scripts/update_external_server.sh
```

Useful flags:

```bash
# Apps only — no build/migrate/restart
bash public-scripts/clone_all_apps.sh --apps-only

# List repos discovered from GitHub
GITHUB_TOKEN=ghp_xxx bash public-scripts/clone_all_apps.sh --list-only

# Skip restart (e.g. run nginx manually after)
bash public-scripts/clone_all_apps.sh --skip-restart
```

After update, if the site uses nginx on port 88:

```bash
sudo nginx -t && sudo systemctl start nginx   # or reload if already running
```
