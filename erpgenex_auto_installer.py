#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
ERPGenex Auto Installer — bare-metal Ubuntu server → running ERPGenex site.

Runs ON the target server as root. Fully unattended.

Usage:
    python3 erpgenex_auto_installer.py --github-token <TOKEN>

Only the GitHub token is required. Everything else is auto-generated
(passwords, site name defaults) and printed at the end.

Requirements: Ubuntu 22.04/24.04 (or Debian 12+), Python 3.8+, internet access.
"""

import argparse
import glob
import json
import os
import re
import secrets
import shlex
import shutil
import string
import subprocess
import sys
import time
import urllib.request

# ─────────────────────────────────────────────────────────────────────────────
# CONFIG
# ─────────────────────────────────────────────────────────────────────────────

ORG = "https://github.com/ErpGenex"
BRANCH = "main"
FRAPPE_BRANCH = "version-15"
FRAPPE_FORK = "https://github.com/ErpGenex/frappe.git"

# Core stack — same order as omnexa_core REQUIRED_SITE_APPS / installer script
CORE_APPS = [
    "omnexa_core",
    "omnexa_accounting",
    "omnexa_backup",
    "omnexa_customer_core",
    "omnexa_einvoice",
    "omnexa_experience",
    "erpgenex_maintenance_core",  # private repo — required by omnexa_fixed_assets
    "omnexa_fixed_assets",
    "omnexa_hr",
    "omnexa_intelligence_core",
    "omnexa_projects_pm",
    "omnexa_construction",  # provides BOQ Item/WBS — core doctypes link to it
    "omnexa_ai_employee",
    "omnexa_statutory_audit",
    "omnexa_theme_manager",
    "omnexa_user_academy",
    "omnexa_n8n_bridge",
    "omnexa_setup_intelligence",
    "erpgenex_theme_0426",
]

BENCH_USER = "frappeuser"
BENCH_DIRNAME = "frappe-bench"
MYSQL_ADMIN_USER = "erpgenex"

# Default company created during finalize_site (headless installs skip the
# setup wizard). Overridable via CLI args in main().
COMPANY_NAME = "ERPGenex"
COMPANY_ABBR = "EG"
COMPANY_CURRENCY = "EGP"
COMPANY_COUNTRY = "Egypt"

# ─────────────────────────────────────────────────────────────────────────────
# LOGGING / SHELL HELPERS
# ─────────────────────────────────────────────────────────────────────────────

C = {"g": "\033[32m", "y": "\033[33m", "r": "\033[31m", "b": "\033[34m", "n": "\033[0m"}
_step = 0


def log(msg, color="n"):
    print(f"{C.get(color,'')}{msg}{C['n']}", flush=True)


def step(title):
    global _step
    _step += 1
    log(f"\n{'='*70}\n  STEP {_step}: {title}\n{'='*70}", "b")


def run(cmd, user=None, check=True, capture=False, cwd=None):
    """Run shell command. If user given, run as that user via runuser
    from THEIR home dir (avoids permission surprises like /root/apps)."""
    if user and user != "root":
        workdir = cwd or f"/home/{user}"
        # Never allow interactive credential prompts — private repos without
        # a token must FAIL FAST, not hang the unattended installer.
        inner = (f"export GIT_TERMINAL_PROMPT=0 GIT_ASKPASS=/bin/false; "
                 f"cd {shlex.quote(workdir)} && {cmd}")
        cmd = f"runuser -u {user} -- bash -lc {shlex.quote(inner)}"
    log(f"  $ {cmd if len(cmd) < 160 else cmd[:160]+'...'}", "n")
    kw = dict(shell=True, executable="/bin/bash")
    if capture:
        kw.update(stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        p = subprocess.run(cmd, **kw)
        out = p.stdout or ""
        if check and p.returncode != 0:
            log(out[-3000:], "r")
            raise SystemExit(f"Command failed (rc={p.returncode}): {cmd[:120]}")
        return p.returncode, out
    p = subprocess.run(cmd, shell=True, executable="/bin/bash")
    if check and p.returncode != 0:
        raise SystemExit(f"Command failed (rc={p.returncode}): {cmd[:120]}")
    return p.returncode


def run_soft(cmd, user=None, cwd=None):
    """Run command, never abort — returns True only on rc==0."""
    return run(cmd, user=user, check=False, cwd=cwd) == 0


def gen_password(n=20):
    """Frappe-friendly password: letters+digits, no ambiguous chars."""
    alphabet = string.ascii_letters + string.digits
    return "".join(secrets.choice(alphabet) for _ in range(n))


# ─────────────────────────────────────────────────────────────────────────────
# PRE-FLIGHT
# ─────────────────────────────────────────────────────────────────────────────

def detect_os():
    """Return (name, version) — works on Ubuntu AND Debian, with or without lsb_release."""
    try:
        out = subprocess.run(["lsb_release", "-is"], capture_output=True, text=True).stdout.strip()
        ver = subprocess.run(["lsb_release", "-rs"], capture_output=True, text=True).stdout.strip()
        if out:
            return out, ver
    except FileNotFoundError:
        pass
    # Fallback: /etc/os-release (always present on modern distros)
    name = ver = ""
    try:
        for line in open("/etc/os-release"):
            if line.startswith("ID_LIKE=") or line.startswith("ID="):
                k, _, v = line.strip().partition("=")
                v = v.strip('"')
                if k == "ID":
                    name = v.capitalize()
                elif not name:
                    name = v.capitalize()
            if line.startswith("VERSION_ID="):
                ver = line.split("=", 1)[1].strip('"')
    except Exception:
        pass
    return name, ver


def preflight():
    step("Pre-flight checks")
    if os.geteuid() != 0:
        sys.exit("ERROR: must run as root (sudo python3 ...)")
    if not sys.platform.startswith("linux"):
        sys.exit("ERROR: Linux only")
    os_name, os_ver = detect_os()
    if os_name not in ("Ubuntu", "Debian"):
        log(f"WARNING: OS '{os_name}' not officially supported (Ubuntu/Debian expected)", "y")
    log(f"OS: {os_name} {os_ver} | arch: {os.uname().machine}", "g")

    # Python >= 3.10 required for Frappe v15 (Debian 12 ships 3.11 — OK)
    pv = sys.version_info
    if (pv.major, pv.minor) < (3, 10):
        sys.exit(f"ERROR: Python {pv.major}.{pv.minor} too old — Frappe v15 needs >= 3.10")

    # Resources sanity check (warnings only)
    try:
        disk = os.statvfs("/")
        free_gb = (disk.f_bavail * disk.f_frsize) / 1e9
        if free_gb < 15:
            log(f"WARNING: only {free_gb:.0f}GB free disk — installation needs ~10GB+", "y")
        mem = open("/proc/meminfo").read()
        mb = int([l.split()[1] for l in mem.splitlines() if l.startswith("MemTotal")][0]) // 1024
        if mb < 4000:
            log(f"WARNING: only {mb}MB RAM — build/migrate will be very slow", "y")
    except Exception:
        pass


def ensure_user():
    step(f"Ensure bench user '{BENCH_USER}'")
    if shutil.which("id") and subprocess.run(
        ["id", "-u", BENCH_USER], capture_output=True
    ).returncode != 0:
        run(f"useradd -m -s /bin/bash {BENCH_USER}")
    run(f"mkdir -p /home/{BENCH_USER} && chown {BENCH_USER}:{BENCH_USER} /home/{BENCH_USER}")
    # NOPASSWD sudo so `bench setup production` (which calls sudo internally) works
    run(f"echo '{BENCH_USER} ALL=(ALL) NOPASSWD:ALL' > /etc/sudoers.d/{BENCH_USER}")
    run("chmod 440 /etc/sudoers.d/" + BENCH_USER)
    log(f"User {BENCH_USER} ready (passwordless sudo enabled)", "g")


# ─────────────────────────────────────────────────────────────────────────────
# SYSTEM PACKAGES
# ─────────────────────────────────────────────────────────────────────────────

def install_base_packages():
    step("System packages (apt)")
    run("apt-get update -y")
    run("DEBIAN_FRONTEND=noninteractive apt-get install -y software-properties-common lsb-release "
        "git curl wget ca-certificates build-essential pkg-config "
        "python3 python3-dev python3-venv python3-pip python3-setuptools "
        "redis-server supervisor nginx mariadb-server mariadb-client "
        "default-libmysqlclient-dev libffi-dev libssl-dev "
        "fontconfig libxrender1 xfonts-75dpi xfonts-base xvfb")
    run("systemctl enable --now mariadb redis-server supervisor nginx 2>/dev/null || "
        "systemctl enable --now mysql redis-server supervisor nginx 2>/dev/null || true")
    log("Base packages installed", "g")


BENCH_REDIS_PORTS = (11000, 12000, 13000)


def _redis_ping(port):
    try:
        r = subprocess.run(["redis-cli", "-p", str(port), "PING"],
                           capture_output=True, text=True, timeout=5)
        return r.stdout.strip() == "PONG"
    except Exception:
        return False


def _redis_pid(port):
    try:
        out = subprocess.run(["redis-cli", "-p", str(port), "INFO", "server"],
                             capture_output=True, text=True, timeout=5).stdout
        for line in out.splitlines():
            if line.startswith("process_id:"):
                return int(line.split(":", 1)[1])
    except Exception:
        pass
    return None


def _cwd_deleted(pid):
    try:
        return "(deleted)" in os.readlink(f"/proc/{pid}/cwd")
    except OSError:
        return False


def _bench_redis_confs(bdir):
    """Return {port: (conf_path, rdb_dir)} from config/redis_*.conf."""
    result = {}
    for conf in sorted(glob.glob(os.path.join(bdir, "config", "redis_*.conf"))):
        port = rdir = None
        try:
            for line in open(conf):
                line = line.strip()
                if line.startswith("port "):
                    port = line.split(None, 1)[1]
                elif line.startswith("dir "):
                    rdir = line.split(None, 1)[1]
        except OSError:
            continue
        if port:
            result[port] = (conf, rdir)
    return result


def _start_bench_redis(conf, bdir):
    run(f"runuser -u {BENCH_USER} -- bash -lc "
        f"'cd {shlex.quote(bdir)} && redis-server {shlex.quote(conf)} --daemonize yes'",
        check=False)


def ensure_bench_redis(bdir):
    """Repair the bench's OWN redis instances (ports from config/redis_*.conf).

    `bench build`/`new-site`/`install-app`/`migrate` all connect to these —
    NOT the system redis on 6379. A stale process whose working directory was
    deleted can never persist → MISCONF → every bench command dies. Since
    `dir` is a protected config in Redis 7, the only real fix is killing the
    orphan and starting a fresh daemon with the bench conf.
    """
    if not os.path.isdir(os.path.join(bdir, "config")):
        return
    step("Ensure bench Redis instances can persist snapshots")
    confs = _bench_redis_confs(bdir)
    for port, (conf, rdir) in confs.items():
        if rdir:
            run(f"mkdir -p {shlex.quote(rdir)} && chown -R {BENCH_USER}:{BENCH_USER} {shlex.quote(rdir)}")
        if not _redis_ping(port):
            # Not running — bench needs it NOW for builds/migrate (supervisor
            # only takes over at `bench setup production`, which shuts these down).
            log(f"  redis :{port} not running — starting {os.path.basename(conf)}", "y")
            _start_bench_redis(conf, bdir)
            time.sleep(1)
        if not _redis_ping(port):
            log(f"  WARNING: could not start redis :{port}", "r")
            continue
        if _redis_bgsave_ok(port):
            log(f"  redis :{port} persistence OK", "g")
            continue
        # Runtime dir fix (works only when dir isn't protected / process is healthy)
        if rdir:
            subprocess.run(["redis-cli", "-p", port, "CONFIG", "SET", "dir", rdir],
                           capture_output=True, timeout=5)
        if _redis_bgsave_ok(port):
            log(f"  redis :{port} persistence repaired (dir fix)", "g")
            continue
        free_disk_space()
        if _redis_bgsave_ok(port):
            log(f"  redis :{port} persistence repaired (disk cleanup)", "g")
            continue
        # Stale/orphaned process (deleted cwd, old bench) — restart fresh.
        # This is the ONLY reliable fix: `dir` is protected against CONFIG SET.
        log(f"  redis :{port} cannot persist — restarting with bench config", "y")
        subprocess.run(["redis-cli", "-p", port, "SHUTDOWN", "NOSAVE"],
                       capture_output=True, timeout=5)
        time.sleep(1)
        _start_bench_redis(conf, bdir)
        time.sleep(1)
        if _redis_ping(port) and _redis_bgsave_ok(port):
            log(f"  redis :{port} persistence repaired (fresh daemon)", "g")
            continue
        # Last resort: keep writes enabled so builds/migrate are not blocked
        subprocess.run(["redis-cli", "-p", port, "CONFIG", "SET",
                        "stop-writes-on-bgsave-error", "no"], capture_output=True, timeout=5)
        body = open(conf).read() if os.path.exists(conf) else ""
        if "stop-writes-on-bgsave-error" not in body:
            run(f"echo 'stop-writes-on-bgsave-error no' >> {shlex.quote(conf)}", check=False)
        log(f"  WARNING: redis :{port} still cannot persist — writes enabled; check disk space", "y")
    # Orphan sweep: bench ports NOT covered by this bench's confs but held by
    # a redis whose cwd was deleted (leftovers from an older bench).
    for port in BENCH_REDIS_PORTS:
        if port in confs:
            continue
        pid = _redis_pid(port)
        if pid and _cwd_deleted(pid):
            log(f"  killing orphaned redis :{port} (pid {pid}, deleted cwd)", "y")
            subprocess.run(["redis-cli", "-p", str(port), "SHUTDOWN", "NOSAVE"],
                           capture_output=True, timeout=5)


def clean_stale_symlinks():
    """Remove dangling symlinks left behind by deleted benches.

    A dead /etc/nginx/conf.d/*.conf symlink makes `nginx -t` fail and kills
    `bench setup production`. Only DANGLING symlinks are removed — real
    configs and live links are untouched.
    """
    removed = 0
    for d in ("/etc/nginx/conf.d", "/etc/nginx/sites-enabled", "/etc/supervisor/conf.d"):
        if not os.path.isdir(d):
            continue
        for name in os.listdir(d):
            p = os.path.join(d, name)
            if os.path.islink(p) and not os.path.exists(p):
                os.remove(p)
                removed += 1
                log(f"  removed dangling symlink {p}", "y")
    if removed:
        log(f"Cleaned {removed} stale symlinks", "g")


def install_node():
    step("Node.js 20 + Yarn")
    need_install = True
    if shutil.which("node"):
        v = subprocess.run(["node", "-v"], capture_output=True, text=True).stdout.strip()
        try:
            major = int(v.lstrip("v").split(".")[0])
            if major >= 18:
                log(f"node already installed: {v}", "g")
                need_install = False
            else:
                log(f"node {v} too old (<18) — installing Node 20", "y")
        except Exception:
            pass
    if need_install:
        run("curl -fsSL https://deb.nodesource.com/setup_20.x | bash -")
        run("DEBIAN_FRONTEND=noninteractive apt-get install -y nodejs")
    if not shutil.which("yarn"):
        run("npm install -g yarn@1.22.19")
    log(f"node: $(node -v), yarn: $(yarn -v)", "g")


def install_wkhtmltopdf():
    step("wkhtmltopdf (PDF printing)")
    arch = "amd64" if os.uname().machine == "x86_64" else "arm64"
    deb = f"/tmp/wkhtmltox_0.12.6.1-2.jammy_{arch}.deb"
    url = f"https://github.com/wkhtmltopdf/packaging/releases/download/0.12.6.1-2/wkhtmltox_0.12.6.1-2.jammy_{arch}.deb"
    try:
        urllib.request.urlretrieve(url, deb)
        run(f"dpkg -i {deb} || true")
        run("cp /usr/local/bin/wkhtmlto* /usr/bin/ 2>/dev/null || true")
        run("chmod a+x /usr/bin/wk* 2>/dev/null || true")
        run("DEBIAN_FRONTEND=noninteractive apt-get install -f -y")
        log("wkhtmltopdf installed", "g")
    except Exception as e:
        log(f"wkhtmltopdf skipped (non-fatal): {e}", "y")


# ─────────────────────────────────────────────────────────────────────────────
# MARIADB
# ─────────────────────────────────────────────────────────────────────────────

def mysql_exec(sql):
    """Run SQL as a privileged MySQL/MariaDB user.

    Handles three real-world states:
      1. fresh server  → root via unix_socket works
      2. hardened db   → /etc/mysql/debian.cnf maintenance account works
      3. unknown root password → reset root to unix_socket via
         skip-grant-tables (data is NOT touched, only root auth)
    """
    if subprocess.run(["mysql", "-e", "SELECT 1"], capture_output=True).returncode == 0:
        run(f"mysql -e {shlex.quote(sql)}")
        return

    # 2) debian-sys-maint — credentials may be STALE on re-imaged servers,
    #    so verify with SELECT 1 first and fall through on failure
    if os.path.exists("/etc/mysql/debian.cnf"):
        log("root socket auth unavailable — trying debian-sys-maint credentials", "y")
        rc, _ = run("mysql --defaults-file=/etc/mysql/debian.cnf -e 'SELECT 1'",
                    capture=True, check=False)
        if rc == 0:
            run(f"mysql --defaults-file=/etc/mysql/debian.cnf -e {shlex.quote(sql)}")
            return
        log("debian-sys-maint credentials rejected — falling back to recovery", "y")

    # 3) unknown/stale root password → reset root to unix_socket
    log("Resetting MariaDB root auth via skip-grant-tables (data untouched)", "y")
    run("systemctl stop mariadb.socket mariadb 2>/dev/null || "
        "systemctl stop mysql mysql.socket 2>/dev/null || "
        "service mariadb stop 2>/dev/null || service mysql stop 2>/dev/null || true")
    subprocess.Popen(
        "(mariadbd-safe --skip-grant-tables || mysqld_safe --skip-grant-tables) "
        ">/tmp/mariadb-safe.log 2>&1",
        shell=True, executable="/bin/bash",
    )
    for _ in range(30):
        if subprocess.run(["mysqladmin", "ping"], capture_output=True).returncode == 0:
            break
        time.sleep(2)
    else:
        raise SystemExit("Could not start mariadbd-safe --skip-grant-tables")

    recovery = (
        "FLUSH PRIVILEGES;"
        "CREATE USER IF NOT EXISTS 'root'@'localhost' IDENTIFIED VIA unix_socket;"
        "ALTER USER 'root'@'localhost' IDENTIFIED VIA unix_socket;"
        "GRANT ALL PRIVILEGES ON *.* TO 'root'@'localhost' WITH GRANT OPTION;"
        "FLUSH PRIVILEGES;"
    )
    run(f"mysql -e {shlex.quote(recovery)}")
    run("mysqladmin shutdown 2>/dev/null || pkill -f mariadbd-safe || true")
    time.sleep(3)
    run("systemctl start mariadb.socket mariadb 2>/dev/null || "
        "systemctl start mysql mysql.socket 2>/dev/null || "
        "systemctl start mariadb 2>/dev/null || "
        "service mariadb start 2>/dev/null || service mysql start 2>/dev/null || true")
    for _ in range(30):
        if subprocess.run(["mysql", "-e", "SELECT 1"], capture_output=True).returncode == 0:
            break
        time.sleep(2)
    run(f"mysql -e {shlex.quote(sql)}")


def setup_mariadb(dbpass):
    step("MariaDB admin user")
    # Wait for socket
    for _ in range(30):
        if subprocess.run(["mysqladmin", "ping"], capture_output=True).returncode == 0:
            break
        time.sleep(2)
    sql = (
        f"CREATE USER IF NOT EXISTS '{MYSQL_ADMIN_USER}'@'localhost';"
        f"CREATE USER IF NOT EXISTS '{MYSQL_ADMIN_USER}'@'127.0.0.1';"
        f"CREATE USER IF NOT EXISTS '{MYSQL_ADMIN_USER}'@'%';"
        # ALTER (not just CREATE IF NOT EXISTS) so re-runs always sync the
        # password to the one generated this run — user is only a
        # site-creation admin, existing site DB users are unaffected.
        f"ALTER USER '{MYSQL_ADMIN_USER}'@'localhost' IDENTIFIED BY '{dbpass}';"
        f"ALTER USER '{MYSQL_ADMIN_USER}'@'127.0.0.1' IDENTIFIED BY '{dbpass}';"
        f"ALTER USER '{MYSQL_ADMIN_USER}'@'%' IDENTIFIED BY '{dbpass}';"
        f"GRANT ALL PRIVILEGES ON *.* TO '{MYSQL_ADMIN_USER}'@'localhost' WITH GRANT OPTION;"
        f"GRANT ALL PRIVILEGES ON *.* TO '{MYSQL_ADMIN_USER}'@'127.0.0.1' WITH GRANT OPTION;"
        f"GRANT ALL PRIVILEGES ON *.* TO '{MYSQL_ADMIN_USER}'@'%' WITH GRANT OPTION;"
        "FLUSH PRIVILEGES;"
    )
    # root via unix_socket on fresh servers; debian-sys-maint or
    # skip-grant-tables recovery on servers with an existing/hardened DB
    mysql_exec(sql)
    # utf8mb4 defaults
    run("bash -c \"grep -q character-set-server /etc/mysql/my.cnf || cat >> /etc/mysql/my.cnf <<'EOF'\n"
        "[mysqld]\ncharacter-set-server = utf8mb4\ncollation-server = utf8mb4_unicode_ci\n"
        "[mysql]\ndefault-character-set = utf8mb4\nEOF\"")
    run("systemctl restart mariadb")
    run(f"mysql -u {MYSQL_ADMIN_USER} -p{dbpass} -e 'SELECT 1'", check=True)
    log(f"MariaDB admin user '{MYSQL_ADMIN_USER}' ready", "g")


# ─────────────────────────────────────────────────────────────────────────────
# BENCH + FRAPPE FORK
# ─────────────────────────────────────────────────────────────────────────────

def setup_git_token(token):
    step("GitHub token → git credentials (frappeuser)")
    if not token:
        log("No token provided — public repos only. Private apps will be skipped.", "y")
        return
    home = f"/home/{BENCH_USER}"
    run(f"mkdir -p {home}/.config", user=BENCH_USER)
    cred = f"https://x-access-token:{token}@github.com"
    run(f"git config --global credential.helper store", user=BENCH_USER)
    run(f"printf '%s\\n' {shlex.quote(cred)} > {home}/.git-credentials && "
        f"chmod 600 {home}/.git-credentials && chown {BENCH_USER}:{BENCH_USER} {home}/.git-credentials",
        user=BENCH_USER)
    log("Git credentials configured", "g")


def install_bench():
    step("Install bench CLI")
    # pipx preferred (PEP-668 safe on Ubuntu 24.04); fallback pip
    if not run_soft("runuser -u frappeuser -- bash -lc 'command -v bench'"):
        if not shutil.which("pipx"):
            run("apt-get install -y pipx")
        run("runuser -u frappeuser -- bash -lc 'pipx install frappe-bench && pipx ensurepath'", user=None)
        # ensure bench on PATH for login shells
        run(f"ln -sf /home/{BENCH_USER}/.local/bin/bench /usr/local/bin/bench")
    rc, out = run("runuser -u frappeuser -- bash -lc 'bench --version'", capture=True, check=False)
    if rc != 0:
        # last resort: system pip
        run("pip3 install --break-system-packages frappe-bench 2>/dev/null || pip3 install frappe-bench")
    log("bench installed", "g")


def bench_init():
    step(f"bench init ({BENCH_DIRNAME}, frappe {FRAPPE_BRANCH}, skip-assets)")
    bdir = f"/home/{BENCH_USER}/{BENCH_DIRNAME}"
    if os.path.isdir(bdir):
        log(f"{bdir} already exists — skipping bench init", "y")
        return
    # --skip-assets speeds init; assets are built later by `bench build`.
    # Fall back to a plain init if this bench version lacks the flag.
    if not run_soft(f"bench init {BENCH_DIRNAME} --version {FRAPPE_BRANCH} --skip-assets",
                    user=BENCH_USER):
        run(f"bench init {BENCH_DIRNAME} --version {FRAPPE_BRANCH}", user=BENCH_USER)
    # Point apps/frappe at the ErpGenex fork (origin may not exist on fresh clone)
    frappe_dir = f"{bdir}/apps/frappe"
    cmd = (
        f"cd {frappe_dir} && "
        f"{{ git remote get-url origin >/dev/null 2>&1 && "
        f"git remote set-url origin {FRAPPE_FORK} || "
        f"git remote add origin {FRAPPE_FORK}; }} && "
        f"git fetch origin {FRAPPE_BRANCH} --quiet && "
        f"git reset --hard origin/{FRAPPE_BRANCH} --quiet"
    )
    if run_soft(cmd, user=BENCH_USER):
        log("apps/frappe → ErpGenex fork", "g")
    else:
        log("WARNING: could not switch frappe to ErpGenex fork — keeping upstream", "y")


def get_apps():
    step("bench get-app — core apps from GitHub")
    bdir = f"/home/{BENCH_USER}/{BENCH_DIRNAME}"
    for app in CORE_APPS:
        app_path = f"{bdir}/apps/{app}"
        if os.path.isdir(app_path):
            # A previous run may have cloned but failed before pip install
            # (e.g. the Redis MISCONF build failure) — make sure it's importable.
            log(f"  ✓ {app} already present — ensuring editable install", "g")
            run_soft(f"env/bin/python -m pip install -e apps/{app} --quiet",
                     user=BENCH_USER, cwd=bdir)
            continue
        url = f"{ORG}/{app}.git"
        ok = run_soft(f"bench get-app {url} --branch {BRANCH}", user=BENCH_USER, cwd=bdir)
        if not ok:
            log(f"  ✗ get-app failed: {app} (continuing)", "r")
    log("App fetch done", "g")


def _redis_bgsave_ok(port, timeout=15):
    """Force an RDB snapshot on redis :port and verify it succeeds."""
    subprocess.run(["redis-cli", "-p", port, "BGSAVE"], capture_output=True, timeout=10)
    deadline = time.time() + timeout
    while time.time() < deadline:
        time.sleep(1)
        info = subprocess.run(["redis-cli", "-p", port, "INFO", "persistence"],
                              capture_output=True, text=True, timeout=10).stdout
        if "rdb_bgsave_in_progress:0" in info:
            return "rdb_last_bgsave_status:ok" in info
    return False


def free_disk_space():
    """Best-effort cleanup when Redis can't persist (usually a full disk)."""
    log("Freeing disk space (apt cache, journals, user caches)...", "y")
    run("apt-get clean", check=False)
    run("journalctl --vacuum-size=100M", check=False)
    run(f"rm -rf /root/.cache /home/{BENCH_USER}/.cache /tmp/installer* 2>/dev/null || true", check=False)
    run("apt-get autoremove -y", check=False)


# ─────────────────────────────────────────────────────────────────────────────
# BENCH ENV REPAIR (copied/broken venvs, missing .pth, apps.txt drift)
# ─────────────────────────────────────────────────────────────────────────────

def repair_bench_env():
    """Make an existing bench env point at THIS bench's apps.

    Handles the real-world case where env/ was copied from another bench:
    every app .pth then resolves to the WRONG apps/ directory (this exact
    bug broke app installs on a production server). Also creates missing
    .pth entries for apps cloned manually and syncs sites/apps.txt.
    """
    step("Verify bench env → apps paths")
    bdir = f"/home/{BENCH_USER}/{BENCH_DIRNAME}"
    env = f"{bdir}/env"
    sps = glob.glob(f"{env}/lib/python*/site-packages")
    if not sps:
        log("  no env/site-packages yet — nothing to repair", "g")
        return
    sp = sps[0]
    correct_prefix = f"/home/{BENCH_USER}/{BENCH_DIRNAME}/apps/"
    changed = created = 0

    # 1) Rewrite .pth files that point at a DIFFERENT bench's apps dir
    for pth in glob.glob(f"{sp}/*.pth"):
        try:
            content = open(pth, encoding="utf-8").read()
        except Exception:
            continue
        if "/apps/" not in content:
            continue
        # normalize: any /home/<user>/<bench>/apps/ → ours
        new = re.sub(r"/home/[^/\s]+/[^/\s]+/apps/", correct_prefix, content)
        if new != content:
            open(pth, "w", encoding="utf-8").write(new)
            changed += 1
            log(f"  fixed path: {os.path.basename(pth)}", "y")

    # 2) Ensure every app in apps/ has a .pth entry
    apps_dir = f"{bdir}/apps"
    for app in sorted(os.listdir(apps_dir)) if os.path.isdir(apps_dir) else []:
        app_path = f"{apps_dir}/{app}"
        if not os.path.isdir(app_path) or app in ("frappe",):
            continue
        pth = f"{sp}/{app}.pth"
        if os.path.exists(pth):
            content = open(pth, encoding="utf-8").read()
            if correct_prefix + app not in content:
                open(pth, "w", encoding="utf-8").write(correct_prefix + app + "\n")
                changed += 1
        else:
            open(pth, "w", encoding="utf-8").write(correct_prefix + app + "\n")
            created += 1
            log(f"  created .pth: {app}", "y")
    # frappe too (it has its own .pth convention)
    frappe_pth = f"{sp}/frappe.pth"
    if not os.path.exists(frappe_pth):
        open(frappe_pth, "w", encoding="utf-8").write(correct_prefix + "frappe\n")
        created += 1

    # 3) Sync sites/apps.txt with apps/ dirs
    apps_txt = f"{bdir}/sites/apps.txt"
    if os.path.exists(apps_txt):
        existing = set(open(apps_txt).read().split())
        missing = [a for a in os.listdir(apps_dir)
                   if os.path.isdir(f"{apps_dir}/{a}") and a not in existing]
        if missing:
            with open(apps_txt, "a") as f:
                for a in missing:
                    f.write(a + "\n")
            log(f"  apps.txt += {missing}", "y")

    log(f"env repair done ({changed} fixed, {created} created)", "g")


# ─────────────────────────────────────────────────────────────────────────────
# KNOWN REPO FIX (pipeline_lead.py truncated upstream — remove when fixed)
# ─────────────────────────────────────────────────────────────────────────────

def fix_known_repo_bugs():
    step("Scan apps for Python syntax errors + apply known fixes")
    apps_dir = f"/home/{BENCH_USER}/{BENCH_DIRNAME}/apps"
    bad = []
    for root, _, files in os.walk(apps_dir):
        if "node_modules" in root:
            continue
        for fn in files:
            if fn.endswith(".py"):
                p = os.path.join(root, fn)
                try:
                    compile(open(p, encoding="utf-8").read(), p, "exec")
                except SyntaxError as e:
                    bad.append((p, str(e)))
    for p, e in bad:
        log(f"  syntax error: {p} — {e}", "r")
        # Known upstream bug: pipeline_lead.py validate() truncated, needs `pass`
        if p.endswith("doctype/pipeline_lead/pipeline_lead.py"):
            src = open(p, encoding="utf-8").read()
            if "no company-equality check" in src and "\t\tpass" not in src:
                if not src.endswith("\n"):
                    src += "\n"
                src += "\t\tpass\n"
                open(p, "w", encoding="utf-8").write(src)
                log("  → patched: appended 'pass' to validate()", "g")
    if not bad:
        log("  no syntax errors found", "g")


# ─────────────────────────────────────────────────────────────────────────────
# SITE + APPS
# ─────────────────────────────────────────────────────────────────────────────

def _mysql_scalar(sql):
    """Run a read query as privileged mysql; return stdout or None."""
    for prefix in (["mysql"], ["mysql", "--defaults-file=/etc/mysql/debian.cnf"]):
        try:
            p = subprocess.run(prefix + ["-N", "-e", sql],
                               capture_output=True, text=True, timeout=15)
            if p.returncode == 0:
                return p.stdout.strip()
        except Exception:
            continue
    return None


def sync_site_db_credentials(site, admin_pass, dbpass):
    """Ensure the site's MySQL user password matches site_config.json.

    A previous aborted `bench new-site` can leave the DB user with a stale
    password (CREATE USER IF NOT EXISTS never updates it) → every bench
    command fails with 'Access denied'. We have admin access, so resync.
    """
    bdir = f"/home/{BENCH_USER}/{BENCH_DIRNAME}"
    cfg_path = f"{bdir}/sites/{site}/site_config.json"
    try:
        cfg = json.load(open(cfg_path))
    except Exception:
        return
    db_name, db_pass = cfg.get("db_name"), cfg.get("db_password")
    if not db_name or not db_pass:
        return
    probe = subprocess.run(
        ["mysql", f"-u{db_name}", f"-p{db_pass}", "-e", "SELECT 1"],
        capture_output=True, timeout=15)
    if probe.returncode != 0:
        log(f"  site DB credentials mismatch — resyncing user '{db_name}'", "y")
        esc = db_pass.replace("'", "''")
        mysql_exec(
            f"CREATE USER IF NOT EXISTS '{db_name}'@'localhost';"
            f"CREATE USER IF NOT EXISTS '{db_name}'@'127.0.0.1';"
            f"ALTER USER '{db_name}'@'localhost' IDENTIFIED BY '{esc}';"
            f"ALTER USER '{db_name}'@'127.0.0.1' IDENTIFIED BY '{esc}';"
            f"GRANT ALL PRIVILEGES ON `{db_name}`.* TO '{db_name}'@'localhost';"
            f"GRANT ALL PRIVILEGES ON `{db_name}`.* TO '{db_name}'@'127.0.0.1';"
            "FLUSH PRIVILEGES;")
    # Does the database itself exist? If a previous run died before
    # setup_database, the schema is missing entirely.
    exists = _mysql_scalar(
        f"SELECT SCHEMA_NAME FROM information_schema.SCHEMATA "
        f"WHERE SCHEMA_NAME='{db_name}'")
    if exists == db_name:
        return
    if exists is None:
        log("  could not verify site database — leaving site dir untouched", "y")
        return
    log(f"  database '{db_name}' missing — site dir is a failed artifact", "y")
    bad = f"{bdir}/sites/{site}"
    os.rename(bad, f"{bad}.broken-{int(time.time())}")
    run(
        f"bench new-site {site} "
        f"--db-root-username {MYSQL_ADMIN_USER} --db-root-password {dbpass} "
        f"--admin-password {admin_pass}",
        user=BENCH_USER, cwd=bdir,
    )


def create_site(site, admin_pass, dbpass):
    step(f"Create site '{site}'")
    bdir = f"/home/{BENCH_USER}/{BENCH_DIRNAME}"
    site_dir = f"{bdir}/sites/{site}"
    if os.path.isdir(site_dir):
        log(f"Site {site} already exists — reusing it (admin password unchanged)", "y")
        sync_site_db_credentials(site, admin_pass, dbpass)
        run_soft(f"bench --site {site} set-config omnexa_platform erpgenex",
                 user=BENCH_USER, cwd=bdir)
        return
    run(
        f"bench new-site {site} "
        f"--db-root-username {MYSQL_ADMIN_USER} --db-root-password {dbpass} "
        f"--admin-password {admin_pass}",
        user=BENCH_USER, cwd=bdir,
    )
    sync_site_db_credentials(site, admin_pass, dbpass)
    run(f"bench --site {site} set-config omnexa_platform erpgenex", user=BENCH_USER, cwd=bdir)
    log("Site created", "g")


def install_site_apps(site):
    step("Install core apps on site (dependency order)")
    bdir = f"/home/{BENCH_USER}/{BENCH_DIRNAME}"
    # Skip apps already installed — makes re-runs clean and fast
    rc, out = run(f"bench --site {site} list-apps", user=BENCH_USER, cwd=bdir,
                  capture=True, check=False)
    installed = {l.split()[0] for l in out.splitlines() if l.strip()}
    # DB may contain apps whose code is missing (private repo, no token) —
    # migrate will crash on them, so warn loudly up front.
    for app in sorted(installed):
        if app != "frappe" and not os.path.isdir(f"{bdir}/apps/{app}"):
            log(f"  WARNING: '{app}' installed on site but code missing in apps/ "
                f"(private repo? needs --github-token) — migrate WILL fail", "r")
    # Redis must be healthy before heavy install writes — MISCONF here is
    # what left a half-installed app on a previous run.
    ensure_bench_redis(bdir)
    for app in CORE_APPS:
        if app in installed:
            log(f"  ✓ {app} already installed", "g")
            continue
        if not os.path.isdir(f"{bdir}/apps/{app}"):
            log(f"  skip {app} — not in apps/", "y")
            continue
        # Transient failures happen (e.g. Redis MISCONF mid-install leaves a
        # half-written Module Def). Retry twice, repairing redis between
        # attempts, before declaring the app failed.
        ok = False
        for attempt in range(3):
            if attempt:
                ensure_bench_redis(bdir)
                # A failed install-app leaves partial rows (observed:
                # tabModule Def) that make the retry die on duplicates.
                # Module Def rows are keyed by app_name — safe to clear.
                sql_file = f"/tmp/cleanup_{app}.sql"
                with open(sql_file, "w") as f:
                    f.write(f"delete from `tabModule Def` where app_name='{app}';\n")
                run_soft(f"bench --site {site} mariadb < {sql_file}",
                         user=BENCH_USER, cwd=bdir)
                time.sleep(5)
            ok = run_soft(f"bench --site {site} install-app {app}",
                          user=BENCH_USER, cwd=bdir)
            if ok:
                break
            log(f"  retry {app} ({attempt + 1}/3)", "y")
        log(f"  {'✓' if ok else '✗'} {app}", "g" if ok else "r")
    # Final gate: every core app must be installed or the site is broken.
    # Re-check instead of trusting install-app exit codes.
    rc, out = run(f"bench --site {site} list-apps", user=BENCH_USER, cwd=bdir,
                  capture=True, check=False)
    installed = {l.split()[0] for l in out.splitlines() if l.strip()}
    missing = [a for a in CORE_APPS
               if os.path.isdir(f"{bdir}/apps/{a}") and a not in installed]
    if missing:
        raise SystemExit(
            f"FATAL: core apps failed to install on {site}: {', '.join(missing)}\n"
            "Check /root/installer_rerun*.log and bench logs, fix the cause, "
            "then re-run the installer — it resumes where it stopped.")
    log("App installation pass complete", "g")


def finalize_site(site):
    step("migrate + build + cache")
    bdir = f"/home/{BENCH_USER}/{BENCH_DIRNAME}"
    run_soft(f"bench --site {site} migrate", user=BENCH_USER, cwd=bdir)
    # node is system-wide; bench build needs it on PATH (login shell has it)
    run_soft(f"bench build", user=BENCH_USER, cwd=bdir)
    run_soft(f"bench --site {site} clear-cache", user=BENCH_USER, cwd=bdir)
    # Without the setup-wizard UI, desktop:home_page stays "setup-wizard" while
    # setup_complete=1 — desk boot then bounces /app → setup-wizard → /app in
    # an infinite reload loop. The wizard itself sets this on completion.
    run_soft(
        f"bench --site {site} execute frappe.db.set_default "
        f"--kwargs '{{\"key\": \"desktop:home_page\", \"val\": \"workspace\"}}'",
        user=BENCH_USER, cwd=bdir)
    # The setup wizard normally creates the first Company; since installs run
    # headless, Settings → Company stays empty and nothing can transact.
    # Create a default company and make it the global default. `country` is a
    # Link to the Country doctype (plain name, e.g. "Egypt") and
    # enable_branches triggers omnexa_core's head-office Branch on insert.
    run_soft(
        f"bench --site {site} execute frappe.client.insert "
        f"--kwargs '{{\"doc\": {{\"doctype\": \"Company\", \"company_name\": \"{COMPANY_NAME}\", "
        f"\"abbr\": \"{COMPANY_ABBR}\", \"default_currency\": \"{COMPANY_CURRENCY}\", "
        f"\"country\": \"{COMPANY_COUNTRY}\", \"enable_branches\": 1}}}}'",
        user=BENCH_USER, cwd=bdir)
    run_soft(
        f"bench --site {site} execute frappe.db.set_default "
        f"--kwargs '{{\"key\": \"company\", \"val\": \"{COMPANY_ABBR}\"}}'",
        user=BENCH_USER, cwd=bdir)
    run_soft(f"bench --site {site} scheduler enable", user=BENCH_USER, cwd=bdir)
    run_soft(f"bench --site {site} scheduler resume", user=BENCH_USER, cwd=bdir)
    run_soft(f"bench --site {site} set-config enable_scheduler 1", user=BENCH_USER, cwd=bdir)
    # Workspace `content` JSON is built during app install/migrate and can end
    # up with section headers but no shortcut blocks (links land later or the
    # builder runs before they sync) — desk then renders empty sections.
    # omnexa_core ships a repair that rebuilds shortcuts+content from ws.links.
    run_soft(
        f"bench --site {site} execute "
        f"omnexa_core.omnexa_core.workspace_repair.repair_all_empty_public_workspaces "
        f"--kwargs '{{\"save\": True}}'",
        user=BENCH_USER, cwd=bdir)
    run_soft(f"bench --site {site} clear-cache", user=BENCH_USER, cwd=bdir)
    log("migrate/build/cache done", "g")


# ─────────────────────────────────────────────────────────────────────────────
# PRODUCTION (nginx + supervisor)
# ─────────────────────────────────────────────────────────────────────────────

def setup_production(site, http_port):
    step("Production setup (nginx + supervisor)")
    bdir = f"/home/{BENCH_USER}/{BENCH_DIRNAME}"
    clean_stale_symlinks()
    run_soft(f"bench setup redis", user=BENCH_USER, cwd=bdir)
    # Stop manually-started bench redis daemons so supervisor's own
    # redis programs can bind the same ports cleanly.
    for port in _bench_redis_confs(bdir):
        subprocess.run(["redis-cli", "-p", port, "SHUTDOWN", "NOSAVE"],
                       capture_output=True, timeout=5)
    time.sleep(1)
    # bench setup production must run with sudo; passwordless sudo is configured
    run(f"yes | sudo bench setup production {BENCH_USER}", user=BENCH_USER, cwd=bdir)
    # bench setup production does not always leave the supervisor conf
    # linked into /etc/supervisor/conf.d (e.g. when a stale symlink was
    # cleaned moments earlier) — without it supervisor manages nothing
    # and nginx returns 502. Ensure the link exists explicitly.
    sup_conf = f"{bdir}/config/supervisor.conf"
    if os.path.exists(sup_conf):
        run_soft(f"ln -sf {sup_conf} /etc/supervisor/conf.d/{BENCH_DIRNAME}.conf")
    # set-nginx-port prompts y/N when nginx conf already exists — feed yes
    run_soft(f"yes | bench set-nginx-port {site} {http_port}", user=BENCH_USER, cwd=bdir)
    run("nginx -t && systemctl reload nginx && systemctl enable nginx")
    run("supervisorctl reread; supervisorctl update; sleep 3; supervisorctl restart all || supervisorctl start all")
    # Verify supervisor-managed redis came up healthy
    ensure_bench_redis(bdir)
    # Open firewall if ufw is active (fresh clients often have it enabled)
    run_soft("ufw status | grep -q 'Status: active' && ufw allow 80/tcp && ufw allow 443/tcp || true")
    time.sleep(5)
    log("Production services configured", "g")


# ─────────────────────────────────────────────────────────────────────────────
# N8N (optional — --with-n8n)
# ─────────────────────────────────────────────────────────────────────────────
# n8n 2.x requires Node >= 24 while Frappe bench runs on Node 20 — so n8n gets
# its own isolated Node under /opt/node24 and a dedicated system user.

N8N_PORT = 5678


def _latest_node24():
    import json
    import urllib.request
    try:
        data = json.load(urllib.request.urlopen(
            "https://nodejs.org/dist/index.json", timeout=30))
        for r in data:
            if r["version"].startswith("v24"):
                return r["version"]
    except Exception:
        pass
    return "v24.24.0"


def install_n8n(site):
    step("n8n automation platform (--with-n8n)")
    node_ver = _latest_node24()
    if not os.path.exists("/opt/node24/bin/node"):
        run(f"curl -fsSL https://nodejs.org/dist/{node_ver}/"
            f"node-{node_ver}-linux-x64.tar.xz -o /tmp/node24.tar.xz && "
            f"mkdir -p /opt/node24 && tar -xJf /tmp/node24.tar.xz "
            f"-C /opt/node24 --strip-components=1 && rm /tmp/node24.tar.xz")
        log(f"Node {node_ver} → /opt/node24", "g")
    else:
        log("Node 24 already present in /opt/node24", "g")
    # PATH must put /opt/node24/bin first so npm's env-node resolves to v24 —
    # otherwise install scripts compile native modules (isolated-vm) against
    # the system Node 20 and fail.
    npm_scripts = ("isolated-vm,sqlite3,cpu-features,ssh2,protobufjs,"
                   "msgpackr-extract,@parcel/watcher,"
                   "@sentry/node-native-stacktrace,@sentry/node-cpu-profiler,"
                   "@confluentinc/kafka-javascript,oracledb,agent-browser")
    ok = run_soft(
        f"export PATH=/opt/node24/bin:$PATH && "
        f"npm install -g n8n@latest "
        f"--allow-scripts={npm_scripts}")
    if not ok or not os.path.exists("/opt/node24/bin/n8n"):
        log("WARNING: n8n install failed — ERPGenex site is unaffected", "y")
        return
    run_soft("id n8n 2>/dev/null || useradd -r -m -d /var/lib/n8n "
             "-s /usr/sbin/nologin n8n")
    run(f"mkdir -p /var/lib/n8n/.n8n && chown -R n8n:n8n /var/lib/n8n")
    unit = f"""[Unit]
Description=n8n Workflow Automation
After=network.target

[Service]
Type=simple
User=n8n
Environment=NODE_ENV=production
Environment=N8N_HOST=0.0.0.0
Environment=N8N_PORT={N8N_PORT}
Environment=GENERIC_TIMEZONE=Africa/Cairo
ExecStart=/opt/node24/bin/node /opt/node24/lib/node_modules/n8n/bin/n8n start
Restart=always
RestartSec=10

[Install]
WantedBy=multi-user.target
"""
    with open("/etc/systemd/system/n8n.service", "w") as f:
        f.write(unit)
    run("systemctl daemon-reload && systemctl enable --now n8n")
    # Point the omnexa_n8n_bridge app at the local instance (if installed)
    bdir = f"/home/{BENCH_USER}/{BENCH_DIRNAME}"
    if os.path.isdir(f"{bdir}/apps/omnexa_n8n_bridge"):
        for field, value in (("base_url", f"http://127.0.0.1:{N8N_PORT}"),
                             ("connection_mode", "Local"),
                             ("enabled", "1")):
            run_soft(
                f"bench --site {site} execute frappe.client.set_value "
                f"--kwargs '{{\"doctype\": \"N8N Bridge Settings\", "
                f"\"name\": \"N8N Bridge Settings\", \"fieldname\": \"{field}\", "
                f"\"value\": \"{value}\"}}'",
                user=BENCH_USER, cwd=bdir)
    # Health check with retries — first boot runs migrations
    for _ in range(12):
        rc, out = run(f"curl -s -o /dev/null -w '%{{http_code}}' -m 5 "
                      f"http://127.0.0.1:{N8N_PORT}/healthz",
                      capture=True, check=False)
        if out.strip().endswith("200"):
            log(f"n8n healthy on :{N8N_PORT}", "g")
            log(f"  UI: http://<server-ip>:{N8N_PORT}/  (create owner account "
                f"on first visit, then add its API key in ERPGenex → "
                f"N8N Bridge Settings)", "g")
            return
        time.sleep(10)
    log("WARNING: n8n did not become healthy — check `journalctl -u n8n`",
        "y")


def verify(site, http_port):
    step("Verification")
    bdir = f"/home/{BENCH_USER}/{BENCH_DIRNAME}"
    rc, out = run(f"bench --site {site} list-apps", user=BENCH_USER, cwd=bdir, capture=True, check=False)
    n = len([l for l in out.splitlines() if l.strip()])
    log(f"Installed apps on site: {n}", "g" if n >= 15 else "y")
    # gunicorn/socketio need ~30-60s to boot after supervisor start —
    # retry each URL a few times before declaring failure.
    def http_code(url, host=None):
        hdr = f"-H 'Host: {host}' " if host else ""
        rc, out = run(f"curl -s -o /dev/null -w '%{{http_code}}' -m 10 {hdr}{url}",
                      capture=True, check=False)
        return out.strip().splitlines()[-1] if out.strip() else "000"

    for attempt in range(6):
        codes = {url: http_code(url) for url in
                 (f"http://127.0.0.1:{http_port}/", f"http://127.0.0.1:{http_port}/login")}
        ping = http_code(f"http://127.0.0.1:{get_bench_port(bdir)}/api/method/ping",
                         host=site)
        if all(c.startswith(("2", "3")) for c in codes.values()) and ping.startswith(("2", "3")):
            break
        time.sleep(15)
    for url, code in codes.items():
        log(f"  {url} → HTTP {code}", "g" if code.startswith(("2", "3")) else "r")
    # frappe resolves the site by Host header — 127.0.0.1 alone gives a
    # legit "site does not exist" 404, so pass the site name explicitly.
    log(f"  http://127.0.0.1:{get_bench_port(bdir)}/api/method/ping → HTTP {ping}",
        "g" if ping.startswith(("2", "3")) else "r")


def get_bench_port(bdir):
    try:
        cfg = json.load(open(f"{bdir}/sites/common_site_config.json"))
        return cfg.get("webserver_port", 8000)
    except Exception:
        return 8000


# ─────────────────────────────────────────────────────────────────────────────
# MAIN
# ─────────────────────────────────────────────────────────────────────────────

def main():
    global BENCH_DIRNAME
    ap = argparse.ArgumentParser(description="ERPGenex bare-metal auto installer")
    ap.add_argument("--github-token", default=os.environ.get("GITHUB_TOKEN", ""),
                    help="GitHub PAT — optional, only needed for private repos")
    ap.add_argument("--site-name", default="erpgenex.local.site")
    ap.add_argument("--admin-password", default="", help="blank = auto-generate")
    ap.add_argument("--mysql-password", default="", help="MariaDB admin password (blank = auto)")
    ap.add_argument("--http-port", type=int, default=80)
    ap.add_argument("--bench-dir", default=BENCH_DIRNAME)
    ap.add_argument("--company-name", default="", help="default company name")
    ap.add_argument("--company-abbr", default="", help="default company abbreviation")
    ap.add_argument("--company-currency", default="", help="e.g. EGP, USD, SAR")
    ap.add_argument("--company-country", default="",
                    help="Country doctype name, e.g. Egypt, Saudi Arabia")
    ap.add_argument("--with-n8n", action="store_true",
                    help="also install the n8n automation platform (Node 24 + "
                         "systemd service on :5678)")
    args = ap.parse_args()

    global COMPANY_NAME, COMPANY_ABBR, COMPANY_CURRENCY, COMPANY_COUNTRY
    COMPANY_NAME = args.company_name or COMPANY_NAME
    COMPANY_ABBR = args.company_abbr or COMPANY_ABBR
    COMPANY_CURRENCY = args.company_currency or COMPANY_CURRENCY
    COMPANY_COUNTRY = args.company_country or COMPANY_COUNTRY

    BENCH_DIRNAME = args.bench_dir
    # Token is optional: all core apps are public except erpgenex_maintenance_core.
    # Without it that one app (and omnexa_fixed_assets which requires it) is skipped.
    github_token = args.github_token

    admin_pass = args.admin_password or gen_password(20)
    dbpass = args.mysql_password or gen_password(24)

    t0 = time.time()
    preflight()
    ensure_user()
    install_base_packages()
    clean_stale_symlinks()
    install_node()
    install_wkhtmltopdf()
    setup_mariadb(dbpass)
    setup_git_token(github_token)
    install_bench()
    bench_init()
    ensure_bench_redis(f"/home/{BENCH_USER}/{BENCH_DIRNAME}")
    get_apps()
    repair_bench_env()
    fix_known_repo_bugs()
    # Re-check: bench redis processes may have (re)started during get-app
    ensure_bench_redis(f"/home/{BENCH_USER}/{BENCH_DIRNAME}")
    create_site(args.site_name, admin_pass, dbpass)
    install_site_apps(args.site_name)
    finalize_site(args.site_name)
    setup_production(args.site_name, args.http_port)
    if args.with_n8n:
        install_n8n(args.site_name)
    verify(args.site_name, args.http_port)

    ip = subprocess.run(["hostname", "-I"], capture_output=True, text=True).stdout.split()
    ip = ip[0] if ip else "SERVER_IP"
    elapsed = int(time.time() - t0)

    print("\n" + "=" * 70)
    print("  ✅  ERPGenex installation complete")
    print("=" * 70)
    print(f"  🌐  URL            : http://{ip}/  (or http://{ip}:{args.http_port}/)")
    print(f"  🔐  Administrator  : Administrator / {admin_pass}")
    print(f"  🗄️  MariaDB admin  : {MYSQL_ADMIN_USER} / {dbpass}")
    print(f"  📁  Bench          : /home/{BENCH_USER}/{BENCH_DIRNAME}")
    print(f"  ⏱️  Duration        : {elapsed // 60}m {elapsed % 60}s")
    print("=" * 70)
    print("  Store these passwords somewhere safe — they are shown once.")


if __name__ == "__main__":
    main()
