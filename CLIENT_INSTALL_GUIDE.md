# دليل تثبيت ERPGenex — للعميل

دليل بسيط لتجهيز سيرفر Ubuntu وتثبيت نظام ERPGenex عليه تلقائياً.

---

## ١) المتطلبات

- سيرفر أو جهاز كمبيوتر عليه **Ubuntu Server 22.04 أو 24.04** (تثبيت نظيف يفضّل)
- ذاكرة عشوائية: **4 جيجا بايت** على الأقل (8 جيجا أفضل)
- مساحة تخزين: **40 جيجا بايت** على الأقل
- اتصال إنترنت أثناء التثبيت
- عنوان IP ثابت للسيرفر (أو دومين يشاور عليه)

---

## ٢) تجهيز السيرفر (أول مرة فقط)

بعد تنصيب Ubuntu والدخول عليه بحساب عادي بصلاحيات sudo:

```bash
# تحديث النظام
sudo apt update && sudo apt -y upgrade

# (اختياري) تفعيل الدخول كـ root عبر SSH
sudo passwd root
sudo nano /etc/ssh/sshd_config
# غيّر السطر: PermitRootLogin yes
sudo systemctl restart ssh
```

---

## ٣) تشغيل المثبّت

سجّل الدخول كـ **root** (أو نفّذ الأوامر بـ sudo) ثم نفّذ هذا الأمر فقط:

```bash
curl -fsSL https://raw.githubusercontent.com/ErpGenex/public-scripts/main/erpgenex_auto_installer.py -o /root/installer.py && python3 /root/installer.py
```

**مع أتمتة n8n** (اختياري — يثبّت منصة n8n على المنفذ 5678):

```bash
python3 /root/installer.py --with-n8n
```

المثبّت يقوم تلقائياً بكل شيء:

- تثبيت جميع المتطلبات (Python, Node.js, MariaDB, Redis, Nginx...)
- تجهيز قاعدة البيانات
- تثبيت Framework + **18 تطبيق ERPGenex**
- إنشاء الموقع وإعداد لوحة التحكم
- تشغيل الخدمات (Web + Socket + Workers + Redis)

⏱️ **المدة المتوقعة: 15 – 30 دقيقة** حسب سرعة الإنترنت والسيرفر.

> لا تغلق النافذة ولا توقف العملية حتى تظهر رسالة `installation complete`.

---

## ٤) بعد انتهاء التثبيت

سيطبع المثبّت في النهاية البيانات التالية — **احفظها فوراً**:

```
🌐  URL            : http://<IP-السيرفر>/
🔐  Administrator  : Administrator / <كلمة-المرور>
🗄️  MariaDB admin  : erpgenex / <كلمة-المرور>
```

### للتجربة السريعة:

افتح المتصفح على `http://<IP-السيرفر>/` وسجّل الدخول بـ:

- **User:** `Administrator`
- **Password:** الكلمة التي ظهرت في نهاية التثبيت

---

## ٥) ملاحظات مهمة

| الملاحظة | التفصيل |
|----------|---------|
| إعادة تشغيل المثبّت | آمن — يتخطى الخطوات المنجزة ويكمل من حيث توقف |
| كلمة مرور المدير | إذا كان الموقع موجوداً مسبقاً، استرجعها بـ `bench --site erpgenex.local.site set-admin-password` |
| نسخة Ubuntu | 22.04 و 24.04 مدعومتان ومُختبرتان |
| نسخة Frappe | `version-15` (فرع ErpGenex الخاص) |

---

## ٦) استكشاف الأخطاء (اختياري)

إذا توقف التثبيت بخطأ:

```bash
# سجل آخر تشغيل
cat /root/installer*.log | tail -50

# حالة الخدمات
supervisorctl status
systemctl status nginx mariadb

# سجلات Bench
ls /home/frappeuser/frappe-bench/logs/
```

ثم أعد تشغيل نفس أمر التثبيت — المثبّت يكمل من حيث توقف.

---

**للدعم الفني:** فريق ErpGenex
