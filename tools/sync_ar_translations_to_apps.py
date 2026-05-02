#!/usr/bin/env python3
import csv
import json
from pathlib import Path

ROOT = Path("/home/frappeuser/frappe-bench")
APPS_DIR = ROOT / "apps"
GLOBAL_SOURCES = [
    APPS_DIR / "omnexa_core" / "omnexa_core" / "translations" / "ar.csv",
    APPS_DIR / "omnexa_accounting" / "omnexa_accounting" / "translations" / "ar.csv",
]


def parse_csv(path: Path) -> dict[str, str]:
    data: dict[str, str] = {}
    if not path.exists():
        return data
    with path.open(encoding="utf-8") as f:
        for i, raw in enumerate(f):
            line = raw.strip()
            if not line:
                continue
            if i == 0 and line.lower().startswith("source,translation"):
                continue
            try:
                row = next(csv.reader([line]))
            except Exception:
                continue
            if len(row) < 2:
                continue
            src = row[0].strip()
            tr = ",".join(row[1:]).strip()
            if src and tr:
                if src.lower() == "source" and tr.lower() == "translation":
                    continue
                data[src] = tr
    return data


def get_app_workspace_strings(app_dir: Path) -> set[str]:
    values: set[str] = set()
    for jf in app_dir.glob("**/workspace/**/*.json"):
        try:
            doc = json.loads(jf.read_text(encoding="utf-8"))
        except Exception:
            continue
        for k in ("label", "title", "module"):
            v = doc.get(k)
            if isinstance(v, str):
                values.add(v.strip())
        for l in doc.get("links", []):
            if isinstance(l, dict) and isinstance(l.get("label"), str):
                values.add(l["label"].strip())
    return {v for v in values if v}


def write_app_csv(path: Path, merged: dict[str, str]) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    with path.open("w", newline="", encoding="utf-8") as f:
        w = csv.writer(f)
        for src in sorted(merged):
            w.writerow([src, merged[src]])


def main() -> None:
    global_map: dict[str, str] = {}
    for p in GLOBAL_SOURCES:
        global_map.update(parse_csv(p))

    total_apps = 0
    total_added = 0
    for app_dir in sorted(APPS_DIR.iterdir()):
        if not app_dir.is_dir():
            continue
        name = app_dir.name
        if not (name.startswith("omnexa_") or name.startswith("erpgenex_")):
            continue
        if name == "frappe":
            continue

        workspace_strings = get_app_workspace_strings(app_dir)
        if not workspace_strings:
            continue

        module_dir = app_dir / name / "translations"
        if not module_dir.parent.exists():
            module_dir = app_dir / "translations"
        target = module_dir / "ar.csv"
        existing = parse_csv(target)

        additions = {}
        for s in workspace_strings:
            if s in existing:
                continue
            tr = global_map.get(s)
            if tr:
                additions[s] = tr

        if additions:
            merged = dict(existing)
            merged.update(additions)
            write_app_csv(target, merged)
            total_added += len(additions)
            print(f"{name}: +{len(additions)}")
        total_apps += 1

    print(f"Processed apps: {total_apps}, added entries: {total_added}")


if __name__ == "__main__":
    main()
