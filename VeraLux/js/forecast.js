window.VeraForecast = (() => {
    async function load() {
        const [snap, logs] = await Promise.all([
            VeraDB.rpc("get_financial_forecast_snapshot", { p_session_token: VeraDB.getSessionToken() }),
            VeraDB.select("ai_insights_logs", "select=*&order=created_at.desc&limit=8")
        ]);
        renderSnapshot(snap);
        renderHistory(logs || []);
    }

    function renderSnapshot(s) {
        if (!s) return;
        const canPay = s.can_pay_all_debts_now;
        const waitText = s.estimated_days_to_cover_debts !== null
            ? `المتوقع: الصبر حوالي <strong>${s.estimated_days_to_cover_debts} يوم</strong> (بمعدل ربح يومي ${VeraApp.fmtMoney(s.avg_daily_profit_30d_dzd)})`
            : "معدل الربح الحالي لا يكفي لحساب مدة سداد تلقائية — راجع المصاريف أو استخرج أموال التوصيل.";

        const needLoan = !canPay && (Number(s.debt_shortfall_dzd) > Number(s.stock_out_est_net_dzd || 0));
        const suggestedLoan = Math.max(0, Number(s.debt_shortfall_dzd) - Number(s.stock_out_est_net_dzd || 0));

        document.getElementById("forecast-cards").innerHTML = `
            <div class="kpi-card ${canPay ? "hero" : ""}">
                <div class="kpi-label">قدرة سداد الديون (إرجاع المال لأصحابه)</div>
                <div class="kpi-value ${canPay ? "text-success" : "text-danger"}">
                    ${canPay ? "✅ يمكن السداد الآن بالكامل" : `⏳ غير كافٍ الآن (ناقص ${VeraApp.fmtMoney(s.debt_shortfall_dzd)})`}
                </div>
                <div class="kpi-sub">${canPay ? `يتبقى بالصندوق بعد السداد: ${VeraApp.fmtMoney(Number(s.cashbox_balance_dzd) - Number(s.owed_by_me_dzd))}` : waitText}</div>
            </div>
            <div class="kpi-card">
                <div class="kpi-label">الحاجة لدين جديد وميزانية الشراء الآمنة</div>
                <div class="kpi-value ${needLoan ? "text-warning" : "text-info"}">
                    ${needLoan ? `قد تحتاج دين بـ ${VeraApp.fmtMoney(suggestedLoan)}` : `ميزانية شراء آمنة: ${VeraApp.fmtMoney(s.safe_buying_budget_dzd)}`}
                </div>
                <div class="kpi-sub">المال المنتظر في الخارج (تقديرياً): ${VeraApp.fmtMoney(s.stock_out_est_net_dzd)} (${s.stock_out_qty} قطعة)</div>
            </div>
            <div class="kpi-card">
                <div class="kpi-label">مؤشر التحصيل وتأخر التوصيل</div>
                <div class="kpi-value ${Number(s.days_since_payout || 0) >= 5 ? "text-danger" : "text-gold"}">
                    ${s.last_payout_date ? `آخر سحب منذ ${s.days_since_payout} يوم` : "لا يوجد سحب إكسال مسجل"}
                </div>
                <div class="kpi-sub">ديون لك عند الناس لم تُرجع بعد: ${VeraApp.fmtMoney(s.owed_to_me_dzd)}</div>
            </div>
        `;

        // أين يضيع المال؟
        const totalLeak = Number(s.month_fb_dzd || 0) + Number(s.month_daily_expenses_dzd || 0) + Number(s.month_packaging_dzd || 0) + Number(s.month_confirmation_dzd || 0);
        document.getElementById("forecast-leak-summary").innerHTML = `
            <div class="alert-banner ${Number(s.month_net_profit_dzd) < 0 ? "danger" : "warning"}" style="margin-bottom:0;">
                <div>
                    <strong>خريطة خروج المال هذا الشهر (إجمالي: ${VeraApp.fmtMoney(totalLeak)}):</strong><br/>
                    إعلانات فيسبوك: <strong>${VeraApp.fmtMoney(s.month_fb_dzd)}</strong> ($${Number(s.month_fb_usd || 0).toFixed(2)}) |
                    مصاريف يومية وعجز صندوق: <strong>${VeraApp.fmtMoney(s.month_daily_expenses_dzd)}</strong> |
                    تغليف وتأكيد: <strong>${VeraApp.fmtMoney(Number(s.month_packaging_dzd) + Number(s.month_confirmation_dzd))}</strong>
                </div>
            </div>
        `;

        // جدول تقييم الإعلانات والمنتجات
        const prods = s.product_performance_30d || [];
        const ads = s.top_ads_14d || [];
        const tbody = document.getElementById("forecast-ads-tbody");

        const rowsHtml = [];
        for (const p of prods) {
            const net = Number(p.true_net_profit_30d || 0);
            const spend = Number(p.spend_dzd_30d || 0);
            let verdict = `<span class="badge badge-success">منتج رابح ✅</span>`;
            if (spend > 0 && net < 0) {
                verdict = `<span class="badge badge-danger">يأكل الفائدة ❌ (${VeraApp.fmtMoney(net)})</span>`;
            } else if (spend > 0 && Number(p.orders_30d) === 0) {
                verdict = `<span class="badge badge-danger">صرف بدون مبيعات مستخرجة ❌</span>`;
            } else if (net >= 0 && spend > 0 && net < spend * 0.25) {
                verdict = `<span class="badge badge-warning">فائدة ضعيفة — راجع السعر ⚠️</span>`;
            }
            rowsHtml.push(`
                <tr>
                    <td><span class="badge badge-gold mono">${VeraApp.esc(p.ugs)}</span> ${VeraApp.esc(p.name)}</td>
                    <td class="mono">${VeraApp.fmtMoney(spend)}</td>
                    <td class="mono">${p.orders_30d} طلبية</td>
                    <td>${verdict}</td>
                </tr>
            `);
        }

        for (const a of ads) {
            if (a.ugs_matched) continue; // المعروضة في المنتجات تكفي؛ نُبرز هنا الإعلانات غير المربوطة أو المستنزفة بدون نتائج
            const verdict = Number(a.results) === 0
                ? `<span class="badge badge-danger">صرف بدون نتائج (أوقف أو أضف UGS) ❌</span>`
                : `<span class="badge badge-warning">غير مربوط بـ UGS منتج ⚠️</span>`;
            rowsHtml.push(`
                <tr>
                    <td>${VeraApp.esc(a.ad_name || a.ad_id)}</td>
                    <td class="mono">${VeraApp.fmtMoney(a.spend_dzd)}</td>
                    <td class="mono">${a.results} نتيجة</td>
                    <td>${verdict}</td>
                </tr>
            `);
        }

        tbody.innerHTML = rowsHtml.length > 0
            ? rowsHtml.join("")
            : `<tr><td colspan="4" class="text-muted" style="text-align:center;">لا توجد بيانات إعلانات أو منتجات كافية بعد.</td></tr>`;
    }

    function renderHistory(logs) {
        const container = document.getElementById("gemini-history-list");
        if (!logs || logs.length === 0) {
            container.innerHTML = `<div class="text-muted">لا توجد استشارات سابقة محفوظة.</div>`;
            return;
        }
        container.innerHTML = logs.map(l => `
            <details style="border:1px solid var(--border);border-radius:10px;padding:10px 14px;margin-bottom:8px;">
                <summary style="cursor:pointer;font-weight:700;">
                    <span class="mono text-gold">${new Date(l.created_at).toLocaleString("ar-DZ")}</span>
                    — ${l.user_question ? VeraApp.esc(l.user_question) : "تحليل مالي شامل"}
                </summary>
                <div class="ai-markdown" style="margin-top:10px;">${VeraApp.esc(l.ai_response)}</div>
            </details>
        `).join("");
    }

    async function askGemini(question = null) {
        const out = document.getElementById("gemini-output");
        const btnRun = document.getElementById("btn-run-gemini");
        const btnAsk = document.getElementById("btn-ask-gemini");
        btnRun.disabled = true;
        btnAsk.disabled = true;
        out.textContent = "⏳ جاري تجميع كل معطيات الشركة وتحليلها عبر خادم Gemini AI بأمان...";

        try {
            const res = await VeraDB.rpc("run_gemini_financial_analysis", {
                p_session_token: VeraDB.getSessionToken(),
                p_analysis_type: question ? "custom_question" : "forecast",
                p_user_question: question
            }, 45000);

            if (res && res.ok) {
                out.textContent = res.ai_response;
                if (res.snapshot) renderSnapshot(res.snapshot);
                const logs = await VeraDB.select("ai_insights_logs", "select=*&order=created_at.desc&limit=8");
                renderHistory(logs || []);
                VeraApp.toast("تم استلام تحليل Gemini وحفظه في القاعدة", "ok");
            } else {
                out.textContent = "⚠️ " + (res?.error || "تعذر إتمام التحليل");
                VeraApp.toast(res?.error || "فشل استدعاء Gemini", "err");
            }
        } catch (err) {
            out.textContent = "❌ خطأ: " + err.message;
            VeraApp.toast(err.message, "err");
        } finally {
            btnRun.disabled = false;
            btnAsk.disabled = false;
        }
    }

    function bindEvents() {
        document.getElementById("btn-run-gemini").addEventListener("click", () => askGemini(null));
        document.getElementById("btn-ask-gemini").addEventListener("click", () => {
            const q = document.getElementById("gemini-question").value.trim();
            if (!q) {
                VeraApp.toast("اكتب سؤالك أولاً أو اضغط على تحليل شامل الآن.", "err");
                return;
            }
            askGemini(q);
        });
    }

    return { load, bindEvents };
})();
