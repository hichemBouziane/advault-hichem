window.VeraAds = (() => {
    let rawRows = [];
    let adAccounts = [];
    let products = [];

    function getAlgiersDateStr(offsetDays = 0) {
        const now = new Date();
        const dzStr = now.toLocaleDateString("en-CA", { timeZone: "Africa/Algiers" });
        const d = new Date(dzStr + "T00:00:00Z");
        d.setUTCDate(d.getUTCDate() + offsetDays);
        return d.toISOString().slice(0, 10);
    }

    async function load() {
        const [insights, accs, prods] = await Promise.all([
            VeraDB.select("fb_ads_insights", "select=*&order=insight_date.desc&limit=3000"),
            VeraDB.select("fb_ad_accounts", "select=*&order=created_at.asc"),
            VeraDB.select("products", "select=id,ugs,name&is_active=eq.true&order=name.asc")
        ]);
        rawRows = insights || [];
        adAccounts = accs || [];
        products = prods || [];

        populateFilters();
        render();
    }

    function populateFilters() {
        const accSel = document.getElementById("ads-filter-account");
        const prodSel = document.getElementById("ads-filter-product");
        const curAcc = accSel.value;
        const curProd = prodSel.value;

        accSel.innerHTML = `<option value="">كل الحسابات الإعلانية</option>` +
            adAccounts.map(a => `<option value="${VeraApp.esc(a.ad_account_id)}">${VeraApp.esc(a.account_name)} (${VeraApp.esc(a.ad_account_id)})</option>`).join("");
        accSel.value = curAcc;

        prodSel.innerHTML = `<option value="">كل المنتجات / غير مربوط</option>` +
            `<option value="__unlinked__">غير مربوط بـ UGS فقط</option>` +
            products.map(p => `<option value="${p.id}">[${VeraApp.esc(p.ugs)}] ${VeraApp.esc(p.name)}</option>`).join("");
        prodSel.value = curProd;
    }

    function filterByPeriod(rows, period) {
        const today = getAlgiersDateStr(0);
        const yesterday = getAlgiersDateStr(-1);
        const monthStart = today.slice(0, 7) + "-01";
        const d7 = getAlgiersDateStr(-6);
        const d30 = getAlgiersDateStr(-29);

        if (period === "today") return rows.filter(r => r.insight_date === today);
        if (period === "yesterday") return rows.filter(r => r.insight_date === yesterday);
        if (period === "this_month") return rows.filter(r => r.insight_date >= monthStart);
        if (period === "last_7d") return rows.filter(r => r.insight_date >= d7);
        if (period === "last_30d") return rows.filter(r => r.insight_date >= d30);
        return rows;
    }

    function render() {
        const rate = Number(VeraApp.state.settings.usdt_exchange_rate || 245);
        const accFilter = document.getElementById("ads-filter-account").value;
        const prodFilter = document.getElementById("ads-filter-product").value;
        const periodFilter = document.getElementById("ads-filter-period").value;
        const search = document.getElementById("ads-filter-search").value.trim().toLowerCase();

        const today = getAlgiersDateStr(0);
        const yesterday = getAlgiersDateStr(-1);
        const monthStart = today.slice(0, 7) + "-01";

        const baseRows = rawRows.filter(r => {
            if (accFilter && r.ad_account_id !== accFilter) return false;
            if (prodFilter === "__unlinked__" && r.product_id) return false;
            if (prodFilter && prodFilter !== "__unlinked__" && r.product_id !== prodFilter) return false;
            return true;
        });

        const sumUsd = arr => arr.reduce((s, x) => s + Number(x.spend_usd || 0), 0);
        const todayUsd = sumUsd(baseRows.filter(r => r.insight_date === today));
        const yestUsd = sumUsd(baseRows.filter(r => r.insight_date === yesterday));
        const monthUsd = sumUsd(baseRows.filter(r => r.insight_date >= monthStart));

        let periodRows = filterByPeriod(baseRows, periodFilter);
        if (search) {
            periodRows = periodRows.filter(r =>
                (r.ad_name || "").toLowerCase().includes(search) ||
                (r.campaign_name || "").toLowerCase().includes(search) ||
                (r.adset_name || "").toLowerCase().includes(search) ||
                (r.ugs_matched || "").toLowerCase().includes(search)
            );
        }

        const filteredUsd = sumUsd(periodRows);

        document.getElementById("ads-kpi-today").textContent = `${todayUsd.toFixed(2)} $`;
        document.getElementById("ads-kpi-today-dzd").textContent = `${VeraApp.fmtMoney(todayUsd * rate)}`;
        document.getElementById("ads-kpi-yesterday").textContent = `${yestUsd.toFixed(2)} $`;
        document.getElementById("ads-kpi-yesterday-dzd").textContent = `${VeraApp.fmtMoney(yestUsd * rate)}`;
        document.getElementById("ads-kpi-month").textContent = `${monthUsd.toFixed(2)} $`;
        document.getElementById("ads-kpi-month-dzd").textContent = `${VeraApp.fmtMoney(monthUsd * rate)}`;
        document.getElementById("ads-kpi-filtered").textContent = `${filteredUsd.toFixed(2)} $`;
        document.getElementById("ads-kpi-filtered-dzd").textContent = `${VeraApp.fmtMoney(filteredUsd * rate)}`;

        // تجميع حسب الإعلان
        const grouped = new Map();
        const accMap = new Map(adAccounts.map(a => [a.ad_account_id, a.account_name]));
        const prodMap = new Map(products.map(p => [p.id, p]));

        for (const r of periodRows) {
            const key = r.ad_id || r.campaign_id;
            if (!grouped.has(key)) {
                grouped.set(key, {
                    ad_id: key,
                    ad_name: r.ad_name || r.campaign_name || "-",
                    campaign_name: r.campaign_name || "-",
                    ad_account_id: r.ad_account_id,
                    product_id: r.product_id,
                    ugs_matched: r.ugs_matched,
                    spend_usd: 0,
                    impressions: 0,
                    clicks: 0,
                    results: 0
                });
            }
            const g = grouped.get(key);
            g.spend_usd += Number(r.spend_usd || 0);
            g.impressions += Number(r.impressions || 0);
            g.clicks += Number(r.clicks || 0);
            g.results += Number(r.results || 0);
        }

        const list = Array.from(grouped.values()).sort((a, b) => b.spend_usd - a.spend_usd);
        const tbody = document.getElementById("ads-table-tbody");
        if (list.length === 0) {
            tbody.innerHTML = `<tr><td colspan="11" class="text-muted" style="text-align:center;padding:24px;">لا توجد بيانات إعلانات لهذه الفترة. تأكد من إضافة التوكن والحساب الإعلاني في الإعدادات ثم اضغط "جلب البيانات من Facebook API".</td></tr>`;
            return;
        }

        tbody.innerHTML = list.map(g => {
            const ctr = g.impressions > 0 ? ((g.clicks / g.impressions) * 100).toFixed(2) : "0.00";
            const cpc = g.clicks > 0 ? (g.spend_usd / g.clicks).toFixed(3) : "0.000";
            const cpr = g.results > 0 ? (g.spend_usd / g.results).toFixed(2) + " $" : "-";
            const prod = g.product_id ? prodMap.get(g.product_id) : null;
            const prodBadge = prod
                ? `<span class="badge badge-gold">${VeraApp.esc(prod.ugs)}</span> ${VeraApp.esc(prod.name)}`
                : `<span class="badge badge-warning">غير مربوط بـ UGS</span>`;
            const accLabel = accMap.get(g.ad_account_id) || g.ad_account_id;

            return `
                <tr>
                    <td>
                        <div style="font-weight:700;">${VeraApp.esc(g.ad_name)}</div>
                        <div class="text-muted" style="font-size:0.76rem;">${VeraApp.esc(g.campaign_name)}</div>
                    </td>
                    <td>${VeraApp.esc(accLabel)}</td>
                    <td>${prodBadge}</td>
                    <td class="mono text-info" style="font-weight:700;">$${g.spend_usd.toFixed(2)}</td>
                    <td class="mono">${VeraApp.fmtMoney(g.spend_usd * rate)}</td>
                    <td class="mono">${g.impressions.toLocaleString("en-US")}</td>
                    <td class="mono">${g.clicks.toLocaleString("en-US")}</td>
                    <td class="mono">${ctr}%</td>
                    <td class="mono">$${cpc}</td>
                    <td class="mono" style="font-weight:700;">${g.results}</td>
                    <td class="mono">${cpr}</td>
                </tr>
            `;
        }).join("");
    }

    function bindEvents() {
        ["ads-filter-account", "ads-filter-product", "ads-filter-period"].forEach(id => {
            document.getElementById(id).addEventListener("change", render);
        });
        document.getElementById("ads-filter-search").addEventListener("input", render);

        document.getElementById("btn-sync-fb").addEventListener("click", async () => {
            const btn = document.getElementById("btn-sync-fb");
            const preset = document.getElementById("ads-sync-preset").value;
            btn.disabled = true;
            btn.textContent = "⏳ جاري المزامنة من فيسبوك...";
            try {
                const res = await VeraDB.rpc("sync_facebook_ads", {
                    p_session_token: VeraDB.getSessionToken(),
                    p_date_preset: preset
                }, preset === "maximum" ? 60000 : 40000);
                if (res && res.ok) {
                    VeraApp.toast(`تمت المزامنة: ${res.synced_rows} سجل، وتم ربط ${res.relinked_ads} إعلان بالمنتجات`, "ok");
                    if (Array.isArray(res.errors) && res.errors.length > 0) {
                        VeraApp.toast("ملاحظة لبعض الحسابات: " + res.errors.join(" | "), "err");
                    }
                    await load();
                } else {
                    const errs = Array.isArray(res?.errors) ? res.errors.join(" | ") : (res?.error || "فشل الاتصال بفيسبوك");
                    VeraApp.toast(errs, "err");
                }
            } catch (err) {
                VeraApp.toast("خطأ أثناء المزامنة: " + err.message, "err");
            } finally {
                btn.disabled = false;
                btn.textContent = "🔄 جلب البيانات من Facebook API";
            }
        });

        document.getElementById("btn-sync-fb-billing")?.addEventListener("click", async () => {
            const btn = document.getElementById("btn-sync-fb-billing");
            btn.disabled = true;
            btn.textContent = "⏳ جاري مزامنة الفواتير...";
            try {
                const res = await VeraDB.rpc("sync_fb_billing_to_kadi_shop", {
                    p_session_token: VeraDB.getSessionToken(),
                    p_since_date: "2026-11-01"
                }, 60000);
                if (res && res.ok) {
                    VeraApp.toast(
                        `تمت المزامنة: ربط ${res.linked_existing} دفعة قديمة بدون تكرار | إضافة ${res.added_new} دفعة جديدة | متخطاة: ${res.skipped_already_synced}`,
                        "ok"
                    );
                    if (Array.isArray(res.errors) && res.errors.length > 0) {
                        VeraApp.toast("ملاحظة من فيسبوك: " + res.errors.join(" | "), "err");
                    }
                } else {
                    const errs = Array.isArray(res?.errors) ? res.errors.join(" | ") : (res?.error || "تعذّر جلب فواتير فيسبوك");
                    VeraApp.toast(errs, "err");
                }
            } catch (err) {
                VeraApp.toast("خطأ أثناء مزامنة الدفعات: " + err.message, "err");
            } finally {
                btn.disabled = false;
                btn.textContent = "💳 مزامنة دفعات فيسبوك → قضي شوب ($)";
            }
        });

        document.getElementById("btn-relink-ugs").addEventListener("click", async () => {
            try {
                const cnt = await VeraDB.rpc("relink_ads_to_products", {});
                VeraApp.toast(`تم ربط ${cnt} سجل إعلاني بالمنتجات عبر UGS`, "ok");
                await load();
            } catch (err) {
                VeraApp.toast(err.message, "err");
            }
        });
    }

    return { load, bindEvents };
})();
