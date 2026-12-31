window.VeraApp = (() => {
    const state = {
        user: null,
        settings: {},
        currentView: "dashboard",
        adsChart: null,
        donutChart: null,
        isAutoSyncing: false,
        pendingChanges: [],
        pendingSnoozed: false
    };

    const viewTitles = {
        dashboard: "الرئيسية والملخص المالي",
        ledger: "⚡ السجل الشامل لجميع الحسابات",
        ads: "إعلانات فيسبوك ومصاريف الـ USDT",
        warehouse: "المستودع البسيط والسلع",
        excel: "شركة التوصيل واستخراج الإكسال",
        finance: "المالية، الديون والصندوق",
        forecast: "التنبؤات والمستشار الذكي Gemini AI",
        settings: "الإعدادات الديناميكية والحسابات"
    };

    function esc(str) {
        return String(str ?? "").replace(/[&<>"']/g, c => ({
            "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;"
        })[c]);
    }

    function fmtMoney(val) {
        const n = Number(val || 0);
        return `${n.toLocaleString("en-US", { maximumFractionDigits: 0 })} دج`;
    }

    function toast(msg, type = "ok") {
        const box = document.getElementById("toast-container");
        const el = document.createElement("div");
        el.className = `toast ${type}`;
        el.textContent = msg;
        box.appendChild(el);
        setTimeout(() => el.remove(), 4500);
    }

    function openModal(title, bodyHtml) {
        document.getElementById("generic-modal-title").textContent = title;
        document.getElementById("generic-modal-body").innerHTML = bodyHtml;
        document.getElementById("generic-modal").classList.add("open");
    }

    function closeModal(id) {
        document.getElementById(id).classList.remove("open");
        if (id === "generic-modal") {
            const card = document.querySelector("#generic-modal .modal-card");
            if (card) card.style.maxWidth = "";
        }
    }

    async function refreshTopbar() {
        const [setRows, cbRows, pendRows] = await Promise.all([
            VeraDB.select("system_settings", "select=*&id=eq.1"),
            VeraDB.select("cashbox_state", "select=*&id=eq.1"),
            VeraDB.select("pending_change_items", "select=*&status=eq.pending&order=created_at.desc").catch(() => [])
        ]);
        if (setRows && setRows[0]) {
            state.settings = setRows[0];
            document.getElementById("brand-company-name").textContent = state.settings.company_name || "VeraLux";
            document.getElementById("pill-usdt-rate").textContent = `سعر USDT: ${state.settings.usdt_exchange_rate} دج`;
        }
        if (cbRows && cbRows[0]) {
            document.getElementById("pill-cashbox").textContent = `الصندوق: ${fmtMoney(cbRows[0].current_balance_dzd)}`;
        }
        state.pendingChanges = pendRows || [];
        renderPendingChangeUI();
    }

    function renderPendingChangeUI() {
        const pill = document.getElementById("pill-pending-change");
        const banner = document.getElementById("global-pending-change-banner");
        const items = state.pendingChanges || [];
        const total = items.reduce((s, x) => s + Number(x.change_amount_dzd || 0), 0);

        if (pill) {
            if (items.length > 0) {
                pill.style.display = "inline-flex";
                pill.textContent = `🪙 صرف معلّق: ${fmtMoney(total)} (${items.length})`;
            } else {
                pill.style.display = "none";
            }
        }

        if (!banner) return;
        if (items.length === 0 || state.pendingSnoozed) {
            banner.style.display = "none";
            banner.innerHTML = "";
            return;
        }

        banner.style.display = "block";
        banner.innerHTML = items.map(it => {
            const unknownCost = it.actual_cost_dzd === null || it.actual_cost_dzd === undefined;
            const amountLabel = unknownCost
                ? `بانتظار تحديد التكلفة (المسحوب: ${fmtMoney(it.withdrawn_amount_dzd)})`
                : `الباقي الواجب تسويته: <strong>${fmtMoney(it.change_amount_dzd)}</strong>`;
            return `
                <div class="alert-banner warning" style="flex-wrap:wrap;align-items:center;">
                    <div>
                        <strong>🪙 لا تنسَ الصرف المعلّق — ${esc(it.reason)}</strong>
                        <span class="text-muted" style="font-size:0.8rem;"> (${esc(it.tx_date)})</span><br/>
                        <span style="font-size:0.88rem;">${amountLabel}</span>
                    </div>
                    <div style="display:flex;gap:6px;flex-wrap:wrap;">
                        ${unknownCost
                            ? `<button class="btn btn-gold btn-sm" onclick="VeraApp.editPendingChangeCost('${it.id}', ${Number(it.withdrawn_amount_dzd)})">✏️ إدخال التكلفة الفعلية</button>`
                            : `
                                <button class="btn btn-success btn-sm" onclick="VeraApp.resolvePendingChange('${it.id}', 'returned_cashbox')">✅ أعدته للصندوق</button>
                                <button class="btn btn-danger btn-sm" onclick="VeraApp.resolvePendingChange('${it.id}', 'personal_debt')">👤 دين عليّ (نفسي)</button>
                                <button class="btn btn-sm" onclick="VeraApp.resolvePendingChange('${it.id}', 'company_expense')">🧾 مصروف شركة</button>
                              `}
                        <button class="btn btn-sm" onclick="VeraApp.snoozePendingChangeBanner()">⏰ ذكّرني لاحقاً</button>
                    </div>
                </div>
            `;
        }).join("");
    }

    function snoozePendingChangeBanner() {
        state.pendingSnoozed = true;
        renderPendingChangeUI();
    }

    function openNewPendingChangeModal() {
        const today = new Date().toLocaleDateString("en-CA", { timeZone: "Africa/Algiers" });
        const html = `
            <form id="pc-add-form">
                <div class="form-group">
                    <label>سبب السحب / ماذا ستشتري؟ *</label>
                    <input type="text" id="pc-reason" required placeholder="مثال: شراء 20 موقد + توصيل" />
                </div>
                <div class="form-grid">
                    <div class="form-group">
                        <label>المبلغ المسحوب فعلياً من الصندوق (دج) *</label>
                        <input type="number" id="pc-withdrawn" min="1" step="1" required placeholder="28000" />
                    </div>
                    <div class="form-group">
                        <label>التكلفة المتوقعة (دج) — اتركها فارغة إن كنت لا تعرفها بعد</label>
                        <input type="number" id="pc-actual" min="0" step="1" placeholder="27250" />
                    </div>
                </div>
                <div class="form-group">
                    <label>التاريخ *</label>
                    <input type="date" id="pc-date" value="${today}" required />
                </div>
                <div id="pc-preview-note" class="alert-banner warning" style="display:none;margin-top:8px;"></div>
                <div style="display:flex;justify-content:flex-end;gap:8px;margin-top:12px;">
                    <button type="button" class="btn" onclick="VeraApp.closeModal('generic-modal')">إلغاء</button>
                    <button type="submit" class="btn btn-gold">💾 سحب وحفظ الباقي كمعلّق</button>
                </div>
            </form>
        `;
        openModal("🛒 سحب مال لشراء سلعة (الصرف المعلّق)", html);

        const wInp = document.getElementById("pc-withdrawn");
        const aInp = document.getElementById("pc-actual");
        const pNote = document.getElementById("pc-preview-note");
        const updatePreview = () => {
            const w = Number(wInp.value || 0);
            const aRaw = aInp.value.trim();
            if (w <= 0) { pNote.style.display = "none"; return; }
            if (aRaw === "") {
                pNote.style.display = "block";
                pNote.textContent = `سيُخصم ${fmtMoney(w)} من الصندوق، وسيبقى كتذكير حتى تُدخل التكلفة الفعلية بعد العودة.`;
                return;
            }
            const a = Number(aRaw);
            const diff = w - a;
            pNote.style.display = "block";
            pNote.textContent = diff > 0
                ? `سيُخصم ${fmtMoney(w)} من الصندوق، وسيُحفظ ${fmtMoney(diff)} كصرف معلّق ليذكرك النظام بإعادته.`
                : `لا يوجد صرف باقٍ (التكلفة تطابق المبلغ المسحوب).`;
        };
        wInp.addEventListener("input", updatePreview);
        aInp.addEventListener("input", updatePreview);

        document.getElementById("pc-add-form").addEventListener("submit", async (e) => {
            e.preventDefault();
            const aRaw = document.getElementById("pc-actual").value.trim();
            try {
                await VeraDB.rpc("create_pending_change", {
                    p_session_token: VeraDB.getSessionToken(),
                    p_reason: document.getElementById("pc-reason").value.trim(),
                    p_withdrawn_dzd: Number(document.getElementById("pc-withdrawn").value),
                    p_actual_cost_dzd: aRaw === "" ? null : Number(aRaw),
                    p_tx_date: document.getElementById("pc-date").value
                });
                state.pendingSnoozed = false;
                closeModal("generic-modal");
                toast("تم خصم المبلغ من الصندوق وحفظ الصرف المعلّق بنجاح", "ok");
                await refreshTopbar();
                if (state.currentView === "finance" || state.currentView === "dashboard") {
                    await switchView(state.currentView);
                }
            } catch (err) {
                toast(err.message, "err");
            }
        });
    }

    async function editPendingChangeCost(itemId, maxWithdrawn) {
        const val = prompt(`أدخل التكلفة الفعلية الحقيقية للشراء (بين 0 و ${maxWithdrawn} دج):`);
        if (val === null || val.trim() === "") return;
        const num = Number(val);
        if (!Number.isFinite(num) || num < 0 || num > maxWithdrawn) {
            toast("يرجى إدخال رقم صحيح بين 0 والمبلغ المسحوب.", "err");
            return;
        }
        try {
            await VeraDB.rpc("update_pending_change_cost", {
                p_session_token: VeraDB.getSessionToken(),
                p_item_id: itemId,
                p_actual_cost_dzd: num
            });
            state.pendingSnoozed = false;
            toast("تم تحديث التكلفة الفعلية وحساب الباقي المعلّق", "ok");
            await refreshTopbar();
            if (state.currentView === "finance") await VeraFinance.load();
        } catch (err) {
            toast(err.message, "err");
        }
    }

    async function resolvePendingChange(itemId, resolution) {
        const confirmMsgs = {
            returned_cashbox: "هل تريد إرجاع هذا الباقي إلى الصندوق الآن؟",
            personal_debt: "هل تريد تحويل هذا الباقي كدين شخصي عليك (هشام انا)؟",
            company_expense: "هل تريد تسجيل هذا الباقي كمصروف للشركة وإغلاق التذكير؟"
        };
        if (!confirm(confirmMsgs[resolution] || "تأكيد التسوية؟")) return;
        try {
            await VeraDB.rpc("resolve_pending_change", {
                p_session_token: VeraDB.getSessionToken(),
                p_item_id: itemId,
                p_resolution: resolution,
                p_note: null
            });
            toast("تمت تسوية الصرف المعلّق بنجاح", "ok");
            await refreshTopbar();
            if (state.currentView === "finance" || state.currentView === "dashboard") {
                await switchView(state.currentView);
            }
        } catch (err) {
            toast(err.message, "err");
        }
    }

    async function loadDashboard() {
        const monthStart = new Date().toLocaleDateString("en-CA", { timeZone: "Africa/Algiers" }).slice(0, 7) + "-01";
        const [snap, recentAds, openDebts, recentPayouts, directSalesRows] = await Promise.all([
            VeraDB.rpc("get_financial_forecast_snapshot", { p_session_token: VeraDB.getSessionToken() }),
            VeraDB.select("fb_ads_insights", "select=insight_date,spend_usd&order=insight_date.desc&limit=300"),
            VeraDB.select("debts", "select=direction,currency,remaining_amount_dzd&status=neq.paid"),
            VeraDB.select("payout_batches", "select=payout_date,total_net_recouvert_dzd,net_profit_dzd&order=payout_date.desc&limit=30"),
            VeraDB.select("direct_sales", `select=sale_date,net_received_dzd,net_profit_dzd&sale_date=gte.${monthStart}`).catch(() => [])
        ]);

        if (!snap) return;

        // التنبيهات الذكية
        const alertsBox = document.getElementById("dash-alerts");
        const alerts = snap.alerts || [];
        alertsBox.innerHTML = alerts.map(a => `
            <div class="alert-banner ${a.level === "danger" ? "danger" : "warning"}">
                <div><strong>⚠️ ${esc(a.title)}:</strong> ${esc(a.message)}</div>
                <button class="btn btn-sm" onclick="VeraApp.switchView('forecast')">فتح التنبؤات</button>
            </div>
        `).join("");

        const dsNetRec = (directSalesRows || []).reduce((s, r) => s + Number(r.net_received_dzd || 0), 0);
        const dsProfit = (directSalesRows || []).reduce((s, r) => s + Number(r.net_profit_dzd || 0), 0);

        const mp = Number(snap.month_net_profit_dzd || 0) + dsProfit;
        const mpEl = document.getElementById("dash-month-profit");
        mpEl.textContent = fmtMoney(mp);
        mpEl.className = "kpi-value " + (mp >= 0 ? "text-success" : "text-danger");

        document.getElementById("dash-today-fb").textContent = `${Number(snap.today_fb_usd || 0).toFixed(2)} $`;
        document.getElementById("dash-today-fb-dzd").textContent = `المعادل: ${fmtMoney(snap.today_fb_dzd)}`;
        document.getElementById("dash-cashbox").textContent = fmtMoney(snap.cashbox_balance_dzd);
        document.getElementById("dash-last-payout").textContent = snap.last_payout_date
            ? `آخر استخراج مال: ${snap.last_payout_date} (منذ ${snap.days_since_payout} يوم)`
            : "لم يُسجل استخراج مال بعد";

        document.getElementById("dash-stock-out").textContent = `${snap.stock_out_qty} قطعة`;
        document.getElementById("dash-stock-out-val").textContent = `القيمة التقديرية: ${fmtMoney(snap.stock_out_est_net_dzd)}`;

        document.getElementById("dash-month-recouvert").textContent = fmtMoney(snap.month_net_recouvert_dzd);
        document.getElementById("dash-month-fb").textContent = `${Number(snap.month_fb_usd || 0).toFixed(2)} $`;
        document.getElementById("dash-month-fb-dzd").textContent = `${fmtMoney(snap.month_fb_dzd)}`;

        // فصل ديون الدينار عن ديون الـ USDT مع إظهار المعادل بالدينار تحت الدولار بكتابة صغيرة
        const rate = Number(snap.usdt_exchange_rate || state.settings?.usdt_exchange_rate || 245);
        const sumDebt = (dir, cur) => (openDebts || [])
            .filter(d => d.direction === dir && (d.currency || "DZD") === cur)
            .reduce((s, d) => s + Number(d.remaining_amount_dzd || 0), 0);

        const byMeDzd = sumDebt("owed_by_me", "DZD");
        const byMeUsdt = sumDebt("owed_by_me", "USDT");
        const toMeDzd = sumDebt("owed_to_me", "DZD");
        const toMeUsdt = sumDebt("owed_to_me", "USDT");

        document.getElementById("dash-owed-by-me").textContent = fmtMoney(byMeDzd);
        document.getElementById("dash-owed-by-me-usdt").innerHTML = byMeUsdt > 0
            ? `<div class="mono text-danger" style="font-weight:700;font-size:0.95rem;margin-top:4px;">$${byMeUsdt.toFixed(2)} USDT</div>
               <div class="text-muted" style="font-size:0.74rem;">المعادل: ${fmtMoney(byMeUsdt * rate)} (سعر ${rate})</div>`
            : `<span class="text-muted" style="font-size:0.76rem;">لا توجد ديون USDT</span>`;

        document.getElementById("dash-owed-to-me").textContent = fmtMoney(toMeDzd);
        document.getElementById("dash-owed-to-me-usdt").innerHTML = toMeUsdt > 0
            ? `<div class="mono text-success" style="font-weight:700;font-size:0.95rem;margin-top:4px;">$${toMeUsdt.toFixed(2)} USDT</div>
               <div class="text-muted" style="font-size:0.74rem;">المعادل: ${fmtMoney(toMeUsdt * rate)} (سعر ${rate})</div>`
            : `<span class="text-muted" style="font-size:0.76rem;">لا توجد ديون USDT</span>`;

        // تفصيل معادلة الفائدة الشهرية
        document.getElementById("dash-formula-breakdown").innerHTML = `
            <tr><td>(+) صافي مداخيل شركة التوصيل (بعد التوصيل)</td><td class="mono text-success">+${fmtMoney(snap.month_net_recouvert_dzd)}</td></tr>
            ${dsProfit !== 0 ? `<tr><td>(+) ربح المبيعات المباشرة وساعي البريد</td><td class="mono ${dsProfit >= 0 ? "text-success" : "text-danger"}">${dsProfit >= 0 ? "+" : ""}${fmtMoney(dsProfit)}</td></tr>` : ""}
            <tr><td>(-) تكلفة التغليف</td><td class="mono text-danger">-${fmtMoney(snap.month_packaging_dzd)}</td></tr>
            <tr><td>(-) تكلفة تأكيد الطلبيات</td><td class="mono text-danger">-${fmtMoney(snap.month_confirmation_dzd)}</td></tr>
            <tr><td>(-) ثمن شراء البضاعة المباعة</td><td class="mono text-danger">-${fmtMoney(snap.month_product_cost_dzd)}</td></tr>
            <tr><td>(-) مصاريف إعلانات فيسبوك (${Number(snap.month_fb_usd || 0).toFixed(2)} $ × ${snap.usdt_exchange_rate})</td><td class="mono text-danger">-${fmtMoney(snap.month_fb_dzd)}</td></tr>
            <tr><td>(-) المصاريف اليومية وعجز الصندوق</td><td class="mono text-danger">-${fmtMoney(snap.month_daily_expenses_dzd)}</td></tr>
            <tr style="background:rgba(212,175,55,0.08);">
                <td><strong>(=) صافي الفائدة الحقيقية هذا الشهر</strong></td>
                <td class="mono ${mp >= 0 ? "text-success" : "text-danger"}" style="font-weight:800;font-size:1rem;">${fmtMoney(mp)}</td>
            </tr>
        `;

        // أداء المنتجات
        const pRows = snap.product_performance_30d || [];
        const pTbody = document.getElementById("dash-products-tbody");
        if (pRows.length === 0) {
            pTbody.innerHTML = `<tr><td colspan="5" class="text-muted" style="text-align:center;">لا توجد منتجات بعد.</td></tr>`;
        } else {
            pTbody.innerHTML = pRows.map(p => {
                const net = Number(p.true_net_profit_30d || 0);
                return `
                    <tr>
                        <td><span class="badge badge-gold mono">${esc(p.ugs)}</span></td>
                        <td>${esc(p.name)}</td>
                        <td class="mono text-info">$${Number(p.spend_usd_30d || 0).toFixed(2)}</td>
                        <td class="mono">${fmtMoney(p.payout_profit_30d)}</td>
                        <td class="mono ${net >= 0 ? "text-success" : "text-danger"}" style="font-weight:700;">${fmtMoney(net)}</td>
                    </tr>
                `;
            }).join("");
        }

        // رسم بياني مزدوج: الصرف الإعلاني اليومي (بالدينار) مقابل صافي دفعات التوصيل
        const adsByDay = new Map();
        for (const r of (recentAds || [])) {
            adsByDay.set(r.insight_date, (adsByDay.get(r.insight_date) || 0) + (Number(r.spend_usd || 0) * rate));
        }
        const payByDay = new Map();
        for (const p of (recentPayouts || [])) {
            payByDay.set(p.payout_date, (payByDay.get(p.payout_date) || 0) + Number(p.net_profit_dzd || 0));
        }
        const allDays = Array.from(new Set([...adsByDay.keys(), ...payByDay.keys()]))
            .sort((a, b) => a.localeCompare(b))
            .slice(-14);

        const ctx = document.getElementById("dash-ads-chart");
        if (state.adsChart) state.adsChart.destroy();
        state.adsChart = new Chart(ctx, {
            type: "bar",
            data: {
                labels: allDays,
                datasets: [
                    {
                        label: "صرف الإعلانات (دج)",
                        data: allDays.map(d => Math.round(adsByDay.get(d) || 0)),
                        backgroundColor: "rgba(239, 68, 68, 0.62)",
                        borderColor: "#ef4444",
                        borderWidth: 1,
                        borderRadius: 6
                    },
                    {
                        label: "فائدة دفعات التوصيل (دج)",
                        data: allDays.map(d => Math.round(payByDay.get(d) || 0)),
                        backgroundColor: "rgba(16, 185, 129, 0.68)",
                        borderColor: "#10b981",
                        borderWidth: 1,
                        borderRadius: 6
                    }
                ]
            },
            options: {
                responsive: true,
                plugins: { legend: { labels: { color: "#cbd5e1", font: { family: "Cairo" } } } },
                scales: {
                    x: { ticks: { color: "#94a3b8" }, grid: { color: "rgba(148,163,184,0.08)" } },
                    y: { ticks: { color: "#94a3b8" }, grid: { color: "rgba(148,163,184,0.08)" } }
                }
            }
        });

        // رسم بياني دائري: توزيع خروج المال هذا الشهر (أين يذهب المال؟)
        const donutCtx = document.getElementById("dash-expenses-donut");
        if (donutCtx) {
            if (state.donutChart) state.donutChart.destroy();
            state.donutChart = new Chart(donutCtx, {
                type: "doughnut",
                data: {
                    labels: ["إعلانات فيسبوك", "تكلفة السلعة", "تأكيد الطلبيات", "تغليف", "مصاريف يومية وعجز"],
                    datasets: [{
                        data: [
                            Math.max(0, Math.round(Number(snap.month_fb_dzd || 0))),
                            Math.max(0, Math.round(Number(snap.month_product_cost_dzd || 0))),
                            Math.max(0, Math.round(Number(snap.month_confirmation_dzd || 0))),
                            Math.max(0, Math.round(Number(snap.month_packaging_dzd || 0))),
                            Math.max(0, Math.round(Number(snap.month_daily_expenses_dzd || 0)))
                        ],
                        backgroundColor: ["#ef4444", "#38bdf8", "#f59e0b", "#a855f7", "#d4af37"],
                        borderColor: "#111a2e",
                        borderWidth: 2
                    }]
                },
                options: {
                    responsive: true,
                    plugins: {
                        legend: { position: "bottom", labels: { color: "#cbd5e1", font: { family: "Cairo", size: 11 } } }
                    }
                }
            });
        }
    }

    async function switchView(viewName) {
        state.currentView = viewName;
        document.querySelectorAll(".view-section").forEach(s => s.classList.remove("active"));
        document.querySelectorAll(".nav-item").forEach(b => b.classList.remove("active"));

        const sec = document.getElementById(`view-${viewName}`);
        const nav = document.querySelector(`.nav-item[data-view="${viewName}"]`);
        if (sec) sec.classList.add("active");
        if (nav) nav.classList.add("active");
        document.getElementById("page-title").textContent = viewTitles[viewName] || "VeraLux";
        document.getElementById("sidebar").classList.remove("open");

        await refreshTopbar();
        if (viewName === "dashboard") await loadDashboard();
        else if (viewName === "ledger") await VeraLedger.load();
        else if (viewName === "ads") await VeraAds.load();
        else if (viewName === "warehouse") await VeraWarehouse.load();
        else if (viewName === "excel") await VeraExcel.load();
        else if (viewName === "finance") await VeraFinance.load();
        else if (viewName === "forecast") await VeraForecast.load();
        else if (viewName === "settings") await VeraSettings.load();
    }

    async function openAuditModal(forceManual = false) {
        try {
            const st = await VeraDB.rpc("get_cashbox_audit_status", { p_session_token: VeraDB.getSessionToken() });
            if (!forceManual && !st.required_now) return;

            const period = st.current_period || "morning";
            document.getElementById("audit-period-input").value = period;
            document.getElementById("audit-modal-title").textContent =
                period === "morning" ? "☀️ جرد الصندوق الصباحي (إلزامي يومياً)" : "🌙 جرد الصندوق المسائي (إلزامي يومياً)";
            document.getElementById("audit-sys-balance").textContent = fmtMoney(st.system_balance_dzd);
            document.getElementById("audit-sys-balance").dataset.raw = st.system_balance_dzd;
            document.getElementById("audit-actual-input").value = st.system_balance_dzd;
            document.getElementById("audit-reason-input").value = "";
            document.getElementById("audit-diff-box").style.display = "none";

            const pcNote = document.getElementById("audit-pending-change-note");
            if (pcNote) {
                const pend = state.pendingChanges || [];
                if (pend.length > 0) {
                    const tot = pend.reduce((s, x) => s + Number(x.change_amount_dzd || 0), 0);
                    pcNote.style.display = "block";
                    pcNote.innerHTML = `🪙 <strong>تنبيه:</strong> لديك صرف معلّق بقيمة <strong>${fmtMoney(tot)}</strong> (${pend.length} عملية) لم يُسوَّ بعد.`;
                } else {
                    pcNote.style.display = "none";
                }
            }

            document.getElementById("cashbox-audit-modal").classList.add("open");
        } catch (err) {
            if (forceManual) toast(err.message, "err");
        }
    }

    function bindGlobalEvents() {
        document.querySelectorAll(".nav-item").forEach(btn => {
            btn.addEventListener("click", () => switchView(btn.dataset.view));
        });

        document.getElementById("btn-menu-toggle").addEventListener("click", () => {
            document.getElementById("sidebar").classList.toggle("open");
        });

        document.getElementById("btn-open-audit").addEventListener("click", () => openAuditModal(true));
        document.getElementById("pill-cashbox").addEventListener("click", () => openAuditModal(true));
        document.getElementById("pill-pending-change").addEventListener("click", () => {
            state.pendingSnoozed = false;
            renderPendingChangeUI();
            window.scrollTo({ top: 0, behavior: "smooth" });
        });

        // حاسبة أقسام الصندوق الـ 5 داخل نافذة الجرد اليومي
        const envInputs = document.querySelectorAll(".audit-env-inp");
        envInputs.forEach(inp => {
            inp.addEventListener("input", () => {
                let sum = 0;
                let hasAny = false;
                envInputs.forEach(x => {
                    if (x.value.trim() !== "") {
                        hasAny = true;
                        sum += Number(x.value || 0);
                    }
                });
                if (hasAny) {
                    const actInp = document.getElementById("audit-actual-input");
                    actInp.value = sum;
                    actInp.dispatchEvent(new Event("input"));
                }
            });
        });

        document.getElementById("audit-actual-input").addEventListener("input", () => {
            const sys = Number(document.getElementById("audit-sys-balance").dataset.raw || 0);
            const act = Number(document.getElementById("audit-actual-input").value || 0);
            const diff = act - sys;
            const box = document.getElementById("audit-diff-box");
            if (diff === 0) {
                box.style.display = "none";
            } else if (diff < 0) {
                box.className = "alert-banner danger";
                box.style.display = "block";
                box.textContent = `يوجد نقص قدره ${fmtMoney(Math.abs(diff))}! اكتب سبب النقص بالأسفل لكي لا تنسى المصاريف اليومية.`;
            } else {
                box.className = "alert-banner success";
                box.style.display = "block";
                box.textContent = `يوجد فائض قدره ${fmtMoney(diff)}.`;
            }
        });

        document.getElementById("cashbox-audit-form").addEventListener("submit", async (e) => {
            e.preventDefault();
            const period = document.getElementById("audit-period-input").value;
            const actual = Number(document.getElementById("audit-actual-input").value);
            const reason = document.getElementById("audit-reason-input").value.trim();
            const autoAdj = document.getElementById("audit-auto-adjust").checked;
            const envelopes = {
                profit: Number(document.getElementById("env-profit")?.value || 0),
                stock: Number(document.getElementById("env-stock")?.value || 0),
                usdt: Number(document.getElementById("env-usdt")?.value || 0),
                workers: Number(document.getElementById("env-workers")?.value || 0),
                surplus: Number(document.getElementById("env-surplus")?.value || 0)
            };
            const hasEnv = Object.values(envelopes).some(v => v > 0);
            try {
                await VeraDB.rpc("submit_cashbox_audit", {
                    p_session_token: VeraDB.getSessionToken(),
                    p_period: period,
                    p_actual_counted_dzd: actual,
                    p_deficit_reason: reason || null,
                    p_auto_adjust: autoAdj,
                    p_envelopes_json: hasEnv ? envelopes : null
                });
                closeModal("cashbox-audit-modal");
                toast("تم حفظ جرد الصندوق بنجاح", "ok");
                await refreshTopbar();
                if (state.currentView === "finance" || state.currentView === "dashboard") {
                    await switchView(state.currentView);
                }
            } catch (err) {
                toast(err.message, "err");
            }
        });

        document.getElementById("btn-logout").addEventListener("click", async () => {
            const tok = VeraDB.getSessionToken();
            try {
                if (tok) await VeraDB.rpc("logout_session", { p_session_token: tok });
            } catch { /* ignore */ }
            VeraDB.setSessionToken(null);
            window.location.replace("login.html");
        });

        window.addEventListener("vlx:reconnected", () => {
            toast("عاد الاتصال بقاعدة البيانات — تم تحديث البيانات الحية", "ok");
            switchView(state.currentView);
        });
    }

    async function autoSyncFacebookAds() {
        if (state.isAutoSyncing) return;
        state.isAutoSyncing = true;
        try {
            toast("⏳ جاري سحب إعلانات فيسبوك تلقائياً...", "ok");
            const res = await VeraDB.rpc("sync_facebook_ads", {
                p_session_token: VeraDB.getSessionToken(),
                p_date_preset: "this_month"
            }, 45000);

            if (res && res.ok) {
                toast(`✅ تم تحديث إعلانات فيسبوك (${res.synced_rows} سجل) وتحديث الفائدة الصافية`, "ok");
                await refreshTopbar();
                if (state.currentView === "dashboard") await loadDashboard();
                else if (state.currentView === "ads") await VeraAds.load();
                else if (state.currentView === "forecast") await VeraForecast.load();
            } else if (res && res.error) {
                toast("ملاحظة مزامنة فيسبوك: " + res.error, "err");
            }
        } catch (err) {
            // لا نوقف المنصة عند خطأ مؤقت في Facebook API
            console.warn("Auto FB sync failed:", err.message);
        } finally {
            state.isAutoSyncing = false;
        }
    }

    async function init() {
        const env = VeraDB.getEnv();
        const token = VeraDB.getSessionToken();
        if (!env.isConfigured || !token) {
            window.location.replace("login.html");
            return;
        }

        VeraDB.startWatchdog();

        try {
            // تحقق فوري من السيرفر عبر verify_session_role عند تحميل الـ DOM لمنع أي تزوير
            const check = await VeraDB.rpc("verify_session_role", {
                p_session_token: token,
                p_allowed_roles: ["admin", "manager", "warehouse", "viewer"]
            });
            if (!Array.isArray(check) || !check[0] || !check[0].valid) {
                VeraDB.setSessionToken(null);
                window.location.replace("login.html");
                return;
            }

            state.user = {
                id: check[0].user_id,
                username: check[0].username,
                full_name: check[0].full_name,
                role: check[0].role
            };

            document.getElementById("current-user-name").textContent = state.user.full_name;
            document.getElementById("current-user-role").textContent = state.user.role;

            bindGlobalEvents();
            VeraLedger.bindEvents();
            VeraAds.bindEvents();
            VeraWarehouse.bindEvents();
            VeraExcel.bindEvents();
            VeraFinance.bindEvents();
            VeraForecast.bindEvents();
            VeraSettings.bindEvents();
            VeraQuick.bindEvents();

            document.getElementById("auth-gate").style.display = "none";
            document.getElementById("app-shell").style.display = "flex";
            const fabDock = document.getElementById("vlx-fab-dock");
            if (fabDock) fabDock.style.display = "flex";

            await switchView("dashboard");
            await VeraQuick.refreshInbox();
            await openAuditModal(false);
            // سحب إعلانات فيسبوك تلقائياً في الخلفية عند كل دخول للمنصة وتحديث الفائدة الصافية
            autoSyncFacebookAds();
        } catch (err) {
            const gate = document.getElementById("auth-gate");
            gate.style.display = "flex";
            gate.innerHTML = `
                <div style="max-width:460px;text-align:center;padding:24px;background:#111a2e;border:1px solid rgba(239,68,68,0.4);border-radius:16px;">
                    <h3 style="color:#fca5a5;margin-top:0;">تعذر تحميل النظام من قاعدة البيانات</h3>
                    <p style="color:#cbd5e1;font-size:0.9rem;line-height:1.7;">${esc(err.message || "خطأ غير معروف")}</p>
                    <div style="display:flex;gap:10px;justify-content:center;margin-top:16px;">
                        <button class="btn btn-gold" onclick="location.reload()">إعادة المحاولة</button>
                        <button class="btn btn-danger" onclick="VeraDB.setSessionToken(null);location.replace('login.html')">العودة لتسجيل الدخول</button>
                    </div>
                </div>
            `;
        }
    }

    document.addEventListener("DOMContentLoaded", init);

    return {
        state,
        esc,
        fmtMoney,
        toast,
        openModal,
        closeModal,
        switchView,
        refreshTopbar,
        openAuditModal,
        openNewPendingChangeModal,
        editPendingChangeCost,
        resolvePendingChange,
        snoozePendingChangeBanner
    };
})();
