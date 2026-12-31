window.VeraWarehouse = (() => {
    let products = [];
    let movements = [];

    async function load() {
        const [prods, movs] = await Promise.all([
            VeraDB.select("products", "select=*&is_active=eq.true&order=created_at.desc"),
            VeraDB.select("warehouse_movements", "select=*,products(name,ugs)&order=movement_date.desc,created_at.desc&limit=40")
        ]);
        products = prods || [];
        movements = movs || [];
        render();
    }

    function render() {
        const tbody = document.getElementById("wh-products-tbody");
        if (products.length === 0) {
            tbody.innerHTML = `<tr><td colspan="9" class="text-muted" style="text-align:center;padding:24px;">لا توجد منتجات مضافة بعد. اضغط على "+ منتج جديد" لإضافة أول منتج.</td></tr>`;
        } else {
            tbody.innerHTML = products.map(p => {
                const lowStock = p.stock_in_warehouse <= p.min_stock_alert;
                return `
                    <tr>
                        <td><span class="badge badge-gold mono">${VeraApp.esc(p.ugs)}</span></td>
                        <td>
                            <div style="font-weight:700;">${VeraApp.esc(p.name)}</div>
                            ${p.aliases ? `<div class="text-muted" style="font-size:0.75rem;">مرادفات الإكسال: ${VeraApp.esc(p.aliases)}</div>` : ""}
                        </td>
                        <td class="mono">${VeraApp.fmtMoney(p.cost_price_dzd)}</td>
                        <td class="mono">${VeraApp.fmtMoney(p.selling_price_dzd)}</td>
                        <td class="mono">${VeraApp.fmtMoney(p.selling_price_with_delivery_dzd)}</td>
                        <td class="mono">${VeraApp.fmtMoney(p.confirmation_fee_dzd)}</td>
                        <td>
                            <span class="badge ${lowStock ? "badge-danger" : "badge-success"} mono">${p.stock_in_warehouse} قطعة</span>
                        </td>
                        <td><span class="badge badge-warning mono">${p.stock_out_with_delivery} قطعة</span></td>
                        <td>
                            <button class="btn btn-sm" onclick="VeraWarehouse.openProductModal('${p.id}')">تعديل</button>
                        </td>
                    </tr>
                `;
            }).join("");
        }

        const movTbody = document.getElementById("wh-movements-tbody");
        const typeLabels = {
            in: `<span class="badge badge-success">إدخال للمستودع</span>`,
            out_delivery: `<span class="badge badge-warning">إخراج للتوصيل</span>`,
            return_in: `<span class="badge badge-info">مرتجع (Retour)</span>`,
            adjustment: `<span class="badge badge-gold">تسوية جرد</span>`
        };

        if (movements.length === 0) {
            movTbody.innerHTML = `<tr><td colspan="6" class="text-muted" style="text-align:center;padding:18px;">لا توجد حركات مستودع مسجلة.</td></tr>`;
        } else {
            movTbody.innerHTML = movements.map(m => `
                <tr>
                    <td class="mono">${VeraApp.esc(m.movement_date)}</td>
                    <td>${m.products ? `<span class="badge badge-gold mono">${VeraApp.esc(m.products.ugs)}</span> ${VeraApp.esc(m.products.name)}` : "-"}</td>
                    <td>${typeLabels[m.movement_type] || m.movement_type}</td>
                    <td class="mono" style="font-weight:700;">${m.quantity}</td>
                    <td>${VeraApp.esc(m.notes || "-")}</td>
                    <td><button class="btn btn-danger btn-sm" onclick="VeraWarehouse.deleteMovement('${m.id}')">حذف</button></td>
                </tr>
            `).join("");
        }
    }

    function openProductModal(productId = null) {
        const p = productId ? products.find(x => x.id === productId) : null;
        const s = VeraApp.state.settings || {};
        const html = `
            <form id="wh-product-form">
                <div class="form-grid">
                    <div class="form-group">
                        <label>كود الربط (UGS) للإعلانات *</label>
                        <input type="text" id="prod-ugs" value="${VeraApp.esc(p?.ugs || "")}" placeholder="مثال: MOQ01" required />
                    </div>
                    <div class="form-group">
                        <label>اسم المنتج (كما يظهر في الإكسال) *</label>
                        <input type="text" id="prod-name" value="${VeraApp.esc(p?.name || "")}" placeholder="مثال: موقد كهربائي محمول" required />
                    </div>
                </div>
                <div class="form-group">
                    <label>مرادفات اسم المنتج في ملف شركة التوصيل (مفصولة بفاصلة)</label>
                    <input type="text" id="prod-aliases" value="${VeraApp.esc(p?.aliases || "")}" placeholder="مثال: موقد كهربائي, موقدين" />
                </div>
                <div class="form-grid">
                    <div class="form-group">
                        <label>ثمن الشراء للقطعة (دج) *</label>
                        <input type="number" id="prod-cost" value="${p?.cost_price_dzd ?? 0}" step="1" required />
                    </div>
                    <div class="form-group">
                        <label>ثمن البيع التقريبي بدون توصيل (دج)</label>
                        <input type="number" id="prod-sell" value="${p?.selling_price_dzd ?? 0}" step="1" />
                    </div>
                    <div class="form-group">
                        <label>ثمن البيع مع التوصيل (دج)</label>
                        <input type="number" id="prod-sell-del" value="${p?.selling_price_with_delivery_dzd ?? 0}" step="1" />
                    </div>
                </div>
                <div class="form-grid">
                    <div class="form-group">
                        <label>ثمن تأكيد الطلبية للعمال (دج)</label>
                        <input type="number" id="prod-conf" value="${p?.confirmation_fee_dzd ?? s.default_confirmation_fee_dzd ?? 100}" step="1" />
                    </div>
                    <div class="form-group">
                        <label>سعر التغليف للطلبية (دج)</label>
                        <input type="number" id="prod-pack" value="${p?.packaging_fee_dzd ?? s.default_packaging_fee_dzd ?? 50}" step="1" />
                    </div>
                    <div class="form-group">
                        <label>حد التنبيه لنقص المخزون</label>
                        <input type="number" id="prod-min" value="${p?.min_stock_alert ?? 10}" step="1" />
                    </div>
                </div>
                <div style="display:flex;justify-content:flex-end;gap:8px;margin-top:12px;">
                    <button type="button" class="btn" onclick="VeraApp.closeModal('generic-modal')">إلغاء</button>
                    <button type="submit" class="btn btn-gold">💾 حفظ المنتج</button>
                </div>
            </form>
        `;
        VeraApp.openModal(p ? "تعديل منتج" : "إضافة منتج جديد", html);

        document.getElementById("wh-product-form").addEventListener("submit", async (e) => {
            e.preventDefault();
            const payload = {
                ugs: document.getElementById("prod-ugs").value.trim(),
                name: document.getElementById("prod-name").value.trim(),
                aliases: document.getElementById("prod-aliases").value.trim(),
                cost_price_dzd: Number(document.getElementById("prod-cost").value || 0),
                selling_price_dzd: Number(document.getElementById("prod-sell").value || 0),
                selling_price_with_delivery_dzd: Number(document.getElementById("prod-sell-del").value || 0),
                confirmation_fee_dzd: Number(document.getElementById("prod-conf").value || 0),
                packaging_fee_dzd: Number(document.getElementById("prod-pack").value || 0),
                min_stock_alert: Number(document.getElementById("prod-min").value || 10)
            };
            try {
                if (p) {
                    await VeraDB.update("products", `id=eq.${p.id}`, payload);
                    VeraApp.toast("تم تحديث بيانات المنتج", "ok");
                } else {
                    await VeraDB.insert("products", payload);
                    VeraApp.toast("تمت إضافة المنتج بنجاح", "ok");
                }
                VeraApp.closeModal("generic-modal");
                await load();
            } catch (err) {
                VeraApp.toast("خطأ: " + err.message, "err");
            }
        });
    }

    function openMovementModal(type) {
        if (products.length === 0) {
            VeraApp.toast("أضف منتجاً واحداً على الأقل أولاً.", "err");
            return;
        }
        const titles = {
            in: "➕ إدخال سلعة للمستودع",
            out_delivery: "🚚 إخراج سلعة اليوم (توصيل)",
            return_in: "↩️ تسجيل مرتجع (Retour)"
        };
        const today = new Date().toLocaleDateString("en-CA", { timeZone: "Africa/Algiers" });
        const html = `
            <form id="wh-mov-form">
                <div class="form-group">
                    <label>المنتج *</label>
                    <select id="mov-prod" required>
                        ${products.map(p => `<option value="${p.id}">[${VeraApp.esc(p.ugs)}] ${VeraApp.esc(p.name)} (بالمستودع: ${p.stock_in_warehouse} | بالخارج: ${p.stock_out_with_delivery})</option>`).join("")}
                    </select>
                </div>
                <div class="form-grid">
                    <div class="form-group">
                        <label>الكمية *</label>
                        <input type="number" id="mov-qty" min="1" step="1" required />
                    </div>
                    <div class="form-group">
                        <label>التاريخ *</label>
                        <input type="date" id="mov-date" value="${today}" required />
                    </div>
                </div>
                <div class="form-group">
                    <label>ملاحظة (اختياري)</label>
                    <input type="text" id="mov-notes" placeholder="مثال: دفعة اليوم أو شحنة EcoTrack" />
                </div>
                <div style="display:flex;justify-content:flex-end;gap:8px;margin-top:12px;">
                    <button type="button" class="btn" onclick="VeraApp.closeModal('generic-modal')">إلغاء</button>
                    <button type="submit" class="btn btn-gold">✅ تسجيل الحركة</button>
                </div>
            </form>
        `;
        VeraApp.openModal(titles[type] || "حركة مستودع", html);

        document.getElementById("wh-mov-form").addEventListener("submit", async (e) => {
            e.preventDefault();
            try {
                await VeraDB.insert("warehouse_movements", {
                    product_id: document.getElementById("mov-prod").value,
                    movement_type: type,
                    quantity: Math.abs(parseInt(document.getElementById("mov-qty").value, 10)),
                    movement_date: document.getElementById("mov-date").value,
                    notes: document.getElementById("mov-notes").value.trim() || null,
                    created_by: VeraApp.state.user.id
                });
                VeraApp.closeModal("generic-modal");
                VeraApp.toast("تم تحديث المستودع تلقائياً عبر قاعدة البيانات", "ok");
                await load();
            } catch (err) {
                VeraApp.toast("خطأ: " + err.message, "err");
            }
        });
    }

    async function deleteMovement(id) {
        if (!confirm("هل تريد حذف هذه الحركة؟ سيتم عكس تأثيرها على المستودع تلقائياً.")) return;
        try {
            await VeraDB.remove("warehouse_movements", `id=eq.${id}`);
            VeraApp.toast("تم حذف الحركة وعكس الرصيد", "ok");
            await load();
        } catch (err) {
            VeraApp.toast(err.message, "err");
        }
    }

    function bindEvents() {
        document.getElementById("btn-new-product").addEventListener("click", () => openProductModal(null));
    }

    return { load, bindEvents, openProductModal, openMovementModal, deleteMovement };
})();
