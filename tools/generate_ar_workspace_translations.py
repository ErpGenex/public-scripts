#!/usr/bin/env python3
import csv
import json
import re
from html import unescape
from pathlib import Path

ROOT = Path("/home/frappeuser/frappe-bench")
APPS_DIR = ROOT / "apps"
TARGET_AR = APPS_DIR / "omnexa_core" / "omnexa_core" / "translations" / "ar.csv"
ACCOUNTING_AR = APPS_DIR / "omnexa_accounting" / "omnexa_accounting" / "translations" / "ar.csv"

EXACT_MAP = {
    "Accounting": "المحاسبة",
    "Sell": "المبيعات",
    "Buy": "المشتريات",
    "Stock": "المخازن",
    "Dashboard": "لوحة التحكم",
    "Operations": "العمليات",
    "Settings": "الإعدادات",
    "Integrations": "التكاملات",
    "ERPGENEX — Accounting": "ERPGENEX — المحاسبة",
    "ERPGENEX — Sell": "ERPGENEX — المبيعات",
    "ERPGENEX — Buy": "ERPGENEX — المشتريات",
    "ERPGENEX — Stock": "ERPGENEX — المخازن",
    "Accounting settings": "إعدادات المحاسبة",
    "Sales settings": "إعدادات المبيعات",
    "Core financial operations": "العمليات المالية الأساسية",
    "Global registers & ledgers": "السجلات ودفاتر الأستاذ العالمية",
    "Trial balance & primary statements": "ميزان المراجعة والقوائم الأساسية",
    "Cash flow & liquidity (global)": "التدفقات النقدية والسيولة (عام)",
    "AR, AP & working capital (global)": "المدينون والدائنون ورأس المال العامل (عام)",
    "Budget & inventory (financial view)": "الميزانية والمخزون (المنظور المالي)",
    "Executive KPIs (global)": "مؤشرات الأداء التنفيذية (عام)",
    "Chart of accounts, company & dimensions": "دليل الحسابات والشركة والأبعاد",
    "Item master (stock ↔ GL account mapping)": "إدارة الأصناف (ربط المخزون ↔ الأستاذ العام)",
    "Customer management": "إدارة العملاء",
    "Logistics & fulfillment": "اللوجستيات والتنفيذ",
    "Data & imports": "البيانات والاستيراد",
    "Local sales reports": "تقارير المبيعات المحلية",
    "E-Invoicing & e-receipt": "الفاتورة والإيصال الإلكتروني",
}

TOKEN_MAP = {
    "accounting": "محاسبة",
    "finance": "مالية",
    "financial": "مالي",
    "settings": "إعدادات",
    "setup": "تهيئة",
    "sales": "مبيعات",
    "sale": "بيع",
    "buy": "شراء",
    "stock": "مخزون",
    "dashboard": "لوحة التحكم",
    "operations": "عمليات",
    "operation": "عملية",
    "company": "شركة",
    "branch": "فرع",
    "customer": "عميل",
    "supplier": "مورد",
    "project": "مشروع",
    "tax": "ضريبة",
    "taxes": "ضرائب",
    "invoice": "فاتورة",
    "invoices": "فواتير",
    "payment": "دفعة",
    "payments": "مدفوعات",
    "receipt": "إيصال",
    "reports": "تقارير",
    "report": "تقرير",
    "ledger": "دفتر أستاذ",
    "ledgers": "دفاتر أستاذ",
    "register": "سجل",
    "registers": "سجلات",
    "cash": "نقدية",
    "flow": "تدفق",
    "liquidity": "سيولة",
    "budget": "ميزانية",
    "inventory": "مخزون",
    "global": "عام",
    "local": "محلي",
    "core": "أساسي",
    "chart": "دليل",
    "accounts": "حسابات",
    "dimensions": "أبعاد",
    "working": "عامل",
    "capital": "رأس مال",
    "executive": "تنفيذي",
    "kpis": "مؤشرات الأداء",
    "profile": "ملف",
    "submission": "إرسال",
    "submissions": "إرسالات",
    "mode": "وضع",
    "of": "من",
    "and": "و",
    "for": "لـ",
}

ALLOWED_ACRONYMS = {"ERPGENEX", "GL", "KPI", "KPIs", "KYC", "POS", "CRM", "COA", "API", "UX"}


def parse_csv(path: Path) -> dict[str, str]:
    out = {}
    if not path.exists():
        return out
    with path.open(encoding="utf-8") as f:
        for i, raw in enumerate(f):
            line = raw.strip()
            if not line:
                continue
            if i == 0 and line.lower().startswith("source,translation"):
                continue
            # First try robust CSV parsing; if malformed, fall back to first comma split.
            try:
                row = next(csv.reader([line]))
            except Exception:
                row = []
            if len(row) >= 2:
                src = row[0].strip()
                dst = ",".join(row[1:]).strip()
            else:
                if "," not in line:
                    continue
                src, dst = line.split(",", 1)
                src = src.strip().strip('"')
                dst = dst.strip().strip('"')
            if src:
                if src.lower() == "source" and dst.lower() == "translation":
                    continue
                out[src] = dst
    return out


def strip_html(s: str) -> str:
    s = re.sub(r"<[^>]+>", " ", s)
    s = unescape(s)
    return re.sub(r"\s+", " ", s).strip()


def maybe_english(s: str) -> bool:
    if not s or len(s) < 2:
        return False
    return bool(re.search(r"[A-Za-z]", s))


def translate_tokens(text: str) -> str | None:
    if text in EXACT_MAP:
        return EXACT_MAP[text]

    chunks = re.findall(r"[A-Za-z]+|[0-9]+|[^A-Za-z0-9\s]+|\s+", text)
    translated = []
    total_words = 0
    for c in chunks:
        if re.fullmatch(r"[A-Za-z]+", c):
            total_words += 1
            key = c.lower()
            if key in TOKEN_MAP:
                translated.append(TOKEN_MAP[key])
            elif c in ALLOWED_ACRONYMS:
                translated.append(c)
            else:
                # Conservative mode: skip partial translations.
                return None
        else:
            translated.append(c)
    if total_words == 0:
        return None
    result = "".join(translated)
    # Ensure no residual english words except whitelisted acronyms.
    cleaned = result
    for ac in ALLOWED_ACRONYMS:
        cleaned = cleaned.replace(ac, "")
    if re.search(r"[A-Za-z]{2,}", cleaned):
        return None
    return result


def extract_workspace_strings() -> set[str]:
    out = set()
    patterns = [
        "omnexa_*/**/workspace/**/*.json",
        "erpgenex_theme_0426/**/workspace/**/*.json",
    ]
    files = set()
    for p in patterns:
        files.update(APPS_DIR.glob(p))

    for jf in files:
        try:
            doc = json.loads(jf.read_text(encoding="utf-8"))
        except Exception:
            continue
        for k in ("label", "title", "module"):
            v = doc.get(k)
            if isinstance(v, str) and maybe_english(v):
                out.add(v.strip())

        for link in doc.get("links", []):
            if isinstance(link, dict):
                label = link.get("label")
                if isinstance(label, str) and maybe_english(label):
                    out.add(label.strip())

        content = doc.get("content")
        if isinstance(content, str):
            try:
                blocks = json.loads(content)
            except Exception:
                blocks = []
            for b in blocks:
                if not isinstance(b, dict):
                    continue
                data = b.get("data") or {}
                if not isinstance(data, dict):
                    continue
                for k in ("card_name", "onboarding_name"):
                    v = data.get(k)
                    if isinstance(v, str) and maybe_english(v):
                        out.add(v.strip())
                text = data.get("text")
                if isinstance(text, str):
                    cleaned = strip_html(text)
                    if maybe_english(cleaned):
                        out.add(cleaned)
    return out


def main() -> None:
    existing = parse_csv(TARGET_AR)
    existing.update(parse_csv(ACCOUNTING_AR))
    workspace_strings = sorted(extract_workspace_strings())

    additions = {}
    for src in workspace_strings:
        if src in existing:
            continue
        tr = translate_tokens(src)
        if tr and tr != src:
            additions[src] = tr

    if not additions:
        print("No new translation entries generated.")
        return

    TARGET_AR.parent.mkdir(parents=True, exist_ok=True)
    with TARGET_AR.open("a", newline="", encoding="utf-8") as f:
        writer = csv.writer(f)
        for src in sorted(additions):
            writer.writerow([src, additions[src]])

    print(f"Appended {len(additions)} new translations into {TARGET_AR}")


if __name__ == "__main__":
    main()
