/**
 * VeraLux Database Client & Live Connection Watchdog
 * - بدون أي تخزين مؤقت (No Cache / No LocalStorage Data)
 * - يراقب الاتصال بقاعدة البيانات لحظياً ويوقف الواجهة بدائرة انتظار عند انقطاع الاتصال
 * - يمرر توكن الجلسة x-session-token مع كل طلب لتطبيق جدار الحماية RLS
 */

(function () {
    const SESSION_KEY = "veralux_session_token";
    let isDisconnected = false;
    let reconnectTimer = null;
    let heartbeatTimer = null;

    function getEnv() {
        const env = window.VERALUX_ENV || {};
        const url = (env.SUPABASE_URL || "").replace(/\/+$/, "");
        const key = (env.SUPABASE_ANON_KEY || "").trim();
        const isConfigured =
            url.startsWith("https://") &&
            !url.includes("YOUR_PROJECT_ID") &&
            key.length > 20 &&
            !key.includes("YOUR_SUPABASE_ANON_KEY");
        return { url, key, isConfigured };
    }

    function getSessionToken() {
        try {
            const ls = localStorage.getItem(SESSION_KEY);
            if (ls) return ls;
        } catch { /* ignore */ }
        try {
            const ss = sessionStorage.getItem(SESSION_KEY);
            if (ss) return ss;
        } catch { /* ignore */ }
        // دعم فتح الملفات مباشرة عبر file:/// في المتصفح حيث قد يُعزل sessionStorage بين الصفحات
        try {
            if (window.name && window.name.startsWith("VLX_TOK:")) {
                const tok = window.name.slice(8).trim();
                if (tok) {
                    try { sessionStorage.setItem(SESSION_KEY, tok); } catch { /* ignore */ }
                    return tok;
                }
            }
        } catch { /* ignore */ }
        return "";
    }

    function setSessionToken(token) {
        if (token) {
            try { localStorage.setItem(SESSION_KEY, token); } catch { /* ignore */ }
            try { sessionStorage.setItem(SESSION_KEY, token); } catch { /* ignore */ }
            try { window.name = "VLX_TOK:" + token; } catch { /* ignore */ }
        } else {
            try { localStorage.removeItem(SESSION_KEY); } catch { /* ignore */ }
            try { sessionStorage.removeItem(SESSION_KEY); } catch { /* ignore */ }
            try {
                if (window.name && window.name.startsWith("VLX_TOK:")) window.name = "";
            } catch { /* ignore */ }
        }
    }

    function ensureConnectionOverlay() {
        let overlay = document.getElementById("vlx-connection-overlay");
        if (overlay) return overlay;

        overlay = document.createElement("div");
        overlay.id = "vlx-connection-overlay";
        overlay.style.cssText = [
            "position:fixed", "inset:0", "z-index:99999",
            "background:rgba(9,13,22,0.92)", "backdrop-filter:blur(10px)",
            "display:none", "flex-direction:column", "align-items:center", "justify-content:center",
            "color:#f8fafc", "font-family:'Cairo',sans-serif", "text-align:center", "padding:24px"
        ].join(";");
        overlay.innerHTML = `
            <div style="width:64px;height:64px;border:4px solid rgba(212,175,55,0.25);border-top-color:#d4af37;border-radius:50%;animation:vlxSpin 0.9s linear infinite;margin-bottom:20px;"></div>
            <h2 style="margin:0 0 8px;font-size:1.35rem;color:#facc15;">انقطع الاتصال بقاعدة البيانات</h2>
            <p id="vlx-conn-msg" style="margin:0;color:#cbd5e1;max-width:420px;line-height:1.7;">
                تم إيقاف العمل مؤقتاً لحماية سلامة الحسابات ومنع العمل دون اتصال. جاري إعادة الاتصال بـ Supabase...
            </p>
        `;
        if (!document.getElementById("vlx-spin-style")) {
            const st = document.createElement("style");
            st.id = "vlx-spin-style";
            st.textContent = "@keyframes vlxSpin { to { transform: rotate(360deg); } }";
            document.head.appendChild(st);
        }
        document.body.appendChild(overlay);
        return overlay;
    }

    function showDisconnectOverlay(msg) {
        isDisconnected = true;
        const ov = ensureConnectionOverlay();
        if (msg) {
            const p = document.getElementById("vlx-conn-msg");
            if (p) p.textContent = msg;
        }
        ov.style.display = "flex";
        startReconnectLoop();
    }

    function hideDisconnectOverlay() {
        isDisconnected = false;
        const ov = document.getElementById("vlx-connection-overlay");
        if (ov) ov.style.display = "none";
        if (reconnectTimer) {
            clearInterval(reconnectTimer);
            reconnectTimer = null;
        }
    }

    async function pingDbRaw() {
        const { url, key, isConfigured } = getEnv();
        if (!isConfigured) return { configured: false, ok: false };
        if (!navigator.onLine) return { configured: true, ok: false };

        const controller = new AbortController();
        const tid = setTimeout(() => controller.abort(), 7000);
        try {
            const res = await fetch(`${url}/rest/v1/rpc/ping_db`, {
                method: "POST",
                cache: "no-store",
                signal: controller.signal,
                headers: {
                    "apikey": key,
                    "Authorization": `Bearer ${key}`,
                    "Content-Type": "application/json",
                    "Cache-Control": "no-cache, no-store, must-revalidate",
                    "Pragma": "no-cache"
                },
                body: "{}"
            });
            clearTimeout(tid);
            return { configured: true, ok: res.ok };
        } catch {
            clearTimeout(tid);
            return { configured: true, ok: false };
        }
    }

    function startReconnectLoop() {
        if (reconnectTimer) return;
        reconnectTimer = setInterval(async () => {
            const st = await pingDbRaw();
            if (st.ok) {
                hideDisconnectOverlay();
                window.dispatchEvent(new CustomEvent("vlx:reconnected"));
            }
        }, 3000);
    }

    function startWatchdog() {
        window.addEventListener("offline", () => {
            showDisconnectOverlay("لا يوجد اتصال بالإنترنت. تم تجميد النظام حتى يعود الاتصال بقاعدة البيانات.");
        });
        window.addEventListener("online", async () => {
            const st = await pingDbRaw();
            if (st.ok) hideDisconnectOverlay();
        });
        if (!heartbeatTimer) {
            heartbeatTimer = setInterval(async () => {
                if (document.visibilityState === "hidden") return;
                const { isConfigured } = getEnv();
                if (!isConfigured) return;
                const st = await pingDbRaw();
                if (!st.ok) {
                    showDisconnectOverlay("تعذر الوصول إلى خادم Supabase. جاري محاولة استعادة الاتصال...");
                } else if (isDisconnected) {
                    hideDisconnectOverlay();
                }
            }, 15000);
        }
    }

    async function request(path, options = {}) {
        const { url, key, isConfigured } = getEnv();
        if (!isConfigured) {
            throw new Error("ENV_NOT_CONFIGURED");
        }
        if (!navigator.onLine) {
            showDisconnectOverlay("لا يوجد اتصال بالإنترنت. النظام متوقف مؤقتاً.");
            throw new Error("OFFLINE");
        }

        const headers = {
            "apikey": key,
            "Authorization": `Bearer ${key}`,
            "Content-Type": "application/json",
            "Cache-Control": "no-cache, no-store, must-revalidate",
            "Pragma": "no-cache",
            ...(options.headers || {})
        };

        const token = getSessionToken();
        if (token) {
            headers["x-session-token"] = token;
        }

        const controller = new AbortController();
        const timeoutMs = options.timeoutMs || 35000;
        const tid = setTimeout(() => controller.abort(), timeoutMs);

        let res;
        try {
            res = await fetch(`${url}${path}`, {
                method: options.method || "GET",
                cache: "no-store",
                signal: controller.signal,
                headers,
                body: options.body !== undefined ? JSON.stringify(options.body) : undefined
            });
            clearTimeout(tid);
        } catch (err) {
            clearTimeout(tid);
            showDisconnectOverlay("فُقد الاتصال بقاعدة البيانات. جاري إعادة المحاولة...");
            throw new Error("NETWORK_ERROR: " + (err.message || "Connection failed"));
        }

        if (res.status >= 502 && res.status <= 504) {
            showDisconnectOverlay("خادم قاعدة البيانات لا يستجيب حالياً. جاري إعادة الاتصال...");
            throw new Error("GATEWAY_ERROR_" + res.status);
        }

        const text = await res.text();
        let data = null;
        try {
            data = text ? JSON.parse(text) : null;
        } catch {
            data = text;
        }

        if (!res.ok) {
            const msg = (data && (data.message || data.error || data.hint)) || `HTTP ${res.status}`;
            throw new Error(msg);
        }
        return data;
    }

    window.VeraDB = {
        getEnv,
        getSessionToken,
        setSessionToken,
        startWatchdog,
        pingDbRaw,
        showDisconnectOverlay,
        hideDisconnectOverlay,
        async rpc(fnName, params = {}, timeoutMs = 35000) {
            return request(`/rest/v1/rpc/${fnName}`, {
                method: "POST",
                body: params,
                timeoutMs
            });
        },
        async select(table, query = "select=*") {
            return request(`/rest/v1/${table}?${query}`, { method: "GET" });
        },
        async insert(table, rows) {
            return request(`/rest/v1/${table}`, {
                method: "POST",
                headers: { "Prefer": "return=representation" },
                body: rows
            });
        },
        async update(table, matchQuery, patch) {
            return request(`/rest/v1/${table}?${matchQuery}`, {
                method: "PATCH",
                headers: { "Prefer": "return=representation" },
                body: patch
            });
        },
        async remove(table, matchQuery) {
            return request(`/rest/v1/${table}?${matchQuery}`, {
                method: "DELETE",
                headers: { "Prefer": "return=representation" }
            });
        }
    };
})();
