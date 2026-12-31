window.VeraExcel = (() => {
    let products = [];
    let previewItems = [];
    let currentFileName = "";
    let batches = [];
    let adsInsights = [];

    function cleanNum(val) {
        if (val === null || val === undefined) return 0;
        // تحويل علامة السالب اليونيكود (إن وجدت) وحذف المسافات وأي رموز غير رقمية
        const normalized = String(val).replace(/[\u2212\u2013\u2014]/g, "-").trim();
        const cleaned = normalized.replace(/[^0-9.\-]/g, "");
        const num = parseFloat(cleaned);
        return Number.isFinite(num) ? num : 0;
    }

    // قراءة خانة montant عند وجود سعرين مثل "2980/2980" أو شرطة مائلة "5000/" — نأخذ سعراً واحداً فقط
    function parseMontant(val) {
        if (val === null || val === undefined) return 0;
        const parts = String(val)
            .split("/")
            .map(p => p.trim())
            .filter(p => /[0-9]/.test(p));
        if (parts.length === 0) return 0;
        return cleanNum(parts[0]);
    }

    // محلل CSV دقيق يدعم الفواصل داخل علامات التنصيص وتعدد الجداول في نفس ملف EcoTrack
    function parseCsvRows(text) {
        const cleanText = text.replace(/^\uFEFF/, "");
        const rows = [];
        let row = [];
        let cur = "";
        let inQuotes = false;

        for (let i = 0; i < cleanText.length; i++) {
            const ch = cleanText[i];
            if (ch === '"') {
                if (inQuotes && cleanText[i + 1] === '"') {
                    cur += '"';
                    i++;
                } else {
                    inQuotes = !inQuotes;
                }
            } else if (ch === "," && !inQuotes) {
                row.push(cur.trim());
                cur = "";
            } else if ((ch === "\n" || ch === "\r") && !inQuotes) {
                if (ch === "\r" && cleanText[i + 1] === "\n") i++;
                row.push(cur.trim());
                if (row.some(cell => cell !== "")) rows.push(row);
                row = [];
                cur = "";
            } else {
                cur += ch;
            }
        }
        if (cur.length > 0 || row.length > 0) {
            row.push(cur.trim());
            if (row.some(cell => cell !== "")) rows.push(row);
        }
        return rows;
    }

    function extractQtyFromProductText(rawText) {
        if (!rawText) return 1;
        // مثال EcoTrack للباقات: "(2 موقد كهربائي   التوصيل مجاني   1 x موقد كهربائي محمول)"
        const bundlePrefix = rawText.match(/^\(\s*([0-9]+)\s+(?![xX×])/);
        const xBefore = rawText.match(/(?:^|\s|\()([0-9]+)\s*[xX×]/);
        const xAfter = rawText.match(/[xX×]\s*([0-9]+)(?:\s|\)|$)/);

        const xCount = xBefore ? Math.max(1, parseInt(xBefore[1], 10)) : (xAfter ? Math.max(1, parseInt(xAfter[1], 10)) : 1);
        if (bundlePrefix) {
            const packQty = Math.max(1, parseInt(bundlePrefix[1], 10));
            return packQty * xCount;
        }
        return xCount;
    }

    function matchProductByText(rawText) {
        const norm = (rawText || "").toLowerCase();
        if (!norm) return null;

        // مطابقة بالاسم أو UGS أو المرادفات (الأطول أولاً)
        let best = null;
        let bestLen = 0;

        for (const p of products) {
            const candidates = [p.name, p.ugs, ...(p.aliases || "").split(",")]
                .map(s => s.trim().toLowerCase())
                .filter(s => s.length >= 2);
            for (const c of candidates) {
                if (norm.includes(c) && c.length > bestLen) {
                    best = p;
                    bestLen = c.length;
                }
            }
        }
        return best;
    }

    function parseEcoTrackMatrix(matrix) {
        const settings = VeraApp.state.settings || {};
        const defPack = Number(settings.default_packaging_fee_dzd ?? 50);
        const defConf = Number(settings.default_confirmation_fee_dzd ?? 100);

        let colMap = null;
        const parsed = [];
        const seenTrackingsInFile = new Set();

        for (const row of matrix) {
            const lowerRow = row.map(c => String(c || "").trim().toLowerCase());
            // اكتشاف سطر العناوين (يدعم تكرار سطر العناوين في نفس الملف كما في EcoTrack)
            const trIdx = lowerRow.findIndex(c => c === "tracking");
            const netIdx = lowerRow.findIndex(c => c.includes("net recouvert") || c === "net");
            if (trIdx !== -1 && (netIdx !== -1 || lowerRow.some(c => c === "montant"))) {
                colMap = {
                    tracking: trIdx,
                    reference: lowerRow.findIndex(c => c.includes("réference") || c.includes("reference")),
                    customer: lowerRow.findIndex(c => c.includes("déstinataire") || c.includes("destinataire") || c.includes("client")),
                    phone: lowerRow.findIndex(c => c.includes("téléphone") || c.includes("telephone") || c.includes("phone")),
                    commune: lowerRow.findIndex(c => c === "commune"),
                    wilaya: lowerRow.findIndex(c => c === "wilaya"),
                    products: lowerRow.findIndex(c => c.includes("produit")),
                    deliveredAt: lowerRow.findIndex(c => c.includes("livré le") || c.includes("livre le")),
                    encaisseAt: lowerRow.findIndex(c => c.includes("encaissé le") || c.includes("encaisse le")),
                    montant: lowerRow.findIndex(c => c === "montant"),
                    deliveryFee: lowerRow.findIndex(c => c.includes("frais de livraison")),
                    serviceFee: lowerRow.findIndex(c => c.includes("total frais de service")),
                    netRecouvert: netIdx
                };
                continue;
            }

            if (!colMap) continue;
            const tracking = String(row[colMap.tracking] || "").trim();
            if (!tracking || tracking.toLowerCase() === "tracking" || tracking.toLowerCase().includes("historique")) continue;
            if (seenTrackingsInFile.has(tracking)) continue;
            seenTrackingsInFile.add(tracking);

            const rawProd = colMap.products >= 0 ? String(row[colMap.products] || "").trim() : "";
            const matched = matchProductByText(rawProd);
            const qty = extractQtyFromProductText(rawProd);

            const gross = colMap.montant >= 0 ? parseMontant(row[colMap.montant]) : 0;
            const delivFee = colMap.deliveryFee >= 0 ? cleanNum(row[colMap.deliveryFee]) : 0;
            const svcFee = colMap.serviceFee >= 0 ? cleanNum(row[colMap.serviceFee]) : delivFee;
            // السماح بالقيم السالبة عند تعويض الزبون (مثال: 0 - 770 = -770)
            const netRecRaw = colMap.netRecouvert >= 0 ? row[colMap.netRecouvert] : "";
            const netRec = (colMap.netRecouvert >= 0 && String(netRecRaw ?? "").trim() !== "")
                ? cleanNum(netRecRaw)
                : (gross - svcFee);

            parsed.push({
                tracking_code: tracking,
                reference: colMap.reference >= 0 ? String(row[colMap.reference] || "").trim() : "",
                customer_name: colMap.customer >= 0 ? String(row[colMap.customer] || "").trim() : "",
                phone: colMap.phone >= 0 ? String(row[colMap.phone] || "").trim() : "",
                wilaya: colMap.wilaya >= 0 ? String(row[colMap.wilaya] || "").trim() : "",
                commune: colMap.commune >= 0 ? String(row[colMap.commune] || "").trim() : "",
                raw_products_text: rawProd,
                product_id: matched ? matched.id : "",
                quantity: qty,
                gross_amount_dzd: gross,
                delivery_fee_dzd: delivFee,
                service_fees_dzd: svcFee,
                net_recouvert_dzd: netRec,
                unit_cost_dzd: matched ? Number(matched.cost_price_dzd || 0) : 0,
                packaging_fee_dzd: matched ? Number(matched.packaging_fee_dzd ?? defPack) : defPack,
                confirmation_fee_dzd: matched ? Number(matched.confirmation_fee_dzd ?? defConf) : defConf,
                delivered_at: colMap.deliveredAt >= 0 ? String(row[colMap.deliveredAt] || "").trim() : "",
                encaisse_at: colMap.encaisseAt >= 0 ? String(row[colMap.encaisseAt] || "").trim() : "",
                isDuplicateInDb: false
            });
        }
        return parsed;
    }

    async function handleFile(file) {
        if (!file) return;
        currentFileName = file.name;
        let matrix = [];

        try {
            if (file.name.toLowerCase().endsWith(".csv")) {
                const text = await file.text();
                matrix = parseCsvRows(text);
            } else {
                const buf = await file.arrayBuffer();
                const wb = XLSX.read(buf, { type: "array" });
                const firstSheet = wb.Sheets[wb.SheetNames[0]];
                matrix = XLSX.utils.sheet_to_json(firstSheet, { header: 1, raw: false, defval: "" });
            }

            let items = parseEcoTrackMatrix(matrix);
            if (items.length === 0) {
                VeraApp.toast("لم يتم العثور على طلبيات صالحة في هذا الملف. تأكد من أعمدة Tracking و Net recouvert.", "err");
                return;
            }

            // فحص الطلبيات المكررة في قاعدة البيانات
            const trackings = items.map(x => x.tracking_code);
            const existing = await VeraDB.rpc("check_existing_trackings", {
                p_session_token: VeraDB.getSessionToken(),
                p_trackings: trackings
            });
            const existingSet = new Set((existing || []).map(x => x.tracking_code));

            let dupCount = 0;
            previewItems = items.filter(it => {
                if (existingSet.has(it.tracking_code)) {
                    dupCount++;
                    return false;
                }
                return true;
            });

            if (dupCount > 0) {
                VeraApp.toast(`تم استبعاد ${dupCount} طلبية لأنها محفوظة مسبقاً في قاعدة البيانات`, "ok");
            }
            if (previewItems.length === 0) {
                VeraApp.toast("جميع الطلبيات في هذا الملف مسجلة مسبقاً في قاعدة البيانات.", "err");
                return;
            }

            const settings = VeraApp.state.settings || {};
            document.getElementById("ex-default-pack").value = settings.default_packaging_fee_dzd ?? 50;
            document.getElementById("ex-default-conf").value = settings.default_confirmation_fee_dzd ?? 100;
            document.getElementById("ex-payout-date").value = new Date().toLocaleDateString("en-CA", { timeZone: "Africa/Algiers" });
            document.getElementById("excel-workbench").style.display = "block";
            renderPreview();
        } catch (err) {
            VeraApp.toast("تعذر قراءة الملف: " + err.message, "err");
        }
    }

    function computeSummaries() {
        let sumNet = 0, sumCosts = 0, sumProfit = 0;
        for (const it of previewItems) {
            const cost = Number(it.unit_cost_dzd || 0) * Number(it.quantity || 1);
            const pack = Number(it.packaging_fee_dzd || 0);
            const conf = Number(it.confirmation_fee_dzd || 0);
            const net = Number(it.net_recouvert_dzd || 0);
            sumNet += net;
            sumCosts += cost + pack + conf;
            sumProfit += (net - cost - pack - conf);
        }
        document.getElementById("ex-sum-orders").textContent = previewItems.length;
        document.getElementById("ex-sum-net").textContent = VeraApp.fmtMoney(sumNet);
        document.getElementById("ex-sum-costs").textContent = VeraApp.fmtMoney(sumCosts);
        const profEl = document.getElementById("ex-sum-profit");
        profEl.textContent = VeraApp.fmtMoney(sumProfit);
        profEl.className = "kpi-value " + (sumProfit >= 0 ? "text-success" : "text-danger");
    }

    function renderPreview() {
        const tbody = document.getElementById("ex-preview-tbody");
        const prodOpts = (selId) => `<option value="">-- اختر منتج --</option>` +
            products.map(p => `<option value="${p.id}" ${p.id === selId ? "selected" : ""}>[${VeraApp.esc(p.ugs)}] ${VeraApp.esc(p.name)}</option>`).join("");

        tbody.innerHTML = previewItems.map((it, idx) => {
            const profit = Number(it.net_recouvert_dzd) - Number(it.packaging_fee_dzd) - Number(it.confirmation_fee_dzd) - (Number(it.unit_cost_dzd) * Number(it.quantity));
            return `
                <tr data-idx="${idx}">
                    <td><button class="btn btn-danger btn-sm" onclick="VeraExcel.removeRow(${idx})">✕</button></td>
                    <td class="mono" style="font-size:0.78rem;">${VeraApp.esc(it.tracking_code)}</td>
                    <td>
                        <div>${VeraApp.esc(it.customer_name || "-")}</div>
                        <div class="text-muted" style="font-size:0.75rem;">${VeraApp.esc(it.wilaya)}</div>
                    </td>
                    <td style="max-width:210px;white-space:normal;font-size:0.78rem;">${VeraApp.esc(it.raw_products_text)}</td>
                    <td>
                        <select class="cell-input" onchange="VeraExcel.onProductSelect(${idx}, this.value)">
                            ${prodOpts(it.product_id)}
                        </select>
                    </td>
                    <td><input class="cell-input mono" type="number" min="1" value="${it.quantity}" style="width:65px;" onchange="VeraExcel.updateField(${idx}, 'quantity', this.value)" /></td>
                    <td class="mono">${VeraApp.fmtMoney(it.gross_amount_dzd)}</td>
                    <td class="mono text-muted">${VeraApp.fmtMoney(it.service_fees_dzd)}</td>
                    <td><input class="cell-input mono" type="number" value="${it.net_recouvert_dzd}" style="width:95px;" onchange="VeraExcel.updateField(${idx}, 'net_recouvert_dzd', this.value)" /></td>
                    <td><input class="cell-input mono" type="number" value="${it.unit_cost_dzd}" style="width:95px;" onchange="VeraExcel.updateField(${idx}, 'unit_cost_dzd', this.value)" /></td>
                    <td><input class="cell-input mono" type="number" value="${it.packaging_fee_dzd}" style="width:80px;" onchange="VeraExcel.updateField(${idx}, 'packaging_fee_dzd', this.value)" /></td>
                    <td><input class="cell-input mono" type="number" value="${it.confirmation_fee_dzd}" style="width:80px;" onchange="VeraExcel.updateField(${idx}, 'confirmation_fee_dzd', this.value)" /></td>
                    <td class="mono ${profit >= 0 ? "text-success" : "text-danger"}" style="font-weight:700;">${VeraApp.fmtMoney(profit)}</td>
                </tr>
            `;
        }).join("");
        computeSummaries();
    }

    function onProductSelect(idx, prodId) {
        const it = previewItems[idx];
        it.product_id = prodId;
        const p = products.find(x => x.id === prodId);
        if (p) {
            it.unit_cost_dzd = Number(p.cost_price_dzd || 0);
            it.packaging_fee_dzd = Number(p.packaging_fee_dzd ?? it.packaging_fee_dzd);
            it.confirmation_fee_dzd = Number(p.confirmation_fee_dzd ?? it.confirmation_fee_dzd);
        }
        renderPreview();
    }

    function updateField(idx, field, val) {
        previewItems[idx][field] = field === "quantity" ? Math.max(1, parseInt(val || 1, 10)) : Number(val || 0);
        renderPreview();
    }

    function removeRow(idx) {
        previewItems.splice(idx, 1);
        renderPreview();
    }

    async function load() {
        const [prods, batchRows, adsRows] = await Promise.all([
            VeraDB.select("products", "select=*&is_active=eq.true&order=name.asc"),
            VeraDB.select("payout_batches", "select=*&order=payout_date.desc,created_at.desc&limit=50"),
            VeraDB.select("fb_ads_insights", "select=insight_date,spend_usd&order=insight_date.desc&limit=3000").catch(() => [])
        ]);
        products = prods || [];
        batches = batchRows || [];
        adsInsights = adsRows || [];
        renderBatches();
    }

    function addDaysStr(dateStr, deltaDays) {
        const d = new Date(dateStr + "T00:00:00Z");
        d.setUTCDate(d.getUTCDate() + deltaDays);
        return d.toISOString().slice(0, 10);
    }

    function daysBetweenInclusive(startStr, endStr) {
        const a = new Date(startStr + "T00:00:00Z").getTime();
        const b = new Date(endStr + "T00:00:00Z").getTime();
        if (b < a) return 0;
        return Math.round((b - a) / 86400000) + 1;
    }

    function fmtShortDate(dateStr) {
        if (!dateStr) return "";
        const parts = dateStr.split("-");
        return parts.length === 3 ? `${parts[2]}/${parts[1]}` : dateStr;
    }

    function renderBatches() {
        const tbody = document.getElementById("ex-batches-tbody");
        if (batches.length === 0) {
            tbody.innerHTML = `<tr><td colspan="10" class="text-muted" style="text-align:center;padding:20px;">لم يتم حفظ أي دفعة استخراج مال بعد.</td></tr>`;
            return;
        }

        const rate = Number(VeraApp.state.settings?.usdt_exchange_rate || 245);
        // ترتيب زمني تصاعدي لحساب فترة الإعلانات لكل دفعة بدقة: [تاريخ الدفعة السابقة .. تاريخ الدفعة الحالية - 1]
        const sortedAsc = [...batches].sort((a, b) => a.payout_date.localeCompare(b.payout_date));
        const adsMetaById = new Map();

        for (let i = 0; i < sortedAsc.length; i++) {
            const cur = sortedAsc[i];
            const prev = i > 0 ? sortedAsc[i - 1] : null;
            const endStr = addDaysStr(cur.payout_date, -1);
            let startStr = prev ? prev.payout_date : null;

            if (!prev) {
                // أول دفعة محفوظة: نحسب الإعلانات التي سبقتها إن وجدت
                const earlier = adsInsights.filter(r => r.insight_date <= endStr).map(r => r.insight_date).sort();
                startStr = earlier.length > 0 ? earlier[0] : null;
            }

            let spendUsd = 0;
            let daysCnt = 0;
            if (startStr && startStr <= endStr) {
                daysCnt = daysBetweenInclusive(startStr, endStr);
                spendUsd = adsInsights
                    .filter(r => r.insight_date >= startStr && r.insight_date <= endStr)
                    .reduce((s, r) => s + Number(r.spend_usd || 0), 0);
            }
            adsMetaById.set(cur.id, {
                startStr,
                endStr,
                daysCnt,
                spendUsd,
                spendDzd: spendUsd * rate
            });
        }

        tbody.innerHTML = batches.map(b => {
            const profBeforeAds = Number(b.net_profit_dzd);
            const netRec = Number(b.total_net_recouvert_dzd);
            const adMeta = adsMetaById.get(b.id) || { spendUsd: 0, spendDzd: 0, daysCnt: 0, startStr: null, endStr: null };
            const trueProfit = profBeforeAds - adMeta.spendDzd;
            const periodLabel = adMeta.startStr && adMeta.daysCnt > 0
                ? `${fmtShortDate(adMeta.startStr)} → ${fmtShortDate(adMeta.endStr)} (${adMeta.daysCnt} يوم)`
                : "لا توجد فترة";

            return `
                <tr>
                    <td class="mono">${VeraApp.esc(b.payout_date)}</td>
                    <td>
                        <div style="font-weight:700;">${VeraApp.esc(b.delivery_company)}</div>
                        <div class="text-muted" style="font-size:0.75rem;">${VeraApp.esc(b.file_name || "-")}</div>
                    </td>
                    <td class="mono" style="font-weight:700;">${b.total_orders}</td>
                    <td class="mono">${VeraApp.fmtMoney(b.total_gross_dzd)}</td>
                    <td class="mono ${netRec >= 0 ? "text-info" : "text-danger"}" style="font-weight:700;">
                        ${VeraApp.fmtMoney(netRec)}
                        <div class="text-muted" style="font-size:0.72rem;font-weight:400;">توصيل: ${VeraApp.fmtMoney(b.total_delivery_fees_dzd)}</div>
                    </td>
                    <td class="mono text-warning">${VeraApp.fmtMoney(b.total_packaging_dzd)}</td>
                    <td class="mono text-warning">${VeraApp.fmtMoney(b.total_confirmation_dzd)}</td>
                    <td class="mono text-danger" style="font-weight:700;">
                        ${VeraApp.fmtMoney(adMeta.spendDzd)}
                        <div class="text-muted" style="font-size:0.72rem;font-weight:400;">$${adMeta.spendUsd.toFixed(2)} | ${periodLabel}</div>
                    </td>
                    <td class="mono ${trueProfit >= 0 ? "text-success" : "text-danger"}" style="font-weight:800;">
                        ${VeraApp.fmtMoney(trueProfit)}
                        <div class="text-muted" style="font-size:0.72rem;font-weight:400;">قبل الإعلان: ${VeraApp.fmtMoney(profBeforeAds)} | سلعة: ${VeraApp.fmtMoney(b.total_product_cost_dzd)}</div>
                    </td>
                    <td>
                        <button class="btn btn-sm" onclick="VeraExcel.viewBatchItems('${b.id}')">التفاصيل</button>
                        <button class="btn btn-danger btn-sm" onclick="VeraExcel.deleteBatch('${b.id}')">حذف</button>
                    </td>
                </tr>
            `;
        }).join("");
    }

    async function viewBatchItems(batchId) {
        try {
            const items = await VeraDB.select("payout_items", `select=*,products(name,ugs)&batch_id=eq.${batchId}&order=created_at.asc`);
            const html = `
                <div class="table-wrap" style="max-height:420px;overflow-y:auto;">
                    <table>
                        <thead>
                            <tr><th>Tracking</th><th>المنتج</th><th>الكمية</th><th>الصافي</th><th>التكلفة+تغليف+تأكيد</th><th>الفائدة</th></tr>
                        </thead>
                        <tbody>
                            ${(items || []).map(it => {
                                const costs = Number(it.unit_cost_dzd) * Number(it.quantity) + Number(it.packaging_fee_dzd) + Number(it.confirmation_fee_dzd);
                                return `<tr>
                                    <td class="mono">${VeraApp.esc(it.tracking_code)}</td>
                                    <td>${it.products ? VeraApp.esc(it.products.name) : VeraApp.esc(it.raw_products_text || "-")}</td>
                                    <td class="mono">${it.quantity}</td>
                                    <td class="mono">${VeraApp.fmtMoney(it.net_recouvert_dzd)}</td>
                                    <td class="mono">${VeraApp.fmtMoney(costs)}</td>
                                    <td class="mono ${Number(it.item_net_profit_dzd) >= 0 ? "text-success" : "text-danger"}">${VeraApp.fmtMoney(it.item_net_profit_dzd)}</td>
                                </tr>`;
                            }).join("")}
                        </tbody>
                    </table>
                </div>
            `;
            VeraApp.openModal("تفاصيل طلبيات الدفعة", html);
        } catch (err) {
            VeraApp.toast(err.message, "err");
        }
    }

    async function deleteBatch(batchId) {
        if (!confirm("هل تريد حذف هذه الدفعة؟ سيتم عكس تأثيرها على الصندوق والمخزون تلقائياً.")) return;
        try {
            await VeraDB.remove("payout_batches", `id=eq.${batchId}`);
            VeraApp.toast("تم حذف الدفعة وعكس الحسابات", "ok");
            await load();
            await VeraApp.refreshTopbar();
        } catch (err) {
            VeraApp.toast(err.message, "err");
        }
    }

    function bindEvents() {
        const dz = document.getElementById("excel-dropzone");
        const inp = document.getElementById("excel-file-input");

        dz.addEventListener("click", () => inp.click());
        dz.addEventListener("dragover", e => { e.preventDefault(); dz.classList.add("dragover"); });
        dz.addEventListener("dragleave", () => dz.classList.remove("dragover"));
        dz.addEventListener("drop", e => {
            e.preventDefault();
            dz.classList.remove("dragover");
            if (e.dataTransfer.files[0]) handleFile(e.dataTransfer.files[0]);
        });
        inp.addEventListener("change", () => {
            if (inp.files[0]) handleFile(inp.files[0]);
            inp.value = "";
        });

        document.getElementById("btn-apply-pack").addEventListener("click", () => {
            const v = Number(document.getElementById("ex-default-pack").value || 0);
            previewItems.forEach(it => { it.packaging_fee_dzd = v; });
            renderPreview();
        });
        document.getElementById("btn-apply-conf").addEventListener("click", () => {
            const v = Number(document.getElementById("ex-default-conf").value || 0);
            previewItems.forEach(it => { it.confirmation_fee_dzd = v; });
            renderPreview();
        });
        document.getElementById("btn-cancel-excel").addEventListener("click", () => {
            previewItems = [];
            document.getElementById("excel-workbench").style.display = "none";
        });

        document.getElementById("btn-save-excel").addEventListener("click", async () => {
            const payoutDate = document.getElementById("ex-payout-date").value;
            if (!payoutDate) {
                VeraApp.toast("يرجى إدخال تاريخ استخراج المال يدوياً.", "err");
                return;
            }
            if (previewItems.length === 0) return;

            const btn = document.getElementById("btn-save-excel");
            btn.disabled = true;
            btn.textContent = "⏳ جاري الحفظ والاحتساب في قاعدة البيانات...";
            try {
                const payloadItems = previewItems.map(it => ({
                    tracking_code: it.tracking_code,
                    reference: it.reference,
                    customer_name: it.customer_name,
                    phone: it.phone,
                    wilaya: it.wilaya,
                    commune: it.commune,
                    raw_products_text: it.raw_products_text,
                    product_id: it.product_id || null,
                    quantity: it.quantity,
                    gross_amount_dzd: it.gross_amount_dzd,
                    delivery_fee_dzd: it.delivery_fee_dzd,
                    service_fees_dzd: it.service_fees_dzd,
                    net_recouvert_dzd: it.net_recouvert_dzd,
                    unit_cost_dzd: it.unit_cost_dzd,
                    packaging_fee_dzd: it.packaging_fee_dzd,
                    confirmation_fee_dzd: it.confirmation_fee_dzd,
                    delivered_at: it.delivered_at || null,
                    encaisse_at: it.encaisse_at || null
                }));

                const res = await VeraDB.rpc("save_ecotrack_payout_batch", {
                    p_session_token: VeraDB.getSessionToken(),
                    p_delivery_company: document.getElementById("ex-company").value.trim() || "ECOTRACK",
                    p_payout_date: payoutDate,
                    p_file_name: currentFileName,
                    p_added_to_cashbox: document.getElementById("ex-add-cashbox").checked,
                    p_notes: document.getElementById("ex-notes").value.trim() || null,
                    p_items: payloadItems
                });

                VeraApp.toast(`تم حفظ الدفعة بنجاح! الفائدة الصافية: ${VeraApp.fmtMoney(res.net_profit_dzd)}`, "ok");
                previewItems = [];
                document.getElementById("excel-workbench").style.display = "none";
                await load();
                await VeraApp.refreshTopbar();
            } catch (err) {
                VeraApp.toast("خطأ أثناء الحفظ: " + err.message, "err");
            } finally {
                btn.disabled = false;
                btn.textContent = "💾 حفظ في قاعدة البيانات واحتساب الفائدة";
            }
        });
    }

    return {
        load,
        bindEvents,
        onProductSelect,
        updateField,
        removeRow,
        viewBatchItems,
        deleteBatch,
        // تصدير دوال التحليل للاختبار البرمجي
        _testParseCsv: parseCsvRows,
        _testParseEcoTrack: parseEcoTrackMatrix
    };
})();
