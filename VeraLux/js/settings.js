window.VeraSettings = (() => {
    async function load() {
        const isAdmin = VeraApp.state.user.role === "admin";
        const [settingsRows, secretsStatus, adAccounts, usdtHist] = await Promise.all([
            VeraDB.select("system_settings", "select=*&id=eq.1"),
            VeraDB.rpc("get_secrets_status", { p_session_token: VeraDB.getSessionToken() }),
            VeraDB.select("fb_ad_accounts", "select=*&order=created_at.asc"),
            VeraDB.select("usdt_rate_history", "select=*&order=created_at.desc&limit=20")
        ]);

        const s = (settingsRows && settingsRows[0]) || {};
        VeraApp.state.settings = s;

        document.getElementById("set-usdt-rate").value = s.usdt_exchange_rate ?? 245;
        document.getElementById("set-company-name").value = s.company_name ?? "VeraLux";
        document.getElementById("set-pack-fee").value = s.default_packaging_fee_dzd ?? 50;
        document.getElementById("set-conf-fee").value = s.default_confirmation_fee_dzd ?? 100;
        document.getElementById("set-delay-days").value = s.delivery_delay_alert_days ?? 5;
        document.getElementById("set-morning-hr").value = s.cashbox_morning_hour ?? 8;
        document.getElementById("set-evening-hr").value = s.cashbox_evening_hour ?? 19;
        document.getElementById("set-gemini-model").value = s.gemini_model ?? "gemini-2.5-flash";
        document.getElementById("set-fb-version").value = s.fb_api_version ?? "v21.0";

        document.getElementById("fb-secret-status").innerHTML = secretsStatus?.fb_configured
            ? `<span class="text-success">مفعل (${VeraApp.esc(secretsStatus.fb_hint)})</span>`
            : `<span class="text-danger">غير مضاف بعد</span>`;
        document.getElementById("gem-secret-status").innerHTML = secretsStatus?.gemini_configured
            ? `<span class="text-success">مفعل (${VeraApp.esc(secretsStatus.gemini_hint)})</span>`
            : `<span class="text-danger">غير مضاف بعد</span>`;

        renderAdAccounts(adAccounts || []);
        renderUsdtHistory(usdtHist || []);

        if (isAdmin) {
            const users = await VeraDB.rpc("list_users", { p_session_token: VeraDB.getSessionToken() });
            renderUsers(users || []);
        } else {
            document.getElementById("set-users-tbody").innerHTML = `<tr><td colspan="5" class="text-muted">إدارة المستخدمين مخصصة للمدير فقط.</td></tr>`;
        }
    }

    function renderAdAccounts(list) {
        const tbody = document.getElementById("set-ad-accounts-tbody");
        if (list.length === 0) {
            tbody.innerHTML = `<tr><td colspan="4" class="text-muted" style="text-align:center;">لا يوجد حساب إعلاني مضاف بعد.</td></tr>`;
            return;
        }
        tbody.innerHTML = list.map(a => `
            <tr>
                <td>${VeraApp.esc(a.account_name)}</td>
                <td class="mono">${VeraApp.esc(a.ad_account_id)}</td>
                <td>${a.is_active ? `<span class="badge badge-success">مفعّل</span>` : `<span class="badge badge-danger">معطّل</span>`}</td>
                <td>
                    <button class="btn btn-sm" onclick="VeraSettings.toggleAdAcc('${a.id}', ${!a.is_active})">${a.is_active ? "تعطيل" : "تفعيل"}</button>
                    <button class="btn btn-danger btn-sm" onclick="VeraSettings.deleteAdAcc('${a.id}')">حذف</button>
                </td>
            </tr>
        `).join("");
    }

    function renderUsers(list) {
        const tbody = document.getElementById("set-users-tbody");
        tbody.innerHTML = list.map(u => `
            <tr>
                <td class="mono">${VeraApp.esc(u.username)}</td>
                <td>${VeraApp.esc(u.full_name)}</td>
                <td><span class="badge badge-gold">${VeraApp.esc(u.role)}</span></td>
                <td>${u.is_active ? `<span class="badge badge-success">نشط</span>` : `<span class="badge badge-danger">معطّل</span>`}</td>
                <td>
                    <button class="btn btn-sm" onclick="VeraSettings.toggleUser('${u.id}', ${!u.is_active})">${u.is_active ? "تعطيل" : "تفعيل"}</button>
                </td>
            </tr>
        `).join("");
    }

    function renderUsdtHistory(list) {
        const tbody = document.getElementById("set-usdt-history-tbody");
        if (list.length === 0) {
            tbody.innerHTML = `<tr><td colspan="3" class="text-muted" style="text-align:center;">لا توجد تغييرات مسجلة بعد.</td></tr>`;
            return;
        }
        tbody.innerHTML = list.map(h => `
            <tr>
                <td class="mono">${new Date(h.created_at).toLocaleDateString("ar-DZ")}</td>
                <td class="mono text-gold">${h.rate_dzd} دج</td>
                <td class="mono">${h.usdt_bought_amount ? h.usdt_bought_amount + " $" : "-"}</td>
            </tr>
        `).join("");
    }

    async function toggleAdAcc(id, newState) {
        try {
            await VeraDB.update("fb_ad_accounts", `id=eq.${id}`, { is_active: newState });
            VeraApp.toast("تم تحديث حالة الحساب الإعلاني", "ok");
            await load();
        } catch (err) {
            VeraApp.toast(err.message, "err");
        }
    }

    async function deleteAdAcc(id) {
        if (!confirm("هل تريد حذف هذا الحساب الإعلاني؟")) return;
        try {
            await VeraDB.remove("fb_ad_accounts", `id=eq.${id}`);
            VeraApp.toast("تم الحذف", "ok");
            await load();
        } catch (err) {
            VeraApp.toast(err.message, "err");
        }
    }

    async function toggleUser(uid, newState) {
        try {
            await VeraDB.rpc("toggle_user_status", {
                p_session_token: VeraDB.getSessionToken(),
                p_target_user_id: uid,
                p_is_active: newState
            });
            VeraApp.toast("تم تحديث حالة المستخدم", "ok");
            await load();
        } catch (err) {
            VeraApp.toast(err.message, "err");
        }
    }

    function openAddUserModal() {
        const html = `
            <form id="add-user-form">
                <div class="form-group">
                    <label>اسم المستخدم (للدخول) *</label>
                    <input type="text" id="new-u-username" required />
                </div>
                <div class="form-group">
                    <label>الاسم الكامل *</label>
                    <input type="text" id="new-u-fullname" required />
                </div>
                <div class="form-grid">
                    <div class="form-group">
                        <label>كلمة المرور *</label>
                        <input type="password" id="new-u-pass" required />
                    </div>
                    <div class="form-group">
                        <label>الصلاحية *</label>
                        <select id="new-u-role">
                            <option value="manager">مدير عمليات (manager)</option>
                            <option value="warehouse">مسؤول مستودع (warehouse)</option>
                            <option value="viewer">مشاهد (viewer)</option>
                            <option value="admin">مدير عام (admin)</option>
                        </select>
                    </div>
                </div>
                <div style="display:flex;justify-content:flex-end;gap:8px;margin-top:12px;">
                    <button type="button" class="btn" onclick="VeraApp.closeModal('generic-modal')">إلغاء</button>
                    <button type="submit" class="btn btn-gold">إنشاء الحساب</button>
                </div>
            </form>
        `;
        VeraApp.openModal("إضافة حساب موظف جديد", html);

        document.getElementById("add-user-form").addEventListener("submit", async (e) => {
            e.preventDefault();
            try {
                await VeraDB.rpc("create_user_account", {
                    p_session_token: VeraDB.getSessionToken(),
                    p_username: document.getElementById("new-u-username").value.trim(),
                    p_full_name: document.getElementById("new-u-fullname").value.trim(),
                    p_password: document.getElementById("new-u-pass").value,
                    p_role: document.getElementById("new-u-role").value
                });
                VeraApp.closeModal("generic-modal");
                VeraApp.toast("تم إنشاء المستخدم في قاعدة البيانات", "ok");
                await load();
            } catch (err) {
                VeraApp.toast(err.message, "err");
            }
        });
    }

    function bindEvents() {
        document.getElementById("btn-save-usdt").addEventListener("click", async () => {
            const rate = Number(document.getElementById("set-usdt-rate").value);
            const amt = Number(document.getElementById("set-usdt-bought").value || 0);
            try {
                await VeraDB.rpc("update_usdt_exchange_rate", {
                    p_session_token: VeraDB.getSessionToken(),
                    p_rate_dzd: rate,
                    p_usdt_amount: amt,
                    p_notes: null
                });
                document.getElementById("set-usdt-bought").value = "";
                VeraApp.toast("تم تحديث سعر الصرف في قاعدة البيانات", "ok");
                await load();
                await VeraApp.refreshTopbar();
            } catch (err) {
                VeraApp.toast(err.message, "err");
            }
        });

        document.getElementById("settings-general-form").addEventListener("submit", async (e) => {
            e.preventDefault();
            try {
                await VeraDB.update("system_settings", "id=eq.1", {
                    company_name: document.getElementById("set-company-name").value.trim() || "VeraLux",
                    default_packaging_fee_dzd: Number(document.getElementById("set-pack-fee").value || 0),
                    default_confirmation_fee_dzd: Number(document.getElementById("set-conf-fee").value || 0),
                    delivery_delay_alert_days: parseInt(document.getElementById("set-delay-days").value || "5", 10),
                    cashbox_morning_hour: parseInt(document.getElementById("set-morning-hr").value || "8", 10),
                    cashbox_evening_hour: parseInt(document.getElementById("set-evening-hr").value || "19", 10),
                    gemini_model: document.getElementById("set-gemini-model").value.trim() || "gemini-2.5-flash",
                    fb_api_version: document.getElementById("set-fb-version").value.trim() || "v21.0",
                    updated_at: new Date().toISOString()
                });
                VeraApp.toast("تم حفظ الإعدادات العامة بنجاح", "ok");
                await load();
                await VeraApp.refreshTopbar();
            } catch (err) {
                VeraApp.toast(err.message, "err");
            }
        });

        document.getElementById("btn-save-fb-token").addEventListener("click", async () => {
            const val = document.getElementById("set-fb-token").value.trim();
            if (val.length < 10) { VeraApp.toast("أدخل توكن فيسبوك صالحاً", "err"); return; }
            try {
                await VeraDB.rpc("update_secret_setting", {
                    p_session_token: VeraDB.getSessionToken(),
                    p_key: "fb_access_token",
                    p_value: val
                });
                document.getElementById("set-fb-token").value = "";
                VeraApp.toast("تم حفظ توكن فيسبوك بأمان في السيرفر", "ok");
                await load();
            } catch (err) {
                VeraApp.toast(err.message, "err");
            }
        });

        document.getElementById("btn-save-gem-key").addEventListener("click", async () => {
            const val = document.getElementById("set-gem-key").value.trim();
            if (val.length < 10) { VeraApp.toast("أدخل مفتاح Gemini صالحاً", "err"); return; }
            try {
                await VeraDB.rpc("update_secret_setting", {
                    p_session_token: VeraDB.getSessionToken(),
                    p_key: "gemini_api_key",
                    p_value: val
                });
                document.getElementById("set-gem-key").value = "";
                VeraApp.toast("تم حفظ مفتاح Gemini بأمان في السيرفر", "ok");
                await load();
            } catch (err) {
                VeraApp.toast(err.message, "err");
            }
        });

        document.getElementById("btn-add-ad-acc").addEventListener("click", async () => {
            const name = document.getElementById("new-ad-acc-name").value.trim();
            const id = document.getElementById("new-ad-acc-id").value.trim();
            if (!name || !id) { VeraApp.toast("أدخل اسم الحساب ومعرف الحساب الإعلاني", "err"); return; }
            try {
                await VeraDB.insert("fb_ad_accounts", { account_name: name, ad_account_id: id });
                document.getElementById("new-ad-acc-name").value = "";
                document.getElementById("new-ad-acc-id").value = "";
                VeraApp.toast("تمت إضافة الحساب الإعلاني", "ok");
                await load();
            } catch (err) {
                VeraApp.toast(err.message, "err");
            }
        });

        document.getElementById("btn-add-user").addEventListener("click", openAddUserModal);

        document.getElementById("change-password-form").addEventListener("submit", async (e) => {
            e.preventDefault();
            try {
                await VeraDB.rpc("change_my_password", {
                    p_session_token: VeraDB.getSessionToken(),
                    p_old_password: document.getElementById("old-pass").value,
                    p_new_password: document.getElementById("new-pass").value
                });
                document.getElementById("old-pass").value = "";
                document.getElementById("new-pass").value = "";
                VeraApp.toast("تم تغيير كلمة المرور بنجاح", "ok");
            } catch (err) {
                VeraApp.toast(err.message, "err");
            }
        });
    }

    return { load, bindEvents, toggleAdAcc, deleteAdAcc, toggleUser };
})();
