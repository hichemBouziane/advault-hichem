window.VeraLedger = (() => {
    let rows = [];
    let products = [];
    let debts = [];
    let activeCategory = "all";

    const catMeta = {
        direct_sale: `<span class="badge badge-success">🛍️ بيع مباشر/ساعي</span>`,
        excel_payout: `<span class="badge badge-info">📥 إكسال توصيل</span>`,
        stock_buy: `<span class="badge badge-warning">📦 شراء سلعة</span>`,
        usdt_buy: `<span class="badge badge-gold">💵 شراء USDT</span>`,
        debt: `<span class="badge badge-danger">🤝 دين / سداد</span>`,
        confirmation_pay: `<span class="badge badge-warning">🎧 عمال التأكيد</span>`,
        expense: `<span class="badge badge-danger">🧾 مصروف شركة</span>`,
        audit: `<span class="badge badge-info">🔔 جرد صندوق</span>`,
        cashbox: `<span class="badge badge-gold">💰 حركة صندوق</span>`
    };

    async function load() {
        const [logRows, prodRows, debtRows] = await Promise.all([
            VeraDB.select("unified_activity_log", "select=*&order=entry_date.desc,created_at.desc&limit=200").catch(() => []),
            VeraDB.select("products", "select=*&is_active=eq.true&order=name.asc"),
            VeraDB.select("debts", "select=id,person_name,currency,direction,remaining_amount_dzd,phone&order=priority_order.asc")
        ]);
        rows = logRows || [];
        products = prodRows || [];
        debts = debtRows || [];
        render();
    }

    function render() {
        const search = (document.getElementById("ledger-search")?.value || "").trim().toLowerCase();
        const filtered = rows.filter(r => {
            if (activeCategory !== "all" && r.category !== activeCategory) return false;
            if (search && !(r.description || "").toLowerCase().includes(search)) return false;
            return true;
        });

        const tbody = document.getElementById("ledger-tbody");
        if (!tbody) return;
        if (filtered.length === 0) {
            tbody.innerHTML = `<tr><td colspan="5" class="text-muted" style="text-align:center;padding:22px;">لا توجد عمليات مطابقة. اضغط على "⚡ + عملية جديدة" لتسجيل أول حركة.</td></tr>`;
            return;
        }

        tbody.innerHTML = filtered.map(r => {
            const amt = Number(r.amount_dzd || 0);
            const isPos = amt >= 0;
            const cur = r.currency || "DZD";
            const src = r.source_table || "cashbox";
            const amtTxt = cur === "USDT"
                ? `${isPos ? "+" : ""}$${amt.toFixed(2)} USDT`
                : `${isPos ? "+" : ""}${VeraApp.fmtMoney(amt)}`;
            return `
                <tr>
                    <td class="mono">${VeraApp.esc(r.entry_date)}</td>
                    <td>${catMeta[r.category] || r.category}</td>
                    <td class="mono ${isPos ? "text-success" : "text-danger"}" style="font-weight:700;">${amtTxt}</td>
                    <td style="white-space:normal;max-width:440px;">${VeraApp.esc(r.description || "-")}</td>
                    <td style="white-space:nowrap;">
                        <button class="btn btn-sm" onclick="VeraLedger.openEditModal('${r.id}', '${src}', ${Math.abs(amt)}, '${VeraApp.esc(r.entry_date)}', '${VeraApp.esc((r.description || "").replace(/'/g, "\\'"))}', '${cur}')">تعديل</button>
                        <button class="btn btn-danger btn-sm" onclick="VeraLedger.deleteEntry('${r.id}', '${src}')">حذف</button>
                    </td>
                </tr>
            `;
        }).join("");
    }

    function openNewActionModal() {
        const today = new Date().toLocaleDateString("en-CA", { timeZone: "Africa/Algiers" });
        const s = VeraApp.state.settings || {};
        const prodOptions = products.map(p => `<option value="${p.id}" data-sell="${p.selling_price_dzd}" data-cost="${p.cost_price_dzd}" data-pack="${p.packaging_fee_dzd ?? s.default_packaging_fee_dzd ?? 50}" data-conf="${p.confirmation_fee_dzd ?? s.default_confirmation_fee_dzd ?? 100}">[${VeraApp.esc(p.ugs)}] ${VeraApp.esc(p.name)} (بالمستودع: ${p.stock_in_warehouse})</option>`).join("");

        const personMap = new Map();
        for (const d of debts) {
            const nm = (d.person_name || "").trim();
            if (nm && !personMap.has(nm)) personMap.set(nm, d.phone || "");
        }
        const savedNames = Array.from(personMap.keys()).sort((a, b) => a.localeCompare(b, "ar"));

        const html = `
            <form id="ledger-new-form">
                <div class="form-grid">
                    <div class="form-group">
                        <label>نوع العملية *</label>
                        <select id="ln-type" required>
                            <option value="direct_sale">🛍️ بيع مباشر / ساعي بريد (بدون شركة توصيل)</option>
                            <option value="stock_buy">📦 شراء سلعة (للمستودع + حفظ الصرف)</option>
                            <option value="usdt_buy">💵 شراء USDT (تحديث سعر الصرف تلقائياً)</option>
                            <option value="debt">🤝 دين جديد / دفع من أو لمدين</option>
                            <option value="confirmation_pay">🎧 دفع مستحقات عمال التأكيد</option>
                            <option value="expense">🧾 مصروف للشركة (تغليف، نقل، أدوات...)</option>
                        </select>
                    </div>
                    <div class="form-group">
                        <label>التاريخ *</label>
                        <input type="date" id="ln-date" value="${today}" required />
                    </div>
                </div>

                <!-- 1. بيع مباشر / ساعي بريد -->
                <div class="ln-pane" data-pane="direct_sale">
                    <div class="form-group">
                        <label>المنتج *</label>
                        <select id="ln-ds-prod">${prodOptions}</select>
                    </div>
                    <div class="form-grid">
                        <div class="form-group">
                            <label>طريقة التسليم</label>
                            <select id="ln-ds-method">
                                <option value="direct">يداً بيد (مباشر)</option>
                                <option value="courier">ساعي بريد خاص</option>
                            </select>
                        </div>
                        <div class="form-group">
                            <label>الكمية *</label>
                            <input type="number" id="ln-ds-qty" min="1" value="1" />
                        </div>
                        <div class="form-group">
                            <label>ثمن البيع الإجمالي (دج) *</label>
                            <input type="number" id="ln-ds-gross" min="0" step="1" />
                        </div>
                        <div class="form-group">
                            <label>سعر ساعي البريد (دج)</label>
                            <input type="number" id="ln-ds-courier" min="0" step="1" value="0" />
                        </div>
                        <div class="form-group">
                            <label>التغليف (دج)</label>
                            <input type="number" id="ln-ds-pack" min="0" step="1" value="${s.default_packaging_fee_dzd ?? 50}" />
                        </div>
                        <div class="form-group">
                            <label>تأكيد الطلبية (دج)</label>
                            <input type="number" id="ln-ds-conf" min="0" step="1" value="${s.default_confirmation_fee_dzd ?? 100}" />
                        </div>
                    </div>
                    <div class="form-group">
                        <label>اسم الزبون (اختياري)</label>
                        <input type="text" id="ln-ds-customer" placeholder="اسم الزبون..." />
                    </div>
                </div>

                <!-- 2. شراء سلعة -->
                <div class="ln-pane" data-pane="stock_buy" style="display:none;">
                    <div class="form-group">
                        <label>المنتج *</label>
                        <select id="ln-sb-prod">${prodOptions}</select>
                    </div>
                    <div class="form-grid">
                        <div class="form-group">
                            <label>الكمية المشتراة *</label>
                            <input type="number" id="ln-sb-qty" min="1" value="1" />
                        </div>
                        <div class="form-group">
                            <label>المبلغ المسحوب من الصندوق (دج) *</label>
                            <input type="number" id="ln-sb-withdrawn" min="1" step="1" placeholder="مثال: 28000" />
                        </div>
                        <div class="form-group">
                            <label>التكلفة الفعلية (دج) — اتركها فارغة إن كنت لا تعرفها</label>
                            <input type="number" id="ln-sb-actual" min="0" step="1" placeholder="مثال: 27250" />
                        </div>
                    </div>
                </div>

                <!-- 3. شراء USDT -->
                <div class="ln-pane" data-pane="usdt_buy" style="display:none;">
                    <div class="form-grid">
                        <div class="form-group">
                            <label>المبلغ المدفوع بالدينار (دج) *</label>
                            <input type="number" id="ln-usdt-dzd" min="1" step="1" />
                        </div>
                        <div class="form-group">
                            <label>كمية USDT المستلمة ($) *</label>
                            <input type="number" id="ln-usdt-amt" min="0.01" step="0.01" />
                        </div>
                    </div>
                    <div id="ln-usdt-rate-preview" class="text-gold" style="font-size:0.86rem;margin-bottom:8px;"></div>
                    <label style="display:flex;align-items:center;gap:8px;cursor:pointer;font-size:0.86rem;margin-bottom:6px;">
                        <input type="checkbox" id="ln-usdt-link-kadi" checked style="width:auto;" />
                        <span>إضافة كمية USDT تلقائياً كدفعة لحساب <strong>قضي شوب ($)</strong></span>
                    </label>
                </div>

                <!-- 4. دين / سداد مدين -->
                <div class="ln-pane" data-pane="debt" style="display:none;">
                    <div class="form-grid">
                        <div class="form-group">
                            <label>الاتجاه *</label>
                            <select id="ln-d-dir">
                                <option value="owed_by_me">📥 أعطاني مال / دين عليّ</option>
                                <option value="owed_to_me">📤 أعطيته مال / دفع لي / سحبت</option>
                            </select>
                        </div>
                        <div class="form-group">
                            <label>الشخص *</label>
                            <select id="ln-d-person">
                                ${savedNames.map(n => `<option value="${VeraApp.esc(n)}">${VeraApp.esc(n)}</option>`).join("")}
                                <option value="__NEW__" ${savedNames.length === 0 ? "selected" : ""}>+ إضافة اسم جديد...</option>
                            </select>
                            <input type="text" id="ln-d-new" placeholder="الاسم الجديد..." style="margin-top:6px;display:${savedNames.length === 0 ? "block" : "none"};" />
                        </div>
                        <div class="form-group">
                            <label>العملة *</label>
                            <select id="ln-d-cur">
                                <option value="DZD">DZD</option>
                                <option value="USDT">USDT</option>
                            </select>
                        </div>
                        <div class="form-group">
                            <label>المبلغ *</label>
                            <input type="number" id="ln-d-amt" min="0.01" step="0.01" />
                        </div>
                    </div>
                    <label style="display:flex;align-items:center;gap:8px;cursor:pointer;font-size:0.86rem;margin-top:4px;">
                        <input type="checkbox" id="ln-d-affect-cb" checked style="width:auto;" />
                        <span>احتساب هذا المبلغ في الصندوق تلقائياً (دخول/خروج)</span>
                    </label>
                </div>

                <!-- 5. عمال التأكيد -->
                <div class="ln-pane" data-pane="confirmation_pay" style="display:none;">
                    <div class="form-group">
                        <label>المبلغ المدفوع لعمال التأكيد (دج) *</label>
                        <input type="number" id="ln-cf-amt" min="1" step="1" />
                    </div>
                </div>

                <!-- 6. مصروف للشركة -->
                <div class="ln-pane" data-pane="expense" style="display:none;">
                    <div class="form-grid">
                        <div class="form-group">
                            <label>التصنيف</label>
                            <select id="ln-ex-cat">
                                <option value="تغليف">تغليف</option>
                                <option value="نقل وبنزين">نقل وبنزين</option>
                                <option value="أدوات ومستلزمات">أدوات ومستلزمات</option>
                                <option value="إعلانات وتصوير">إعلانات وتصوير</option>
                                <option value="مصروف آخر">مصروف آخر</option>
                            </select>
                        </div>
                        <div class="form-group">
                            <label>المبلغ (دج) *</label>
                            <input type="number" id="ln-ex-amt" min="1" step="1" />
                        </div>
                    </div>
                </div>

                <div class="form-group">
                    <label>ملاحظة / تفاصيل</label>
                    <input type="text" id="ln-notes" placeholder="اكتب أي تفاصيل إضافية..." />
                </div>

                <div style="display:flex;justify-content:flex-end;gap:8px;margin-top:12px;">
                    <button type="button" class="btn" onclick="VeraApp.closeModal('generic-modal')">إلغاء</button>
                    <button type="submit" class="btn btn-gold">💾 تسجيل العملية الآن</button>
                </div>
            </form>
        `;

        const card = document.querySelector("#generic-modal .modal-card");
        if (card) card.style.maxWidth = "640px";
        VeraApp.openModal("⚡ تسجيل عملية جديدة", html);

        const typeSel = document.getElementById("ln-type");
        const syncPanes = () => {
            const val = typeSel.value;
            document.querySelectorAll(".ln-pane").forEach(p => {
                p.style.display = p.dataset.pane === val ? "block" : "none";
            });
        };
        typeSel.addEventListener("change", syncPanes);

        // تعبئة السعر الافتراضي عند اختيار منتج في البيع المباشر
        const dsProd = document.getElementById("ln-ds-prod");
        const syncDsPrice = () => {
            const opt = dsProd.options[dsProd.selectedIndex];
            if (!opt) return;
            const qty = Math.max(1, Number(document.getElementById("ln-ds-qty").value || 1));
            document.getElementById("ln-ds-gross").value = Number(opt.dataset.sell || 0) * qty;
            document.getElementById("ln-ds-pack").value = Number(opt.dataset.pack || 0);
            document.getElementById("ln-ds-conf").value = Number(opt.dataset.conf || 0);
        };
        dsProd.addEventListener("change", syncDsPrice);
        document.getElementById("ln-ds-qty").addEventListener("input", syncDsPrice);
        syncDsPrice();

        // حساب سعر صرف USDT تلقائياً
        const calcUsdt = () => {
            const dzd = Number(document.getElementById("ln-usdt-dzd").value || 0);
            const amt = Number(document.getElementById("ln-usdt-amt").value || 0);
            const prev = document.getElementById("ln-usdt-rate-preview");
            prev.textContent = (dzd > 0 && amt > 0) ? `سعر الصرف المحسوب: ${(dzd / amt).toFixed(2)} دج / USDT` : "";
        };
        document.getElementById("ln-usdt-dzd").addEventListener("input", calcUsdt);
        document.getElementById("ln-usdt-amt").addEventListener("input", calcUsdt);

        // إظهار حقل الاسم الجديد للديون
        const dPerson = document.getElementById("ln-d-person");
        const dNew = document.getElementById("ln-d-new");
        dPerson.addEventListener("change", () => {
            dNew.style.display = dPerson.value === "__NEW__" ? "block" : "none";
        });

        document.getElementById("ledger-new-form").addEventListener("submit", async (e) => {
            e.preventDefault();
            const type = typeSel.value;
            const date = document.getElementById("ln-date").value;
            const notes = document.getElementById("ln-notes").value.trim() || null;
            const tok = VeraDB.getSessionToken();

            try {
                if (type === "direct_sale") {
                    const res = await VeraDB.rpc("record_direct_sale", {
                        p_session_token: tok,
                        p_product_id: document.getElementById("ln-ds-prod").value,
                        p_quantity: parseInt(document.getElementById("ln-ds-qty").value || "1", 10),
                        p_gross_dzd: Number(document.getElementById("ln-ds-gross").value || 0),
                        p_courier_fee_dzd: Number(document.getElementById("ln-ds-courier").value || 0),
                        p_packaging_fee_dzd: Number(document.getElementById("ln-ds-pack").value || 0),
                        p_confirmation_fee_dzd: Number(document.getElementById("ln-ds-conf").value || 0),
                        p_customer_name: document.getElementById("ln-ds-customer").value.trim() || null,
                        p_delivery_method: document.getElementById("ln-ds-method").value,
                        p_sale_date: date,
                        p_notes: notes
                    });
                    VeraApp.toast(`تم تسجيل البيع! صافي الفائدة: ${VeraApp.fmtMoney(res.net_profit_dzd)}`, "ok");
                } else if (type === "stock_buy") {
                    const actualRaw = document.getElementById("ln-sb-actual").value.trim();
                    await VeraDB.rpc("record_stock_purchase", {
                        p_session_token: tok,
                        p_product_id: document.getElementById("ln-sb-prod").value,
                        p_quantity: parseInt(document.getElementById("ln-sb-qty").value || "1", 10),
                        p_withdrawn_dzd: Number(document.getElementById("ln-sb-withdrawn").value || 0),
                        p_actual_cost_dzd: actualRaw === "" ? null : Number(actualRaw),
                        p_purchase_date: date,
                        p_notes: notes
                    });
                    VeraApp.toast("تم تسجيل شراء السلعة وإدخالها للمستودع", "ok");
                } else if (type === "usdt_buy") {
                    const res = await VeraDB.rpc("record_usdt_purchase", {
                        p_session_token: tok,
                        p_dzd_spent: Number(document.getElementById("ln-usdt-dzd").value || 0),
                        p_usdt_received: Number(document.getElementById("ln-usdt-amt").value || 0),
                        p_purchase_date: date,
                        p_notes: notes,
                        p_link_kadi_shop: document.getElementById("ln-usdt-link-kadi").checked
                    });
                    VeraApp.toast(
                        `تم شراء USDT بسعر ${res.calculated_rate} دج` + (res.linked_kadi_shop ? " وأُضيفت تلقائياً لحساب قضي شوب ($)" : ""),
                        "ok"
                    );
                } else if (type === "debt") {
                    const pName = dPerson.value === "__NEW__" ? dNew.value.trim() : dPerson.value.trim();
                    if (!pName) { VeraApp.toast("يرجى اختيار أو كتابة اسم الشخص.", "err"); return; }
                    await VeraDB.rpc("add_or_merge_debt", {
                        p_session_token: tok,
                        p_person_name: pName,
                        p_direction: document.getElementById("ln-d-dir").value,
                        p_currency: document.getElementById("ln-d-cur").value,
                        p_amount: Number(document.getElementById("ln-d-amt").value || 0),
                        p_priority: 1,
                        p_phone: null,
                        p_due_date: null,
                        p_notes: notes,
                        p_affect_cashbox: document.getElementById("ln-d-affect-cb").checked
                    });
                    VeraApp.toast("تم تحديث حساب الدين بنجاح", "ok");
                } else if (type === "confirmation_pay") {
                    await VeraDB.insert("cashbox_transactions", {
                        tx_type: "expense_daily",
                        amount_dzd: Number(document.getElementById("ln-cf-amt").value || 0),
                        reason: "عمال التأكيد: " + (notes || "دفع مستحقات تأكيد الطلبيات"),
                        tx_date: date,
                        created_by: VeraApp.state.user.id
                    });
                    VeraApp.toast("تم تسجيل دفع مستحقات عمال التأكيد", "ok");
                } else if (type === "expense") {
                    const cat = document.getElementById("ln-ex-cat").value;
                    await VeraDB.insert("cashbox_transactions", {
                        tx_type: "expense_daily",
                        amount_dzd: Number(document.getElementById("ln-ex-amt").value || 0),
                        reason: `[${cat}] ` + (notes || "مصروف للشركة"),
                        tx_date: date,
                        created_by: VeraApp.state.user.id
                    });
                    VeraApp.toast("تم تسجيل المصروف وخصمه من الصندوق", "ok");
                }

                VeraApp.closeModal("generic-modal");
                await VeraApp.refreshTopbar();
                await load();
            } catch (err) {
                VeraApp.toast(err.message, "err");
            }
        });
    }

    function bindEvents() {
        document.getElementById("btn-ledger-new")?.addEventListener("click", openNewActionModal);
        document.getElementById("ledger-search")?.addEventListener("input", render);
        document.querySelectorAll("[data-lcat]").forEach(btn => {
            btn.addEventListener("click", () => {
                document.querySelectorAll("[data-lcat]").forEach(b => b.classList.remove("active"));
                btn.classList.add("active");
                activeCategory = btn.dataset.lcat;
                render();
            });
        });
    }

    function openEditModal(id, sourceTable, absAmt, curDate, curDesc, curCurrency) {
        const html = `
            <form id="ledger-edit-form">
                <div class="form-grid">
                    <div class="form-group">
                        <label>المبلغ الجديد (${VeraApp.esc(curCurrency)}) *</label>
                        <input type="number" id="le-edit-amt" min="0.01" step="0.01" value="${absAmt}" required />
                    </div>
                    <div class="form-group">
                        <label>التاريخ *</label>
                        <input type="date" id="le-edit-date" value="${VeraApp.esc(curDate)}" required />
                    </div>
                </div>
                <div class="form-group">
                    <label>البيان / التفاصيل *</label>
                    <input type="text" id="le-edit-reason" value="${VeraApp.esc(curDesc)}" required />
                </div>
                <div style="display:flex;justify-content:flex-end;gap:8px;margin-top:12px;">
                    <button type="button" class="btn" onclick="VeraApp.closeModal('generic-modal')">إلغاء</button>
                    <button type="submit" class="btn btn-gold">💾 حفظ التعديل</button>
                </div>
            </form>
        `;
        VeraApp.openModal("✏️ تعديل العملية", html);
        document.getElementById("ledger-edit-form").addEventListener("submit", async (e) => {
            e.preventDefault();
            try {
                await VeraDB.rpc("edit_any_ledger_entry", {
                    p_session_token: VeraDB.getSessionToken(),
                    p_id: id,
                    p_source_table: sourceTable,
                    p_new_amount: Number(document.getElementById("le-edit-amt").value),
                    p_new_date: document.getElementById("le-edit-date").value,
                    p_new_reason: document.getElementById("le-edit-reason").value.trim()
                });
                VeraApp.closeModal("generic-modal");
                VeraApp.toast("تم تعديل العملية وتحديث الصندوق والدين تلقائياً", "ok");
                await VeraApp.refreshTopbar();
                await load();
            } catch (err) {
                VeraApp.toast(err.message, "err");
            }
        });
    }

    async function deleteEntry(id, sourceTable) {
        if (!confirm("هل تريد حذف هذه العملية نهائياً؟ سيتم عكس تأثيرها على الصندوق والدين المرتبط تلقائياً.")) return;
        try {
            await VeraDB.rpc("delete_any_ledger_entry", {
                p_session_token: VeraDB.getSessionToken(),
                p_id: id,
                p_source_table: sourceTable
            });
            VeraApp.toast("تم حذف العملية وعكس تأثيرها", "ok");
            await VeraApp.refreshTopbar();
            await load();
        } catch (err) {
            VeraApp.toast(err.message, "err");
        }
    }

    return { load, bindEvents, openNewActionModal, openEditModal, deleteEntry };
})();
