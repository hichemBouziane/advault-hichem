document.addEventListener("DOMContentLoaded", async () => {
    const setupWarn = document.getElementById("setup-warning");
    const errBox = document.getElementById("login-error");
    const form = document.getElementById("login-form");
    const btn = document.getElementById("login-btn");
    const connDot = document.getElementById("conn-dot");
    const connText = document.getElementById("conn-text");

    function showError(msg) {
        errBox.textContent = msg;
        errBox.style.display = "block";
    }

    const env = VeraDB.getEnv();
    if (!env.isConfigured) {
        setupWarn.style.display = "block";
        connDot.className = "dot err";
        connText.textContent = "بانتظار ضبط ملف env.js";
        btn.disabled = true;
        return;
    }

    VeraDB.startWatchdog();
    const ping = await VeraDB.pingDbRaw();
    if (ping.ok) {
        connDot.className = "dot ok";
        connText.textContent = "متصل بقاعدة البيانات مباشرة";
    } else {
        connDot.className = "dot err";
        connText.textContent = "تعذر الاتصال بـ Supabase";
        VeraDB.showDisconnectOverlay("تعذر الاتصال بقاعدة البيانات. تأكد من الإنترنت وتشغيل السكربت في Supabase.");
    }

    // إذا كان هناك توكن جلسة نشط، تحقق منه في السيرفر وأعد التوجيه
    const existingToken = VeraDB.getSessionToken();
    if (existingToken && ping.ok) {
        try {
            const rows = await VeraDB.rpc("verify_session_role", {
                p_session_token: existingToken,
                p_allowed_roles: ["admin", "manager", "warehouse", "viewer"]
            });
            if (Array.isArray(rows) && rows[0] && rows[0].valid) {
                window.location.replace("index.html");
                return;
            }
            VeraDB.setSessionToken(null);
        } catch {
            VeraDB.setSessionToken(null);
        }
    }

    form.addEventListener("submit", async (e) => {
        e.preventDefault();
        errBox.style.display = "none";
        const username = document.getElementById("username").value.trim();
        const password = document.getElementById("password").value;

        if (!username || !password) {
            showError("يرجى إدخال اسم المستخدم وكلمة المرور.");
            return;
        }

        btn.disabled = true;
        btn.textContent = "جاري التحقق من السيرفر...";
        try {
            const res = await VeraDB.rpc("verify_user_login", {
                p_username: username,
                p_password: password
            });
            if (!Array.isArray(res) || res.length === 0 || !res[0].session_token) {
                showError("بيانات الدخول غير صحيحة أو الحساب معطّل.");
                btn.disabled = false;
                btn.textContent = "دخول آمن للنظام";
                return;
            }

            // نحفظ التوكن فقط في sessionStorage (لا أدوار ولا بيانات حساسة في الكاش)
            VeraDB.setSessionToken(res[0].session_token);
            window.location.replace("index.html");
        } catch (err) {
            showError("حدث خطأ أثناء تسجيل الدخول: " + err.message);
            btn.disabled = false;
            btn.textContent = "دخول آمن للنظام";
        }
    });
});
