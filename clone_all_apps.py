#!/usr/bin/env python3
"""
ERPGenex - Clone or replace all target apps from GitHub.

The script discovers repositories from the configured GitHub organization,
force-refreshes local checkouts to match GitHub, then optionally runs
bench build / migrate / clear-cache / restart.

External server (non-interactive):

  export BENCH_DIR=/home/frappeuser/frappe-bench
  export BENCH_SITE=erpgenex.local.site
  export GITHUB_ORG=ErpGenex
  export GITHUB_TOKEN=ghp_xxxx
  export GITHUB_USERNAME=your_github_user   # optional with fine-grained PAT
  ./public-scripts/clone_all_apps.sh

Apps only (no bench restart):

  ./public-scripts/clone_all_apps.sh --apps-only
"""

from __future__ import annotations

import atexit
import argparse
import json
import os
import shutil
import subprocess
import tempfile
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path


BENCH_DIR = Path(os.environ.get("BENCH_DIR", "/home/frappeuser/frappe-bench")).expanduser().resolve()
GITHUB_ORG = os.environ.get("GITHUB_ORG", "ErpGenex")
SITE_NAME = os.environ.get("BENCH_SITE", os.environ.get("FRAPPE_SITE", "erpgenex.local.site"))
DEFAULT_BRANCH = os.environ.get("GITHUB_BRANCH", "main")
EXCLUDED_REPOS = {
	"demo-repository",
	"documants",
	"public-scripts",
	"documents",
}

# Fallback when GitHub API auth fails — matches ErpGenex org app repos.
KNOWN_ERPGENEX_APPS = (
	"erpgenex_demo_studio",
	"erpgenex_legal",
	"erpgenex_maintenance_core",
	"erpgenex_property_mgmt",
	"erpgenex_realestate_dev",
	"erpgenex_realestate_sales",
	"erpgenex_saas",
	"erpgenex_theme_0426",
	"omnexa_accounting",
	"omnexa_agriculture",
	"omnexa_ai_employee",
	"omnexa_alm",
	"omnexa_backup",
	"omnexa_car_rental",
	"omnexa_construction",
	"omnexa_consumer_finance",
	"omnexa_core",
	"omnexa_credit_engine",
	"omnexa_credit_risk",
	"omnexa_customer_core",
	"omnexa_edms",
	"omnexa_education",
	"omnexa_einvoice",
	"omnexa_eng_document_control",
	"omnexa_eng_platform_integrations",
	"omnexa_eng_workflow_engine",
	"omnexa_engineering_consulting",
	"omnexa_experience",
	"omnexa_factoring",
	"omnexa_finance_engine",
	"omnexa_fixed_assets",
	"omnexa_healthcare",
	"omnexa_hr",
	"omnexa_intelligence_core",
	"omnexa_leasing_finance",
	"omnexa_manufacturing",
	"omnexa_mortgage_finance",
	"omnexa_n8n_bridge",
	"omnexa_nursery",
	"omnexa_operational_risk",
	"omnexa_projects_pm",
	"omnexa_reporting_compliance",
	"omnexa_restaurant",
	"omnexa_services",
	"omnexa_setup_intelligence",
	"omnexa_sme_microfinance",
	"omnexa_sme_retail_finance",
	"omnexa_statutory_audit",
	"omnexa_theme_manager",
	"omnexa_tourism",
	"omnexa_trading",
	"omnexa_user_academy",
	"omnexa_vehicle_finance",
)

TOKEN_HELP = """
GitHub token rejected (401 Unauthorized).

Create a new token at: https://github.com/settings/tokens

Classic PAT — enable scopes:
  - repo
  - read:org

Fine-grained PAT — grant access to organization: ErpGenex

Then on the external server:
  export GITHUB_TOKEN=ghp_xxxx
  bash public-scripts/update_external_server.sh

Or login with GitHub CLI on the server:
  gh auth login
  bash public-scripts/update_external_server.sh
""".strip()

ASKPASS_SCRIPT = None


def log(message: str) -> None:
	print(message, flush=True)


def short_error(result: subprocess.CompletedProcess[str]) -> str:
	text = (result.stderr or result.stdout or "").strip()
	if not text:
		return "unknown error"
	lines = [line.strip() for line in text.splitlines() if line.strip()]
	return lines[-1] if lines else "unknown error"


def get_current_branch(repo_dir: Path, env: dict[str, str]) -> str:
	result = git_run(["symbolic-ref", "--quiet", "--short", "HEAD"], cwd=repo_dir, env=env)
	if result.returncode != 0:
		return "HEAD"
	return (result.stdout or "").strip() or "HEAD"


def try_gh_auth_token() -> str:
	result = run(["gh", "auth", "token"])
	if result.returncode != 0:
		return ""
	return (result.stdout or "").strip()


def validate_github_token(token: str) -> bool:
	if not token:
		return False
	request = urllib.request.Request(
		"https://api.github.com/user",
		headers={
			"Authorization": f"Bearer {token}",
			"Accept": "application/vnd.github+json",
			"X-GitHub-Api-Version": "2022-11-28",
			"User-Agent": "ErpGenex-Clone-Script",
		},
	)
	try:
		with urllib.request.urlopen(request, timeout=30) as response:
			return 200 <= response.status < 300
	except urllib.error.HTTPError as exc:
		return exc.code != 401
	except urllib.error.URLError:
		return False


def prompt_github_login(*, require_api: bool = True) -> tuple[str, str]:
	username = os.environ.get("GITHUB_USERNAME", "").strip()
	token = os.environ.get("GITHUB_TOKEN", "").strip()

	if token and (not require_api or validate_github_token(token)):
		if not username:
			username = "x-access-token"
		return username, token

	if token and require_api:
		log("WARNING: GITHUB_TOKEN is set but GitHub rejected it (401). Trying gh auth token...")

	gh_token = try_gh_auth_token()
	if gh_token and validate_github_token(gh_token):
		log("Using token from: gh auth token")
		return username or "x-access-token", gh_token

	if not token:
		gh_token = try_gh_auth_token()
		if gh_token and validate_github_token(gh_token):
			log("Using token from: gh auth token")
			return username or "x-access-token", gh_token

	if not token:
		import getpass

		if not username:
			username = input("GitHub username: ").strip()
		if not username:
			raise SystemExit("GitHub username is required.")
		token = getpass.getpass("GitHub personal access token: ").strip()
	elif not username:
		username = "x-access-token"

	if not token:
		raise SystemExit("GitHub token is required.")

	if require_api and not validate_github_token(token):
		raise SystemExit(TOKEN_HELP)

	if not require_api and token and not validate_github_token(token):
		log("WARNING: token may not work for private repos — continuing with --known-apps.")

	return username, token


def parse_args() -> argparse.Namespace:
	parser = argparse.ArgumentParser(description="Clone or replace all target repositories from a GitHub organization.")
	parser.add_argument("--org", default=GITHUB_ORG, help="GitHub organization to clone from.")
	parser.add_argument("--site", default=SITE_NAME, help="Bench site to migrate and clear cache.")
	parser.add_argument(
		"--test-dir",
		type=Path,
		default=None,
		help="Clone repositories into this directory instead of apps/ for a safe download test.",
	)
	parser.add_argument(
		"--apps-only",
		action="store_true",
		help="Only clone/update apps and skip bench build/migrate/restart steps.",
	)
	parser.add_argument(
		"--skip-build",
		action="store_true",
		help="Skip bench build after updating apps.",
	)
	parser.add_argument(
		"--skip-migrate",
		action="store_true",
		help="Skip bench migrate after build.",
	)
	parser.add_argument(
		"--skip-restart",
		action="store_true",
		help="Skip bench restart at the end.",
	)
	parser.add_argument(
		"--list-only",
		action="store_true",
		help="List organization repositories and exit (no clone/update).",
	)
	parser.add_argument(
		"--known-apps",
		action="store_true",
		help="Skip GitHub org API; use the built-in ErpGenex app list (main branch).",
	)
	return parser.parse_args()


def setup_git_auth(username: str, token: str) -> dict[str, str]:
	global ASKPASS_SCRIPT

	env = os.environ.copy()
	env["GITHUB_USERNAME"] = username
	env["GITHUB_TOKEN"] = token
	env["GIT_TERMINAL_PROMPT"] = "0"

	askpass_fd, askpass_path = tempfile.mkstemp(prefix="erpgenex-git-askpass-", suffix=".sh")
	os.close(askpass_fd)
	Path(askpass_path).write_text(
		"#!/bin/sh\n"
		'case "$1" in\n'
		'    *Username*|*username*)\n'
		'        printf \'%s\\n\' "$GITHUB_USERNAME"\n'
		'        ;;\n'
		'    *Password*|*password*|*Token*|*token*)\n'
		'        printf \'%s\\n\' "$GITHUB_TOKEN"\n'
		'        ;;\n'
		'    *)\n'
		'        printf \'%s\\n\' "$GITHUB_TOKEN"\n'
		'        ;;\n'
		"esac\n",
		encoding="utf-8",
	)
	os.chmod(askpass_path, 0o700)

	ASKPASS_SCRIPT = askpass_path
	env["GIT_ASKPASS"] = askpass_path
	env["SSH_ASKPASS"] = askpass_path
	return env


def cleanup_askpass() -> None:
	global ASKPASS_SCRIPT
	if ASKPASS_SCRIPT:
		try:
			Path(ASKPASS_SCRIPT).unlink(missing_ok=True)
		finally:
			ASKPASS_SCRIPT = None


atexit.register(cleanup_askpass)


def run(cmd: list[str], cwd: Path | None = None, env: dict[str, str] | None = None) -> subprocess.CompletedProcess[str]:
	return subprocess.run(
		cmd,
		cwd=str(cwd) if cwd else None,
		env=env,
		check=False,
		text=True,
		capture_output=True,
	)


def git_run(args: list[str], cwd: Path | None = None, env: dict[str, str] | None = None) -> subprocess.CompletedProcess[str]:
	"""Run git with safe.directory so root can update frappeuser-owned repos."""
	if cwd is not None:
		cmd = ["git", "-c", f"safe.directory={cwd.resolve()}", *args]
	else:
		cmd = ["git", "-c", "safe.directory=*", *args]
	return run(cmd, cwd=cwd, env=env)


def prepare_git_safe_directories(apps_root: Path, env: dict[str, str]) -> None:
	"""Allow git when bench owner differs from the user running this script (e.g. root)."""
	candidates = ("*", str(BENCH_DIR.resolve()), str(apps_root.resolve()))
	existing = run(["git", "config", "--global", "--get-all", "safe.directory"], env=env)
	known = {line.strip() for line in (existing.stdout or "").splitlines() if line.strip()}
	added = False
	for path in candidates:
		if path in known:
			continue
		result = run(["git", "config", "--global", "--add", "safe.directory", path], env=env)
		if result.returncode == 0:
			added = True
	if added and os.geteuid() == 0:
		log("Configured git safe.directory for root → frappeuser bench updates.")


def repo_url_for_app(org: str, repo: str) -> str:
	return f"https://github.com/{org}/{repo}.git"


def get_repo_branch(repo: dict) -> str:
	branch = repo.get("default_branch") or DEFAULT_BRANCH
	if not isinstance(branch, str) or not branch.strip():
		return DEFAULT_BRANCH
	return branch.strip()


def github_api_request(url: str, token: str | None = None) -> list[dict]:
	headers = {
		"Accept": "application/vnd.github+json",
		"X-GitHub-Api-Version": "2022-11-28",
		"User-Agent": "ErpGenex-Clone-Script",
	}
	if token:
		headers["Authorization"] = f"Bearer {token}"
	request = urllib.request.Request(url, headers=headers)
	with urllib.request.urlopen(request, timeout=60) as response:
		payload = json.loads(response.read().decode("utf-8"))
	if isinstance(payload, list):
		return payload
	return [payload]


def repo_stub(name: str, branch: str = DEFAULT_BRANCH) -> dict:
	return {"name": name, "default_branch": branch}


def known_apps_repo_map() -> dict[str, dict]:
	return {name: repo_stub(name) for name in KNOWN_ERPGENEX_APPS}


def list_org_repos(org: str, token: str | None) -> list[dict]:
	repos: list[dict] = []
	page = 1
	while True:
		query = urllib.parse.urlencode(
			{
				"per_page": 100,
				"type": "all" if token else "public",
				"sort": "full_name",
				"direction": "asc",
				"page": page,
			}
		)
		url = f"https://api.github.com/orgs/{org}/repos?{query}"
		batch = github_api_request(url, token)
		if not batch:
			break
		repos.extend(batch)
		if len(batch) < 100:
			break
		page += 1
	return repos


def ensure_target_repositories(org: str, token: str, *, use_known_apps: bool = False) -> dict[str, dict]:
	if use_known_apps:
		repo_map = known_apps_repo_map()
		log(f"Using built-in app list ({len(repo_map)} repositories).")
		return repo_map

	try:
		repos = list_org_repos(org, token)
	except urllib.error.HTTPError as exc:
		if exc.code == 401:
			gh_token = try_gh_auth_token()
			if gh_token and gh_token != token and validate_github_token(gh_token):
				log("Retrying GitHub API with gh auth token...")
				repos = list_org_repos(org, gh_token)
			else:
				log("WARNING: GitHub org API returned 401 — falling back to built-in app list.")
				log(TOKEN_HELP)
				return known_apps_repo_map()
		else:
			raise SystemExit(f"GitHub API request failed for organization {org}: {exc.code} {exc.reason}") from exc
	except urllib.error.URLError as exc:
		raise SystemExit(f"GitHub API request failed for organization {org}: {exc.reason}") from exc

	repo_map = {
		repo.get("name"): repo
		for repo in repos
		if isinstance(repo.get("name"), str) and repo["name"].lower() not in EXCLUDED_REPOS
	}

	if not repo_map:
		log("WARNING: GitHub API returned no repositories — using built-in app list.")
		return known_apps_repo_map()

	# Ensure all known apps are included even if API pagination missed any.
	for name in KNOWN_ERPGENEX_APPS:
		repo_map.setdefault(name, repo_stub(name))

	return repo_map


def sync_existing_repo(org: str, repo: dict, env: dict[str, str], apps_root: Path) -> tuple[bool, str]:
	app = repo["name"]
	default_branch = get_repo_branch(repo)
	repo_dir = apps_root / app
	if not (repo_dir / ".git").is_dir():
		log(f"Skipping {app} (not a git repository)")
		return False, "not a git repository"

	repo_url = repo_url_for_app(org, app)
	check_origin = git_run(["remote", "get-url", "origin"], cwd=repo_dir, env=env)
	if check_origin.returncode != 0:
		log(f"Attaching origin remote to existing checkout for {app}...")
		add_origin = git_run(["remote", "add", "origin", repo_url], cwd=repo_dir, env=env)
		if add_origin.returncode != 0:
			err = short_error(add_origin)
			log(f"✗ Failed to attach origin for {app}: {err}")
			return False, f"remote add failed: {err}"
	else:
		current_origin = (check_origin.stdout or "").strip()
		if current_origin != repo_url:
			log(f"Updating origin URL for {app}...")
			set_origin = git_run(["remote", "set-url", "origin", repo_url], cwd=repo_dir, env=env)
			if set_origin.returncode != 0:
				err = short_error(set_origin)
				log(f"✗ Failed to update origin for {app}: {err}")
				return False, f"remote set-url failed: {err}"

	fetch = git_run(["fetch", "--prune", "origin", default_branch], cwd=repo_dir, env=env)
	if fetch.returncode != 0:
		err = short_error(fetch)
		log(f"✗ Failed to fetch {app}: {err}")
		if "permission denied" in err.lower():
			log(f"  → Fix ownership (as root): sudo chown -R frappeuser:frappeuser {repo_dir}")
			log("  → Or run: sudo bash public-scripts/fix_apps_ownership.sh")
		return False, f"fetch failed: {err}"

	current_branch = get_current_branch(repo_dir, env)
	if current_branch != default_branch:
		checkout = git_run(["checkout", "-f", "-B", default_branch, f"origin/{default_branch}"], cwd=repo_dir, env=env)
		if checkout.returncode != 0:
			err = short_error(checkout)
			log(f"✗ Failed to switch {app} to {default_branch}: {err}")
			return False, f"checkout failed: {err}"

	reset = git_run(["reset", "--hard", f"origin/{default_branch}"], cwd=repo_dir, env=env)
	if reset.returncode != 0:
		err = short_error(reset)
		log(f"✗ Failed to reset {app}: {err}")
		return False, f"reset failed: {err}"

	clean = git_run(["clean", "-fdx"], cwd=repo_dir, env=env)
	if clean.returncode != 0:
		err = short_error(clean)
		log(f"✗ Failed to clean {app}: {err}")
		return False, f"clean failed: {err}"

	log(f"✓ {app} updated successfully ({short_sha(repo_dir, env)})")
	return True, ""


def short_sha(repo_dir: Path, env: dict[str, str]) -> str:
	result = git_run(["rev-parse", "--short", "HEAD"], cwd=repo_dir, env=env)
	if result.returncode != 0:
		return "?"
	return (result.stdout or "").strip() or "?"


def clone_repo(org: str, repo: dict, env: dict[str, str], apps_root: Path) -> tuple[bool, str]:
	app = repo["name"]
	default_branch = get_repo_branch(repo)
	repo_dir = apps_root / app
	repo_url = repo_url_for_app(org, app)

	if repo_dir.is_dir() and (repo_dir / ".git").is_dir():
		log(f"Updating {app} (already exists)...")
		return sync_existing_repo(org, repo, env, apps_root)

	if repo_dir.exists():
		log(f"Removing existing {app} directory before fresh clone...")
		shutil.rmtree(repo_dir)

	log(f"Installing {app} using git clone...")
	result = git_run(
		["clone", "--branch", default_branch, "--single-branch", repo_url, str(repo_dir)],
		cwd=BENCH_DIR,
		env=env,
	)
	if result.returncode != 0:
		err = short_error(result)
		log(f"✗ Failed to install {app}: {err}")
		return False, err

	log(f"✓ {app} installed successfully ({short_sha(repo_dir, env)})")
	return True, ""


def bench(cmd: list[str], *, cwd: Path = BENCH_DIR, env: dict[str, str] | None = None) -> None:
	result = run(cmd, cwd=cwd, env=env)
	if result.returncode != 0:
		raise subprocess.CalledProcessError(result.returncode, cmd, result.stdout, result.stderr)


def main() -> int:
	args = parse_args()
	org = args.org or GITHUB_ORG
	site = args.site or SITE_NAME
	test_dir = args.test_dir
	apps_root = test_dir if test_dir is not None else (BENCH_DIR / "apps")
	apps_only = args.apps_only or test_dir is not None

	log("==========================================")
	log("ERPGenex - Clone All Apps from GitHub")
	log("==========================================")
	log("Starting clone process...")
	log("")
	if test_dir is not None:
		log(f"Test mode enabled. Cloning into: {test_dir}")
		log("")

	apps_root.mkdir(parents=True, exist_ok=True)
	username, token = prompt_github_login(require_api=not (args.known_apps or args.list_only))
	env = setup_git_auth(username, token)
	prepare_git_safe_directories(apps_root, env)
	repo_map = ensure_target_repositories(org, token, use_known_apps=args.known_apps)
	log(f"Found {len(repo_map)} repositories in organization {org}.")

	if args.list_only:
		for app in sorted(repo_map):
			branch = get_repo_branch(repo_map[app])
			log(f"  - {app} ({branch})")
		return 0

	os.chdir(BENCH_DIR)
	failures: list[tuple[str, str]] = []
	for app in sorted(repo_map):
		repo = repo_map[app]
		ok, error = clone_repo(org, repo, env, apps_root)
		if not ok:
			failures.append((app, error))
		log("")

	if apps_only:
		if failures:
			log("Failed repositories:")
			for name, error in failures:
				log(f"  - {name}: {error}")
		if test_dir is not None:
			log("Clone test completed successfully.")
		else:
			log("Clone completed successfully (apps-only).")
		return 0

	if failures:
		log("One or more repositories failed to clone or update.")
		if any("permission denied" in error.lower() for _, error in failures):
			log("")
			log("Permission fix (run as root once):")
			log("  sudo bash public-scripts/fix_apps_ownership.sh")
		log("Skipping bench build/migrate/restart to avoid a broken site state.")
		log("Failed repositories:")
		for name, error in failures:
			log(f"  - {name}: {error}")
		return 1

	skip_build = args.skip_build
	skip_migrate = args.skip_migrate
	skip_restart = args.skip_restart

	if not skip_build:
		log("==========================================")
		log("Installing Python dependencies for apps...")
		log("==========================================")
		try:
			bench(["bench", "setup", "requirements", "--python"], env=env)
		except subprocess.CalledProcessError as exc:
			message = (exc.stderr or exc.stdout or "setup requirements failed").strip().splitlines()[-1]
			log(f"✗ {message}")
			return exc.returncode or 1

		log("")
		log("==========================================")
		log("Building all apps...")
		log("==========================================")
		try:
			bench(["bench", "build"], env=env)
		except subprocess.CalledProcessError as exc:
			message = (exc.stderr or exc.stdout or "bench build failed").strip().splitlines()[-1]
			log(f"✗ {message}")
			return exc.returncode or 1
	else:
		log("Skipping bench build (--skip-build).")

	if not skip_migrate:
		log("")
		log("==========================================")
		log(f"Running migrations for {site}...")
		log("==========================================")
		try:
			bench(["bench", "--site", site, "migrate"], env=env)
		except subprocess.CalledProcessError as exc:
			message = (exc.stderr or exc.stdout or "bench migrate failed").strip().splitlines()[-1]
			log(f"✗ {message}")
			return exc.returncode or 1
	else:
		log(f"Skipping migrate for {site} (--skip-migrate).")

	log("")
	log("==========================================")
	log(f"Clearing cache for {site}...")
	log("==========================================")
	try:
		bench(["bench", "--site", site, "clear-cache"], env=env)
	except subprocess.CalledProcessError as exc:
		message = (exc.stderr or exc.stdout or "clear-cache failed").strip().splitlines()[-1]
		log(f"✗ {message}")
		return exc.returncode or 1

	if not skip_restart:
		log("")
		log("==========================================")
		log("Restarting services...")
		log("==========================================")
		try:
			bench(["bench", "restart"], env=env)
		except subprocess.CalledProcessError as exc:
			message = (exc.stderr or exc.stdout or "bench restart failed").strip().splitlines()[-1]
			log(f"✗ {message}")
			return exc.returncode or 1
		log("")
		log("If nginx serves port 88 and is stopped, run on the server:")
		log("  sudo systemctl start nginx")
	else:
		log("Skipping bench restart (--skip-restart).")

	log("")
	log("==========================================")
	log("Clone completed successfully!")
	log("==========================================")
	if failures:
		log("Repositories with errors during clone/update:")
		for name, error in failures:
			log(f"  - {name}: {error}")
	return 0


if __name__ == "__main__":
	raise SystemExit(main())
