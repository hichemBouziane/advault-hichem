window.VeraFinance = (() => {
    let debts = [];
    let cashboxTx = [];
    let audits = [];
    let currentTab = "debts";
    let overviewChart = null;

    async function load() {
        const [cbRows, debtRows, txRows, auditRows] = await Promise.all([
            VeraDB.select("cashbox_state", "select=*&id=eq.1"),
            VeraDB.select("debts", "select=*&order=priority_order.asc,remaining_amount_dzd.desc"),
            VeraDB.select("cashbox_transactions", "select=*&order=tx_date.desc,created_at.desc&limit=80"),
            VeraDB.select("cashbox_audit_logs", "select=*&order=audit_date.desc,created_at.desc&limit=40")
        ]);

        const cashBal = cbRows && cbRows[0] ? Number(cbRows[0].current_balance_dzd) : 0;
        debts = debtRows || [];
        cashboxTx = txRows || [];
        audits = auditRows || [];

        const rate = Number(VeraApp.state.settings?.usdt_exchange_rate || 245);
        const toDzd = (d) => d.currency === "USDT" ? Number(d.remaining_amount_dzd) * rate : Number(d.remaining_amount_dzd);

        const owedByMe = debts.filter(d => d.direction === "owed_by_me" && d.status !== "paid")
            .reduce((s, d) => s + toDzd(d), 0);
        const owedToMe = debts.filter(d => d.direction === "owed_to_me" && d.status !== "paid")
            .reduce((s, d) => s + toDzd(d), 0);

        document.getElementById("fin-cashbox-balance").textContent = VeraApp.fmtMoney(cashBal);
        document.getElementById("fin-owed-by-me").textContent = VeraApp.fmtMoney(owedByMe);
        document.getElementById("fin-owed-to-me").textContent = VeraApp.fmtMoney(owedToMe);

        renderOverviewChart(cashBal, owedByMe, owedToMe);
        renderActiveTab();
    }

    function renderOverviewChart(cashBal, owedByMe, owedToMe) {
        const ctx = document.getElementById("fin-overview-chart");
        if (!ctx || typeof Chart === "undefined") return;
        if (overviewChart) overviewChart.destroy();
        overviewChart = new Chart(ctx, {
            type: "bar",
            data: {
                labels: ["الموجود في الصندوق", "الديون التي عليّ", "الديون التي لي"],
                datasets: [{
                    label: "المبلغ (دج)",
                    data: [cashBal, owedByMe, owedToMe],
                    backgroundColor: [
                        "rgba(212, 175, 55, 0.78)",
                        "rgba(239, 68, 68, 0.72)",
                        "rgba(16, 185, 129, 0.72)"
                    ],
                    borderColor: ["#facc15", "#ef4444", "#10b981"],
                    borderWidth: 1,
                    borderRadius: 10
                }]
            },
            options: {
                responsive: true,
                plugins: { legend: { display: false } },
                scales: {
                    x: { ticks: { color: "#cbd5e1", font: { family: "Cairo", weight: "700" } }, grid: { display: false } },
                    y: { ticks: { color: "#94a3b8" }, grid: { color: "rgba(148,163,184,0.08)" } }
                }
            }
        });
    }

    function renderActiveTab() {
        document.getElementById("fintab-debts").style.display = currentTab === "debts" ? "block" : "none";
        document.getElementById("fintab-cashbox-tx").style.display = currentTab === "cashbox-tx" ? "block" : "none";
        document.getElementById("fintab-cashbox-audits").style.display = currentTab === "cashbox-audits" ? "block" : "none";

        if (currentTab === "debts") {
            document.getElementById("debts-panel-title").textContent =
                "الدين (الديون التي عليّ أولاً، ثم الديون التي لي)";

            // تجميع كل سجلات الديون لنفس الشخص ونفس العملة في صف واحد موحّد بدون إخفاء أو قص
            const groupMap = new Map();
            for (const d of debts) {
                const cur = d.currency || "DZD";
                const key = `${(d.person_name || "").trim().toLowerCase()}__${cur}`;
                if (!groupMap.has(key)) {
                    groupMap.set(key, {
                        primaryId: d.id,
                        ids: [],
                        person_name: (d.person_name || "").trim(),
                        currency: cur,
                        phone: d.phone || "",
                        priority_order: d.priority_order || 1,
                        due_date: d.due_date || null,
                        total_owed_by_me: 0,
                        total_owed_to_me: 0
                    });
                }
                const g = groupMap.get(key);
                g.ids.push(d.id);
                if (!g.phone && d.phone) g.phone = d.phone;
                if (d.priority_order < g.priority_order) g.priority_order = d.priority_order;
                if (d.status !== "paid") {
                    if (d.direction === "owed_by_me") {
                        g.total_owed_by_me += Number(d.total_amount_dzd || 0);
                        g.total_owed_to_me += Number(d.paid_amount_dzd || 0);
                    } else {
                        g.total_owed_to_me += Number(d.total_amount_dzd || 0);
                        g.total_owed_by_me += Number(d.paid_amount_dzd || 0);
                    }
                    g.primaryId = d.id;
                } else {
                    if (d.direction === "owed_by_me") {
                        g.total_owed_by_me += Number(d.total_amount_dzd || 0);
                        g.total_owed_to_me += Number(d.paid_amount_dzd || 0);
                    } else {
                        g.total_owed_to_me += Number(d.total_amount_dzd || 0);
                        g.total_owed_by_me += Number(d.paid_amount_dzd || 0);
                    }
                }
            }

            const groupedList = Array.from(groupMap.values()).map(g => {
                const net = g.total_owed_by_me - g.total_owed_to_me; // >0 = دين عليّ | <0 = مدان لي
                g.net = net;
                g.direction = Math.abs(net) < 0.005 ? "settled" : (net > 0 ? "owed_by_me" : "owed_to_me");
                g.remaining = Math.abs(net);
                g.isPaid = Math.abs(net) < 0.005;
                return g;
            }).sort((a, b) => {
                if (a.isPaid !== b.isPaid) return a.isPaid ? 1 : -1;
                if (a.direction !== b.direction) return a.direction === "owed_by_me" ? -1 : 1;
                if (a.priority_order !== b.priority_order) return a.priority_order - b.priority_order;
                return b.remaining - a.remaining;
            });

            const tbody = document.getElementById("fin-debts-tbody");
            if (groupedList.length === 0) {
                tbody.innerHTML = `<tr><td colspan="9" class="text-muted" style="text-align:center;padding:22px;">لا توجد سجلات ديون مسجلة بعد.</td></tr>`;
                return;
            }

            const rate = Number(VeraApp.state.settings?.usdt_exchange_rate || 245);
            const fmtVal = (val, cur) => cur === "USDT" ? `$${Number(val || 0).toFixed(2)}` : VeraApp.fmtMoney(val);
            const fmtDebtAmt = (val, cur) => cur === "USDT"
                ? `$${Number(val || 0).toFixed(2)} <span class="text-muted" style="font-size:0.75rem;">(${VeraApp.fmtMoney(Number(val || 0) * rate)})</span>`
                : VeraApp.fmtMoney(val);

            tbody.innerHTML = groupedList.map(g => {
                const cur = g.currency;
                const dirBadge = g.isPaid
                    ? `<span class="badge badge-info">مصفّى</span>`
                    : (g.direction === "owed_by_me"
                        ? `<span class="badge badge-danger">دين عليّ</span>`
                        : `<span class="badge badge-success">مدان لي</span>`);
                const statusBadge = g.isPaid
                    ? `<span class="badge badge-success">مصفّى</span>`
                    : (g.total_owed_to_me > 0 && g.total_owed_by_me > 0
                        ? `<span class="badge badge-warning">حساب جاري</span>`
                        : `<span class="badge badge-danger">غير مسدد</span>`);
                return `
                <tr style="cursor:pointer;" onclick="VeraFinance.openPersonLedger('${g.primaryId}')" title="اضغط لفتح كشف حساب ${VeraApp.esc(g.person_name)} كاملاً">
                    <td class="mono"><span class="badge badge-gold">#${g.priority_order}</span></td>
                    <td style="font-weight:700;">
                        ${VeraApp.esc(g.person_name)}
                        ${dirBadge}
                        <span class="badge ${cur === "USDT" ? "badge-info" : "badge-gold"}">${cur}</span>
                    </td>
                    <td class="mono">${VeraApp.esc(g.phone || "-")}</td>
                    <td class="mono">${fmtVal(g.total_owed_by_me, cur)}</td>
                    <td class="mono text-success">${fmtVal(g.total_owed_to_me, cur)}</td>
                    <td class="mono ${g.isPaid ? "text-muted" : (g.direction === "owed_by_me" ? "text-danger" : "text-success")}" style="font-weight:800;">${fmtDebtAmt(g.remaining, cur)}</td>
                    <td class="mono">${VeraApp.esc(g.due_date || "-")}</td>
                    <td>${statusBadge}</td>
                    <td onclick="event.stopPropagation();">
                        <button class="btn btn-gold btn-sm" onclick="VeraFinance.openPersonLedger('${g.primaryId}')">📋 كشف الحساب (${g.ids.length})</button>
                    </td>
                </tr>
            `;
            }).join("");
        } else if (currentTab === "cashbox-tx") {
            const pcBox = document.getElementById("fin-pending-change-box");
            const pcBody = document.getElementById("fin-pending-change-tbody");
            const pendItems = VeraApp.state.pendingChanges || [];
            if (pcBox && pcBody) {
                if (pendItems.length > 0) {
                    pcBox.style.display = "block";
                    pcBody.innerHTML = pendItems.map(it => {
                        const unk = it.actual_cost_dzd === null || it.actual_cost_dzd === undefined;
                        return `
                            <tr>
                                <td class="mono">${VeraApp.esc(it.tx_date)}</td>
                                <td>${VeraApp.esc(it.reason)}</td>
                                <td class="mono">${VeraApp.fmtMoney(it.withdrawn_amount_dzd)}</td>
                                <td class="mono">${unk ? `<span class="badge badge-warning">لم يُحدد بعد</span>` : VeraApp.fmtMoney(it.actual_cost_dzd)}</td>
                                <td class="mono text-gold" style="font-weight:800;">${VeraApp.fmtMoney(it.change_amount_dzd)}</td>
                                <td>
                                    ${unk
                                        ? `<button class="btn btn-gold btn-sm" onclick="VeraApp.editPendingChangeCost('${it.id}', ${Number(it.withdrawn_amount_dzd)})">✏️ إدخال التكلفة</button>`
                                        : `
                                            <button class="btn btn-success btn-sm" onclick="VeraApp.resolvePendingChange('${it.id}', 'returned_cashbox')">إرجاع للصندوق</button>
                                            <button class="btn btn-danger btn-sm" onclick="VeraApp.resolvePendingChange('${it.id}', 'personal_debt')">دين عليّ</button>
                                            <button class="btn btn-sm" onclick="VeraApp.resolvePendingChange('${it.id}', 'company_expense')">مصروف شركة</button>
                                          `}
                                </td>
                            </tr>
                        `;
                    }).join("");
                } else {
                    pcBox.style.display = "none";
                }
            }

            const labels = {
                income_payout: `<span class="badge badge-success">مدخول توصيل</span>`,
                expense_daily: `<span class="badge badge-danger">مصروف يومي</span>`,
                debt_in: `<span class="badge badge-info">استرجاع دين</span>`,
                debt_out: `<span class="badge badge-warning">سداد دين</span>`,
                capital_in: `<span class="badge badge-success">إيداع رأس مال</span>`,
                capital_out: `<span class="badge badge-warning">سحب من الصندوق</span>`,
                adjustment_surplus: `<span class="badge badge-info">فائض جرد</span>`,
                adjustment_deficit: `<span class="badge badge-danger">عجز جرد</span>`
            };
            const tbody = document.getElementById("fin-cashbox-tx-tbody");
            if (cashboxTx.length === 0) {
                tbody.innerHTML = `<tr><td colspan="5" class="text-muted" style="text-align:center;padding:22px;">لا توجد حركات مسجلة في الصندوق.</td></tr>`;
                return;
            }
            tbody.innerHTML = cashboxTx.map(t => {
                const pos = Number(t.signed_amount_dzd) >= 0;
                return `
                    <tr>
                        <td class="mono">${VeraApp.esc(t.tx_date)}</td>
                        <td>${labels[t.tx_type] || t.tx_type}</td>
                        <td class="mono ${pos ? "text-success" : "text-danger"}" style="font-weight:700;">${pos ? "+" : ""}${VeraApp.fmtMoney(t.signed_amount_dzd)}</td>
                        <td>${VeraApp.esc(t.reason)}</td>
                        <td>
                            ${!t.reference_id ? `<button class="btn btn-danger btn-sm" onclick="VeraFinance.deleteCashboxTx('${t.id}')">حذف</button>` : `<span class="text-muted" style="font-size:0.75rem;">مرتبط تلقائياً</span>`}
                        </td>
                    </tr>
                `;
            }).join("");
        } else if (currentTab === "cashbox-audits") {
            const tbody = document.getElementById("fin-audits-tbody");
            if (audits.length === 0) {
                tbody.innerHTML = `<tr><td colspan="7" class="text-muted" style="text-align:center;padding:22px;">لم يتم تسجيل أي جرد للصندوق بعد.</td></tr>`;
                return;
            }
            tbody.innerHTML = audits.map(a => {
                const diff = Number(a.difference_dzd);
                return `
                    <tr>
                        <td class="mono">${VeraApp.esc(a.audit_date)}</td>
                        <td>${a.period === "morning" ? "☀️ صباحاً" : "🌙 ليلاً"}</td>
                        <td class="mono">${VeraApp.fmtMoney(a.system_balance_dzd)}</td>
                        <td class="mono text-gold">${VeraApp.fmtMoney(a.actual_counted_dzd)}</td>
                        <td class="mono ${diff < 0 ? "text-danger" : (diff > 0 ? "text-success" : "text-muted")}" style="font-weight:700;">${diff > 0 ? "+" : ""}${VeraApp.fmtMoney(diff)}</td>
                        <td>${VeraApp.esc(a.deficit_reason || "مطابق تماماً")}</td>
                        <td>${a.auto_adjusted ? "✅ نعم" : "لا"}</td>
                    </tr>
                `;
            }).join("");
        }
    }

    function openAddDebtModal() {
        const defaultDir = currentTab === "debts-to-me" ? "owed_to_me" : "owed_by_me";

        // استخراج الأسماء الفريدة المدخلة مسبقاً من قاعدة البيانات (مع آخر رقم هاتف إن وجد)
        const personMap = new Map();
        for (const d of debts) {
            const name = (d.person_name || "").trim();
            if (!name) continue;
            if (!personMap.has(name)) {
                personMap.set(name, d.phone || "");
            } else if (!personMap.get(name) && d.phone) {
                personMap.set(name, d.phone);
            }
        }
        const savedNames = Array.from(personMap.keys()).sort((a, b) => a.localeCompare(b, "ar"));

        const html = `
            <form id="debt-add-form">
                <div class="form-grid">
                    <div class="form-group">
                        <label>نوع الدين *</label>
                        <select id="debt-dir" required>
                            <option value="owed_by_me" ${defaultDir === "owed_by_me" ? "selected" : ""}>دين عليّ (واجب سداده)</option>
                            <option value="owed_to_me" ${defaultDir === "owed_to_me" ? "selected" : ""}>دين لي (أعطيته مال ولم يسدد)</option>
                        </select>
                    </div>
                    <div class="form-group">
                        <label>اسم الشخص / المورد *</label>
                        <select id="debt-person-select">
                            ${savedNames.map(n => `<option value="${VeraApp.esc(n)}">${VeraApp.esc(n)}</option>`).join("")}
                            <option value="__NEW__" ${savedNames.length === 0 ? "selected" : ""}>+ إضافة اسم جديد...</option>
                        </select>
                        <input type="text" id="debt-person-new" placeholder="اكتب الاسم الجديد هنا..." style="margin-top:6px;display:${savedNames.length === 0 ? "block" : "none"};" ${savedNames.length === 0 ? "required" : ""} />
                    </div>
                </div>
                <div class="form-grid">
                    <div class="form-group">
                        <label>العملة *</label>
                        <select id="debt-currency" required>
                            <option value="DZD">دينار جزائري (DZD)</option>
                            <option value="USDT">دولار رقمي (USDT)</option>
                        </select>
                    </div>
                    <div class="form-group">
                        <label>إجمالي المبلغ *</label>
                        <input type="number" id="debt-total" min="0.01" step="0.01" required />
                    </div>
                    <div class="form-group">
                        <label>الأولوية في الترتيب (1 = الأهم)</label>
                        <input type="number" id="debt-prio" value="1" min="1" step="1" />
                    </div>
                </div>
                <div class="form-grid">
                    <div class="form-group">
                        <label>رقم الهاتف (اختياري)</label>
                        <input type="text" id="debt-phone" />
                    </div>
                    <div class="form-group">
                        <label>تاريخ الاستحقاق (اختياري)</label>
                        <input type="date" id="debt-due" />
                    </div>
                </div>
                <div class="form-group">
                    <label>ملاحظات</label>
                    <input type="text" id="debt-notes" placeholder="سبب الدين أو تفاصيل الاتفاق" />
                </div>
                <div class="form-group">
                    <label style="display:flex;align-items:center;gap:8px;cursor:pointer;font-size:0.88rem;">
                        <input type="checkbox" id="debt-affect-cb" checked style="width:auto;" />
                        <span>احتساب هذا المبلغ في الصندوق تلقائياً (دخول/خروج)</span>
                    </label>
                </div>
                <div style="display:flex;justify-content:flex-end;gap:8px;margin-top:12px;">
                    <button type="button" class="btn" onclick="VeraApp.closeModal('generic-modal')">إلغاء</button>
                    <button type="submit" class="btn btn-gold">💾 حفظ الدين</button>
                </div>
            </form>
        `;
        VeraApp.openModal("تسجيل دين جديد", html);

        const selPerson = document.getElementById("debt-person-select");
        const newPersonInp = document.getElementById("debt-person-new");
        const phoneInp = document.getElementById("debt-phone");

        const syncPersonUi = () => {
            const isNew = selPerson.value === "__NEW__";
            newPersonInp.style.display = isNew ? "block" : "none";
            newPersonInp.required = isNew;
            if (!isNew && personMap.has(selPerson.value)) {
                phoneInp.value = personMap.get(selPerson.value) || "";
            } else if (isNew) {
                phoneInp.value = "";
            }
        };
        selPerson.addEventListener("change", syncPersonUi);
        syncPersonUi();

        document.getElementById("debt-add-form").addEventListener("submit", async (e) => {
            e.preventDefault();
            const personName = selPerson.value === "__NEW__"
                ? newPersonInp.value.trim()
                : selPerson.value.trim();
            if (!personName) {
                VeraApp.toast("يرجى اختيار أو كتابة اسم الشخص.", "err");
                return;
            }
            try {
                const res = await VeraDB.rpc("add_or_merge_debt", {
                    p_session_token: VeraDB.getSessionToken(),
                    p_person_name: personName,
                    p_direction: document.getElementById("debt-dir").value,
                    p_currency: document.getElementById("debt-currency").value,
                    p_amount: Number(document.getElementById("debt-total").value),
                    p_priority: parseInt(document.getElementById("debt-prio").value || "1", 10),
                    p_phone: document.getElementById("debt-phone").value.trim() || null,
                    p_due_date: document.getElementById("debt-due").value || null,
                    p_notes: document.getElementById("debt-notes").value.trim() || null,
                    p_affect_cashbox: document.getElementById("debt-affect-cb").checked
                });
                VeraApp.closeModal("generic-modal");
                const msg = res?.action === "netted"
                    ? "تم خصم المبلغ تلقائياً من الدين المفتوح لنفس الشخص"
                    : (res?.action === "merged_same"
                        ? "تم جمع المبلغ مع الدين المفتوح لنفس الشخص"
                        : "تم تسجيل الدين بنجاح");
                VeraApp.toast(msg, "ok");
                await load();
            } catch (err) {
                VeraApp.toast(err.message, "err");
            }
        });
    }

    function openPayDebtModal(debtId) {
        const d = debts.find(x => x.id === debtId);
        if (!d) return;
        const cur = d.currency || "DZD";
        const today = new Date().toLocaleDateString("en-CA", { timeZone: "Africa/Algiers" });
        const remLabel = cur === "USDT" ? `$${Number(d.remaining_amount_dzd).toFixed(2)} USDT` : VeraApp.fmtMoney(d.remaining_amount_dzd);
        const html = `
            <form id="debt-pay-form">
                <div class="kpi-card" style="margin-bottom:12px;">
                    <div class="kpi-label">${d.direction === "owed_by_me" ? "سداد لـ:" : "استرجاع من:"} <strong>${VeraApp.esc(d.person_name)}</strong> (${cur})</div>
                    <div class="kpi-value text-gold">المتبقي: ${remLabel}</div>
                </div>
                <div class="form-grid">
                    <div class="form-group">
                        <label>مبلغ الدفعة (${cur}) *</label>
                        <input type="number" id="pay-amt" max="${d.remaining_amount_dzd}" min="0.01" step="0.01" value="${d.remaining_amount_dzd}" required />
                    </div>
                    <div class="form-group">
                        <label>التاريخ *</label>
                        <input type="date" id="pay-date" value="${today}" required />
                    </div>
                </div>
                <div class="form-group">
                    <label>ملاحظة</label>
                    <input type="text" id="pay-notes" placeholder="دفعة نقدية..." />
                </div>
                <div class="form-group">
                    <label style="display:flex;align-items:center;gap:8px;cursor:pointer;">
                        <input type="checkbox" id="pay-affect-cb" checked style="width:auto;" />
                        <span>${d.direction === "owed_by_me" ? "خصم هذا المبلغ من الصندوق تلقائياً" : "إضافة هذا المبلغ إلى الصندوق تلقائياً"}</span>
                    </label>
                </div>
                <div style="display:flex;justify-content:flex-end;gap:8px;margin-top:12px;">
                    <button type="button" class="btn" onclick="VeraApp.closeModal('generic-modal')">إلغاء</button>
                    <button type="submit" class="btn btn-gold">✅ تأكيد السداد</button>
                </div>
            </form>
        `;
        VeraApp.openModal("تسجيل دفعة دين", html);

        document.getElementById("debt-pay-form").addEventListener("submit", async (e) => {
            e.preventDefault();
            try {
                await VeraDB.insert("debt_payments", {
                    debt_id: debtId,
                    amount_dzd: Number(document.getElementById("pay-amt").value),
                    payment_date: document.getElementById("pay-date").value,
                    affect_cashbox: document.getElementById("pay-affect-cb").checked,
                    notes: document.getElementById("pay-notes").value.trim() || null,
                    created_by: VeraApp.state.user.id
                });
                VeraApp.closeModal("generic-modal");
                VeraApp.toast("تم تسجيل الدفعة وتحديث الدين والصندوق في قاعدة البيانات", "ok");
                await load();
                await VeraApp.refreshTopbar();
            } catch (err) {
                VeraApp.toast(err.message, "err");
            }
        });
    }

    async function viewDebtHistory(debtId) {
        try {
            const pays = await VeraDB.select("debt_payments", `select=*&debt_id=eq.${debtId}&order=payment_date.desc`);
            const html = (pays && pays.length > 0)
                ? `<div class="table-wrap"><table><thead><tr><th>التاريخ</th><th>المبلغ</th><th>أثّر على الصندوق</th><th>ملاحظة</th></tr></thead><tbody>
                    ${pays.map(p => `<tr><td class="mono">${p.payment_date}</td><td class="mono text-success">${VeraApp.fmtMoney(p.amount_dzd)}</td><td>${p.affect_cashbox ? "نعم" : "لا"}</td><td>${VeraApp.esc(p.notes || "-")}</td></tr>`).join("")}
                   </tbody></table></div>`
                : `<p class="text-muted">لا توجد دفعات مسجلة لهذا الدين حتى الآن.</p>`;
            VeraApp.openModal("سجل دفعات الدين", html);
        } catch (err) {
            VeraApp.toast(err.message, "err");
        }
    }

    async function openPersonLedger(debtId) {
        const d = debts.find(x => x.id === debtId);
        if (!d) return;
        const cur = d.currency || "DZD";
        const rate = Number(VeraApp.state.settings?.usdt_exchange_rate || 245);
        const today = new Date().toLocaleDateString("en-CA", { timeZone: "Africa/Algiers" });
        const fmtVal = (v) => cur === "USDT" ? `$${Number(v || 0).toFixed(2)}` : VeraApp.fmtMoney(v);

        const samePersonDebts = debts.filter(x =>
            (x.person_name || "").trim().toLowerCase() === (d.person_name || "").trim().toLowerCase() &&
            (x.currency || "DZD") === cur
        );
        const debtIds = samePersonDebts.map(x => x.id);

        let pays = [];
        try {
            const idFilter = debtIds.join(",");
            pays = await VeraDB.select("debt_payments", `select=*&debt_id=in.(${idFilter})&order=payment_date.desc,created_at.desc`) || [];
        } catch (err) {
            VeraApp.toast(err.message, "err");
            return;
        }

        // حساب الإجماليات الحقيقية مباشرة من صفوف الحركات (entry_direction) حتى لا تتصفّر أبداً
        let sumOwedByMe = 0, sumOwedToMe = 0;
        if (pays.some(p => p.entry_direction)) {
            for (const p of pays) {
                if (p.entry_direction === "owed_by_me") {
                    sumOwedByMe += Number(p.amount_dzd || 0);
                } else {
                    sumOwedToMe += Number(p.amount_dzd || 0);
                }
            }
        } else {
            for (const row of samePersonDebts) {
                if (row.direction === "owed_by_me") {
                    sumOwedByMe += Number(row.total_amount_dzd || 0);
                    sumOwedToMe += Number(row.paid_amount_dzd || 0);
                } else {
                    sumOwedToMe += Number(row.total_amount_dzd || 0);
                    sumOwedByMe += Number(row.paid_amount_dzd || 0);
                }
            }
        }
        const net = sumOwedByMe - sumOwedToMe;
        const isSettled = Math.abs(net) < 0.005;
        const netDir = isSettled ? "settled" : (net > 0 ? "owed_by_me" : "owed_to_me");
        const netAbs = Math.abs(net);

        const dirLabel = isSettled
            ? `<span class="badge badge-info">الحساب مصفّى</span>`
            : (netDir === "owed_by_me"
                ? `<span class="badge badge-danger">دين عليّ (له عندي)</span>`
                : `<span class="badge badge-success">مدان لي (لي عنده)</span>`);

        const remEq = cur === "USDT" ? ` (${VeraApp.fmtMoney(netAbs * rate)})` : "";

        const html = `
            <div style="padding:14px;border-radius:12px;background:rgba(2,6,23,0.6);border:1px solid var(--border-gold);margin-bottom:14px;">
                <div style="font-size:1.05rem;font-weight:800;margin-bottom:10px;">${VeraApp.esc(d.person_name)} ${dirLabel} <span class="badge badge-gold">${cur}</span></div>
                <div class="grid-3" style="margin-bottom:0;gap:10px;">
                    <div class="kpi-card" style="padding:10px 12px;">
                        <div class="kpi-label">مجموع المستحقات (أعطاني/عليّ)</div>
                        <div class="mono text-danger" style="font-size:1.05rem;font-weight:800;">${fmtVal(sumOwedByMe)}</div>
                    </div>
                    <div class="kpi-card" style="padding:10px 12px;">
                        <div class="kpi-label">مجموع الدفعات (أعطيته/سددت)</div>
                        <div class="mono text-success" style="font-size:1.05rem;font-weight:800;">${fmtVal(sumOwedToMe)}</div>
                    </div>
                    <div class="kpi-card hero" style="padding:10px 12px;">
                        <div class="kpi-label">الصافي المتبقي</div>
                        <div class="mono ${isSettled ? "text-info" : (netDir === "owed_by_me" ? "text-danger" : "text-success")}" style="font-size:1.05rem;font-weight:800;">${fmtVal(netAbs)}${remEq}</div>
                    </div>
                </div>
            </div>

            <form id="ledger-entry-form" style="padding:14px;border-radius:12px;background:rgba(15,23,42,0.7);border:1px solid var(--border);margin-bottom:16px;">
                <div style="font-weight:700;margin-bottom:10px;color:var(--gold-bright);">+ تسجيل حركة جديدة في حساب ${VeraApp.esc(d.person_name)}</div>
                <div class="form-grid">
                    <div class="form-group">
                        <label>نوع الحركة *</label>
                        <select id="le-direction" required>
                            <option value="owed_by_me">📥 أعطاني مال / دين عليّ (يزيد رصيده عندي)</option>
                            <option value="owed_to_me">📤 أعطيته مال / سحبت منه / دفعة</option>
                        </select>
                    </div>
                    <div class="form-group">
                        <label>المبلغ (${cur}) *</label>
                        <input type="number" id="le-amount" min="0.01" step="0.01" required placeholder="0.00" />
                    </div>
                    <div class="form-group">
                        <label>التاريخ *</label>
                        <input type="date" id="le-date" value="${today}" required />
                    </div>
                </div>
                <div class="form-group">
                    <label>السبب / الملاحظة</label>
                    <input type="text" id="le-notes" placeholder="مثال: أخذت مال لصنع السخان، أو دفعت له دفعة..." />
                </div>
                <div style="display:flex;align-items:center;justify-content:space-between;flex-wrap:wrap;gap:10px;">
                    <label style="display:flex;align-items:center;gap:8px;cursor:pointer;font-size:0.86rem;">
                        <input type="checkbox" id="le-affect-cb" checked style="width:auto;" />
                        <span>احتساب هذه الحركة في الصندوق تلقائياً</span>
                    </label>
                    <button type="submit" class="btn btn-gold">✅ إضافة الحركة وتحديث الصافي</button>
                </div>
            </form>

            <div style="margin-bottom:8px;display:flex;align-items:center;justify-content:space-between;flex-wrap:wrap;gap:8px;">
                <strong style="font-size:0.92rem;">سجل حركات الحساب (${pays.length} حركة)</strong>
                <label style="display:flex;align-items:center;gap:6px;font-size:0.8rem;color:#fde68a;cursor:pointer;">
                    <input type="checkbox" id="le-delete-affect-cb" checked style="width:auto;" />
                    <span>عند حذف حركة: عكس تأثيرها على الصندوق</span>
                </label>
            </div>
            <div class="table-wrap" style="max-height:280px;overflow-y:auto;">
                <table>
                    <thead>
                        <tr><th>التاريخ</th><th>النوع</th><th>المبلغ</th><th>الملاحظة</th><th>الصندوق</th><th>إجراء</th></tr>
                    </thead>
                    <tbody>
                        ${pays.length === 0
                            ? `<tr><td colspan="6" class="text-muted" style="text-align:center;padding:16px;">لا توجد حركات فرعية مسجلة لهذا الحساب بعد.</td></tr>`
                            : pays.map(p => {
                                const isByMe = p.entry_direction ? p.entry_direction === "owed_by_me" : p.entry_type === "addition";
                                return `
                                    <tr>
                                        <td class="mono">${VeraApp.esc(p.payment_date)}</td>
                                        <td>${isByMe ? `<span class="badge badge-danger">📥 أعطاني/عليّ</span>` : `<span class="badge badge-success">📤 أعطيته/سددت</span>`}</td>
                                        <td class="mono" style="font-weight:700;">${fmtVal(p.amount_dzd)}</td>
                                        <td style="white-space:normal;max-width:200px;font-size:0.8rem;">${VeraApp.esc(p.notes || "-")}</td>
                                        <td>${p.affect_cashbox ? "نعم" : "لا"}</td>
                                        <td style="white-space:nowrap;">
                                            <button class="btn btn-sm" onclick="VeraFinance.editLedgerEntry('${p.id}', '${d.id}', ${Number(p.amount_dzd)}, '${VeraApp.esc(p.payment_date)}', '${VeraApp.esc(p.notes || "")}')">تعديل</button>
                                            <button class="btn btn-danger btn-sm" onclick="VeraFinance.deleteLedgerEntry('${p.id}', '${d.id}')">حذف</button>
                                        </td>
                                    </tr>
                                `;
                            }).join("")}
                    </tbody>
                </table>
            </div>
        `;

        const card = document.querySelector("#generic-modal .modal-card");
        if (card) card.style.maxWidth = "760px";
        VeraApp.openModal(`كشف حساب: ${d.person_name}`, html);

        document.getElementById("ledger-entry-form").addEventListener("submit", async (e) => {
            e.preventDefault();
            try {
                const res = await VeraDB.rpc("add_debt_ledger_entry", {
                    p_session_token: VeraDB.getSessionToken(),
                    p_debt_id: d.id,
                    p_entry_direction: document.getElementById("le-direction").value,
                    p_amount: Number(document.getElementById("le-amount").value),
                    p_entry_date: document.getElementById("le-date").value,
                    p_affect_cashbox: document.getElementById("le-affect-cb").checked,
                    p_notes: document.getElementById("le-notes").value.trim() || null
                });
                const msg = res?.action === "flipped"
                    ? "تم تسجيل الحركة وعكس اتجاه الرصيد تلقائياً!"
                    : "تم تسجيل الحركة وتحديث صافي الحساب";
                VeraApp.toast(msg, "ok");
                await load();
                await VeraApp.refreshTopbar();
                await openPersonLedger(d.id);
            } catch (err) {
                VeraApp.toast(err.message, "err");
            }
        });
    }

    async function editLedgerEntry(paymentId, debtId, curAmt, curDate, curNotes) {
        const newAmtStr = prompt("أدخل المبلغ الجديد:", String(curAmt));
        if (newAmtStr === null || newAmtStr.trim() === "") return;
        const newAmt = Number(newAmtStr);
        if (!Number.isFinite(newAmt) || newAmt <= 0) {
            VeraApp.toast("المبلغ غير صالح.", "err");
            return;
        }
        const newDate = prompt("أدخل التاريخ (YYYY-MM-DD):", curDate) || curDate;
        const newNotes = prompt("تعديل الملاحظة:", curNotes);
        try {
            await VeraDB.rpc("update_debt_ledger_entry", {
                p_session_token: VeraDB.getSessionToken(),
                p_payment_id: paymentId,
                p_new_amount: newAmt,
                p_new_date: newDate.trim(),
                p_new_notes: newNotes === null ? curNotes : newNotes.trim()
            });
            VeraApp.toast("تم تعديل الحركة وتحديث الحساب والصندوق", "ok");
            await load();
            await VeraApp.refreshTopbar();
            await openPersonLedger(debtId);
        } catch (err) {
            VeraApp.toast(err.message, "err");
        }
    }

    async function deleteLedgerEntry(paymentId, debtId) {
        const affectCb = document.getElementById("le-delete-affect-cb")?.checked ?? true;
        const msg = affectCb
            ? "هل تريد حذف هذه الحركة مع عكس تأثيرها على الصندوق؟"
            : "هل تريد حذف هذه الحركة بدون المساس برصيد الصندوق؟";
        if (!confirm(msg)) return;
        try {
            await VeraDB.rpc("delete_debt_ledger_entry", {
                p_session_token: VeraDB.getSessionToken(),
                p_payment_id: paymentId,
                p_affect_cashbox: affectCb
            });
            VeraApp.toast(affectCb ? "تم حذف الحركة وعكس الصندوق" : "تم حذف الحركة دون تغيير الصندوق", "ok");
            await load();
            await VeraApp.refreshTopbar();
            await openPersonLedger(debtId);
        } catch (err) {
            VeraApp.toast(err.message, "err");
        }
    }

    async function deleteDebt(debtId) {
        if (!confirm("هل تريد حذف هذا الدين؟")) return;
        try {
            await VeraDB.remove("debts", `id=eq.${debtId}`);
            VeraApp.toast("تم حذف السجل", "ok");
            await load();
        } catch (err) {
            VeraApp.toast(err.message, "err");
        }
    }

    function openCashboxTxModal(txType) {
        const titles = {
            expense_daily: "➖ تسجيل مصروف يومي من الصندوق",
            capital_in: "➕ إيداع رأس مال / سيولة في الصندوق",
            capital_out: "💸 سحب مبلغ من الصندوق"
        };
        const today = new Date().toLocaleDateString("en-CA", { timeZone: "Africa/Algiers" });
        const html = `
            <form id="cb-tx-form">
                <div class="form-grid">
                    <div class="form-group">
                        <label>المبلغ (دج) *</label>
                        <input type="number" id="cb-amt" min="1" step="1" required />
                    </div>
                    <div class="form-group">
                        <label>التاريخ *</label>
                        <input type="date" id="cb-date" value="${today}" required />
                    </div>
                </div>
                <div class="form-group">
                    <label>السبب / التفاصيل *</label>
                    <input type="text" id="cb-reason" required placeholder="مثال: مصاريف أكل، وقود، تغليف، شراء USDT..." />
                </div>
                <div style="display:flex;justify-content:flex-end;gap:8px;margin-top:12px;">
                    <button type="button" class="btn" onclick="VeraApp.closeModal('generic-modal')">إلغاء</button>
                    <button type="submit" class="btn btn-gold">💾 حفظ الحركة</button>
                </div>
            </form>
        `;
        VeraApp.openModal(titles[txType] || "حركة صندوق", html);

        document.getElementById("cb-tx-form").addEventListener("submit", async (e) => {
            e.preventDefault();
            try {
                await VeraDB.insert("cashbox_transactions", {
                    tx_type: txType,
                    amount_dzd: Number(document.getElementById("cb-amt").value),
                    tx_date: document.getElementById("cb-date").value,
                    reason: document.getElementById("cb-reason").value.trim(),
                    created_by: VeraApp.state.user.id
                });
                VeraApp.closeModal("generic-modal");
                VeraApp.toast("تم تحديث الصندوق في قاعدة البيانات", "ok");
                await load();
                await VeraApp.refreshTopbar();
            } catch (err) {
                VeraApp.toast(err.message, "err");
            }
        });
    }

    async function deleteCashboxTx(id) {
        if (!confirm("هل تريد حذف هذه الحركة؟ سيتم عكس أثرها على الصندوق.")) return;
        try {
            await VeraDB.remove("cashbox_transactions", `id=eq.${id}`);
            VeraApp.toast("تم حذف الحركة وعكس الرصيد", "ok");
            await load();
            await VeraApp.refreshTopbar();
        } catch (err) {
            VeraApp.toast(err.message, "err");
        }
    }

    function bindEvents() {
        document.querySelectorAll("[data-fintab]").forEach(btn => {
            btn.addEventListener("click", () => {
                document.querySelectorAll("[data-fintab]").forEach(b => b.classList.remove("active"));
                btn.classList.add("active");
                currentTab = btn.dataset.fintab;
                renderActiveTab();
            });
        });
        document.getElementById("btn-add-debt").addEventListener("click", openAddDebtModal);
    }

    return {
        load,
        bindEvents,
        openPersonLedger,
        editLedgerEntry,
        deleteLedgerEntry,
        openPayDebtModal,
        viewDebtHistory,
        deleteDebt,
        openCashboxTxModal,
        deleteCashboxTx
    };
})();
