# دليل تثبيت نظام ERPGenex

دليل مختصر ومرتب لتثبيت النظام على أي خادم Ubuntu/Debian.

---

## 1) المتطلبات

| المتطلب | الحد الأدنى |
|---|---|
| النظام | Ubuntu 20.04+ أو Debian 11+ |
| Python | 3.10+ (v16 يحتاج 3.14) |
| Node.js | 18+ (v16 يحتاج 24) |
| MariaDB | 10.6+ |
| Redis | يُثبَّت تلقائياً |
| wkhtmltopdf | 0.12.6.1 (يُثبَّت تلقائياً) |

> **ملاحظة:** سكربت التثبيت يتولى كل المتطلبات تلقائياً — لا حاجة لتثبيت أي شيء يدوياً.

---

## 2) خطوات التثبيت

### الخطوة 1 — تشغيل المثبّت

```bash
chmod +x erpgenex_full_installer.sh
./erpgenex_full_installer.sh
```

### الخطوة 2 — الإجابة على الأسئلة

| السؤال | ماذا تختار |
|---|---|
| إصدار Frappe | **Version 15** (المستقر والمدعوم) |
| اسم مجلد bench | `frappe-bench` (أو أي اسم) |
| اسم الموقع | اسم نطاق أو أي اسم آمن — مثال: `erpgenex.local.site` |
| كلمة مرور SQL root | كلمة مرور MariaDB root |
| كلمة مرور المدير | كلمة مرور Administrator في النظام |
| تثبيت SSL | `yes` فقط إذا كان لديك دومين حقيقي |
| تطبيقات إضافية | `no` (يمكن إضافتها لاحقاً) |

### الخطوة 3 — الانتظار

التثبيت يستغرق **10–30 دقيقة** حسب سرعة السيرفر (تنزيل التطبيقات + بناء الأصول + التهيئة).

---

## 3) ما الذي يُثبَّت تلقائياً

عند انتهاء التثبيت ستحصل على:

- ✅ Frappe bench كامل (frappe + Redis + Node + Supervisor + Nginx)
- ✅ **15 تطبيق ERPGenex/Omnexa** تُثبَّت تلقائياً عبر `omnexa_core`:
  `omnexa_core`, `omnexa_accounting`, `omnexa_backup`, `omnexa_customer_core`,
  `omnexa_einvoice`, `omnexa_experience`, `omnexa_fixed_assets`, `omnexa_hr`,
  `omnexa_intelligence_core`, `omnexa_projects_pm`, `omnexa_ai_employee`,
  `omnexa_statutory_audit`, `omnexa_theme_manager`, `omnexa_user_academy`,
  `omnexa_n8n_bridge`, `erpgenex_theme_0426`
- ✅ كل التقارير والقوائم المالية (IFRS) والقوالب المطبوعة
- ✅ الهوية المؤسسية لكل شركة (شعار + ألوان + بيانات قانونية)
- ✅ خطوط PDF العربية (Cairo/Amiri) — تُثبَّت تلقائياً
- ✅ العزل الكامل بين الشركات والفروع والأنشطة

> **ملاحظة مهمة:** بعد `install-app omnexa_core` أو أي `bench migrate`،
> كل شيء يتجدد تلقائياً — لا حاجة لأي خطوة يدوية.

---

## 4) بعد التثبيت

```bash
# الدخول للمكتب
bench --site <site_name> browse

# أو مباشرة
http://<server-ip>/app
```

سجّل الدخول بـ `Administrator` وكلمة المرور التي أدخلتها.

---

## 5) أوامر صيانة يومية

```bash
cd ~/frappe-bench

bench --site <site_name> migrate        # تحديث بعد أي تغيير
bench build                              # إعادة بناء الأصول
bench --site <site_name> restart         # إعادة تشغيل الخدمات
bench --site <site_name> backup          # نسخ احتياطي
bench --site <site_name> scheduler status # حالة المهام المجدولة
```

---

## 6) استكشاف الأخطاء

| المشكلة | الحل |
|---|---|
| `bench: command not found` | أضف `~/.local/bin` إلى PATH أو أعد تسجيل الدخول |
| خطأ في `bench get-app` | تحقق من الإنترنت وصلاحية مستودعات GitHub (private repos تحتاج token) |
| العربية تظهر مربعات في PDF | شغّل `bench --site <site> migrate` — الخطوط تُثبَّت تلقائياً |
|Supervisor لا يبدأ الخدمات | `sudo supervisorctl status` ثم `sudo supervisorctl restart all` |
| تعديلات JS لا تظهر | `bench --site <site> clear-cache` + hard refresh في المتصفح (Ctrl+Shift+R) |

---

## 7) ملاحظات للنشر على أي خادم

- جميع التطبيقات على GitHub: `github.com/ErpGenex/*`
- fork الخاص بـFrappe: `ErpGenex/frappe@version-15`
- متغيرات تحكم اختيارية:
  - `ERPGENEX_BRANCH` — فرع التطبيقات (افتراضي: `main`)
  - `ERPGENEX_ALLOW_PRODUCT_STACK=1` — لتفعيل تطبيق المنتج المدفوع
  - `OMNEXA_AUTO_GET_APPS=0` — لتعطيل الجلب التلقائي للتطبيقات

---

**الإصدار:** متوافق مع Frappe v15 · آخر تحديث: ديسمبر 2026
