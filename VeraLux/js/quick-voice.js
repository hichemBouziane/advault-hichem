window.VeraQuick = (() => {
    let inboxItems = [];
    let isListening = false;
    let recognition = null;

    const catLabels = {
        unknown: "⚠️ بدون سبب",
        expense: "🧾 مصروف",
        personal_debt: "👤 دين شخصي (عليّ)",
        stock_buy: "📦 شراء سلعة",
        workers: "🎧 عمال التأكيد",
        packaging: "📦 تغليف",
        transport: "🚗 بنزين/نقل",
        debt_payment: "🤝 دين/دفعة",
        capital_in: "➕ إيداع بالصندوق",
        delivery_payout: "🚚 دفعة توصيل"
    };

    async function refreshInbox() {
        try {
            const rows = await VeraDB.select("pending_inbox", "select=*&status=eq.pending&order=created_at.desc");
            inboxItems = rows || [];
        } catch {
            inboxItems = [];
        }
        renderBanner();
    }

    function renderBanner() {
        const banner = document.getElementById("global-pending-inbox-banner");
        if (!banner) return;
        if (inboxItems.length === 0) {
            banner.style.display = "none";
            banner.innerHTML = "";
            return;
        }

        banner.style.display = "block";
        banner.innerHTML = inboxItems.map(it => {
            const srcBadge = it.source === "gemini_voice"
                ? `<span class="badge badge-info">✦ من مايك جيميناي</span>`
                : `<span class="badge badge-danger">− أخذ سريع</span>`;
            const isUnknown = it.category === "unknown" || !it.reason;
            const amtLabel = it.currency === "USDT"
                ? `$${Number(it.amount).toFixed(2)} USDT`
                : VeraApp.fmtMoney(it.amount);
            const dirLabel = it.direction === "in" ? "إيداع" : "أخذ من الصندوق";

            return `
                <div class="alert-banner ${isUnknown ? "danger" : "warning"}" style="flex-wrap:wrap;align-items:center;">
                    <div style="flex:1;min-width:220px;">
                        ${srcBadge}
                        <strong style="margin-right:6px;">${dirLabel}: ${amtLabel}</strong>
                        <span class="text-muted" style="font-size:0.78rem;"> (${VeraApp.esc(it.tx_date)})</span>
                        <div style="font-size:0.86rem;margin-top:4px;">
                            ${isUnknown
                                ? `<strong>⚠️ أخذت هذا المال دون ذكر السبب!</strong> يرجى التوضيح ليُحتسب في السجل:`
                                : `${catLabels[it.category] || it.category}: <strong>${VeraApp.esc(it.reason)}</strong>${it.person_name ? " (" + VeraApp.esc(it.person_name) + ")" : ""}`}
                        </div>
                    </div>
                    <div style="display:flex;gap:6px;flex-wrap:wrap;">
                        ${!isUnknown
                            ? `<button class="btn btn-success btn-sm" onclick="VeraQuick.quickConfirm('${it.id}')">✅ تأكيد واحتساب</button>`
                            : ""}
                        <button class="btn btn-gold btn-sm" onclick="VeraQuick.openResolveModal('${it.id}')">✏️ ${isUnknown ? "توضيح السبب وتأكيد" : "تعديل وتأكيد"}</button>
                        <button class="btn btn-danger btn-sm" onclick="VeraQuick.rejectItem('${it.id}')">↩️ مرفوضة (أعدت المال)</button>
                    </div>
                </div>
            `;
        }).join("");
    }

    function openQuickMinusModal() {
        const html = `
            <form id="vlx-quick-minus-form">
                <div class="form-grid" style="grid-template-columns:1fr 1fr;gap:10px;margin-bottom:12px;">
                    <button type="button" class="btn btn-danger" id="qm-dir-out" style="padding:12px;font-size:0.98rem;">➖ أخذت مال</button>
                    <button type="button" class="btn" id="qm-dir-in" style="padding:12px;font-size:0.98rem;">➕ وضعت مال</button>
                </div>
                <input type="hidden" id="qm-dir" value="out" />
                <div class="form-group">
                    <label>المبلغ (دج) *</label>
                    <input type="number" id="qm-amount" min="1" step="1" inputmode="numeric" required placeholder="مثال: 2000" style="font-size:1.35rem;font-weight:800;text-align:center;" />
                </div>
                <div class="form-group">
                    <label>السبب (اختياري — يمكنك تركه فارغاً والخروج بسرعة)</label>
                    <input type="text" id="qm-reason" placeholder="اتركه فارغاً ليذكرك النظام لاحقاً..." />
                </div>
                <div style="display:flex;gap:6px;flex-wrap:wrap;margin-bottom:14px;">
                    <button type="button" class="vlx-chip-btn" onclick="VeraQuick.fillQuickReason('أكل/شخصي', 'personal_debt')">أكل/شخصي</button>
                    <button type="button" class="vlx-chip-btn" onclick="VeraQuick.fillQuickReason('بنزين/نقل', 'transport')">بنزين/نقل</button>
                    <button type="button" class="vlx-chip-btn" onclick="VeraQuick.fillQuickReason('تغليف', 'packaging')">تغليف</button>
                    <button type="button" class="vlx-chip-btn" onclick="VeraQuick.fillQuickReason('عمال التأكيد', 'workers')">عمال تأكيد</button>
                    <button type="button" class="vlx-chip-btn" onclick="VeraQuick.fillQuickReason('شراء سلعة', 'stock_buy')">شراء سلعة</button>
                </div>
                <input type="hidden" id="qm-cat" value="unknown" />
                <button type="submit" class="btn btn-gold" style="width:100%;padding:12px;font-size:1rem;">💾 حفظ سريع (تذكيري عند العودة)</button>
            </form>
        `;
        VeraApp.openModal("− سحب / إيداع سريع (10 ثوانٍ)", html);
        setTimeout(() => document.getElementById("qm-amount")?.focus(), 120);

        const btnOut = document.getElementById("qm-dir-out");
        const btnIn = document.getElementById("qm-dir-in");
        const dirInp = document.getElementById("qm-dir");
        btnOut.onclick = () => {
            dirInp.value = "out";
            btnOut.className = "btn btn-danger";
            btnIn.className = "btn";
        };
        btnIn.onclick = () => {
            dirInp.value = "in";
            btnIn.className = "btn btn-success";
            btnOut.className = "btn";
        };

        document.getElementById("vlx-quick-minus-form").addEventListener("submit", async (e) => {
            e.preventDefault();
            const amount = Number(document.getElementById("qm-amount").value || 0);
            const reason = document.getElementById("qm-reason").value.trim() || null;
            const cat = reason ? (document.getElementById("qm-cat").value || "expense") : "unknown";
            const dir = dirInp.value;

            try {
                await VeraDB.rpc("add_pending_inbox_item", {
                    p_session_token: VeraDB.getSessionToken(),
                    p_source: "quick_minus",
                    p_direction: dir,
                    p_amount: amount,
                    p_currency: "DZD",
                    p_category: dir === "in" && !reason ? "capital_in" : cat,
                    p_person_name: null,
                    p_reason: reason,
                    p_raw_transcript: reason,
                    p_tx_date: null
                });
                VeraApp.closeModal("generic-modal");
                VeraApp.toast("تم الحفظ السريع — سيذكرك النظام بتأكيده عند عودتك!", "ok");
                await refreshInbox();
            } catch (err) {
                VeraApp.toast(err.message, "err");
            }
        });
    }

    function fillQuickReason(text, cat) {
        const r = document.getElementById("qm-reason");
        const c = document.getElementById("qm-cat");
        if (r) r.value = text;
        if (c) c.value = cat;
    }

    function openGeminiVoiceModal() {
        const SpeechRec = window.SpeechRecognition || window.webkitSpeechRecognition;
        const html = `
            <div style="text-align:center;">
                <p class="text-soft" style="margin-top:0;font-size:0.9rem;">
                    تحدث بالدارجة أو العربية (مثال: <em>"ديت 2000 من الصندوق تغليف"</em> أو <em>"رجعت لقضي شوب 30 دولار"</em>)
                </p>
                <button type="button" class="vlx-fab vlx-fab-gemini" id="gv-mic-btn" style="margin:12px auto;width:78px;height:78px;">
                    <svg viewBox="0 0 24 24" width="34" height="34" fill="currentColor">
                        <path d="M12 2C12.3 7.5 16.5 11.7 22 12C16.5 12.3 12.3 16.5 12 22C11.7 16.5 7.5 12.3 2 12C7.5 11.7 11.7 7.5 12 2Z"/>
                    </svg>
                </button>
                <div id="gv-status" class="text-gold" style="font-size:0.88rem;min-height:22px;margin-bottom:10px;">
                    ${SpeechRec ? "اضغط على شعار جيميناي وتحدث الآن..." : "المتصفح لا يدعم المايك مباشرة — اكتب الجملة بالأسفل:"}
                </div>
                <textarea id="gv-transcript" rows="2" placeholder="سيظهر كلامك هنا (أو اكتبه مباشرة)..." style="margin-bottom:12px;"></textarea>
                <div style="display:flex;gap:8px;justify-content:center;">
                    <button type="button" class="btn" onclick="VeraApp.closeModal('generic-modal')">إلغاء</button>
                    <button type="button" class="btn btn-gold" id="gv-send-btn">✦ إرسال لجيميناي وتحويله للمراجعة</button>
                </div>
            </div>
        `;
        VeraApp.openModal("✦ مايك جيميناي الذكي", html);

        const micBtn = document.getElementById("gv-mic-btn");
        const statusEl = document.getElementById("gv-status");
        const txtEl = document.getElementById("gv-transcript");
        const sendBtn = document.getElementById("gv-send-btn");

        function startListening() {
            if (!SpeechRec) return;
            try {
                recognition = new SpeechRec();
                recognition.lang = "ar-DZ";
                recognition.interimResults = true;
                recognition.maxAlternatives = 1;

                recognition.onstart = () => {
                    isListening = true;
                    micBtn.classList.add("listening");
                    statusEl.textContent = "🎙️ أستمع إليك الآن... تكلم بوضوح";
                };
                recognition.onresult = (event) => {
                    let finalTxt = "";
                    for (let i = 0; i < event.results.length; i++) {
                        finalTxt += event.results[i][0].transcript;
                    }
                    txtEl.value = finalTxt;
                };
                recognition.onerror = (event) => {
                    statusEl.textContent = "تنبيه المايك: " + (event.error || "حاول مجدداً أو اكتب النص");
                };
                recognition.onend = () => {
                    isListening = false;
                    micBtn.classList.remove("listening");
                    statusEl.textContent = txtEl.value.trim() ? "✅ تم التقاط كلامك — اضغط إرسال لجيميناي" : "اضغط على المايك للتحدث مرة أخرى";
                };
                recognition.start();
            } catch {
                statusEl.textContent = "تعذر تشغيل المايك — اكتب الجملة بالأسفل.";
            }
        }

        micBtn.addEventListener("click", () => {
            if (isListening && recognition) {
                recognition.stop();
            } else {
                startListening();
            }
        });

        sendBtn.addEventListener("click", async () => {
            const text = txtEl.value.trim();
            if (!text) { VeraApp.toast("تحدث أو اكتب الجملة أولاً.", "err"); return; }
            sendBtn.disabled = true;
            sendBtn.textContent = "⏳ جيميناي يحلل كلامك...";
            try {
                const res = await VeraDB.rpc("parse_gemini_voice_to_inbox", {
                    p_session_token: VeraDB.getSessionToken(),
                    p_transcript: text
                }, 40000);
                if (res && res.ok) {
                    VeraApp.closeModal("generic-modal");
                    VeraApp.toast("تم فهم العملية وحفظها في صندوق المراجعة لتأكيدها!", "ok");
                    await refreshInbox();
                } else {
                    VeraApp.toast(res?.error || "تعذر تحليل النص", "err");
                }
            } catch (err) {
                VeraApp.toast(err.message, "err");
            } finally {
                sendBtn.disabled = false;
                sendBtn.textContent = "✦ إرسال لجيميناي وتحويله للمراجعة";
            }
        });

        // تشغيل المايك تلقائياً بمجرد الضغط على الدائرة العائمة
        if (SpeechRec) startListening();
    }

    async function quickConfirm(itemId) {
        try {
            await VeraDB.rpc("resolve_pending_inbox_item", {
                p_session_token: VeraDB.getSessionToken(),
                p_item_id: itemId,
                p_action: "confirmed"
            });
            VeraApp.toast("✅ تم تأكيد العملية واحتسابها في النظام", "ok");
            await refreshInbox();
            await VeraApp.refreshTopbar();
            if (VeraApp.state.currentView === "dashboard" || VeraApp.state.currentView === "ledger" || VeraApp.state.currentView === "finance") {
                await VeraApp.switchView(VeraApp.state.currentView);
            }
        } catch (err) {
            VeraApp.toast(err.message, "err");
        }
    }

    async function rejectItem(itemId) {
        if (!confirm("هل تريد رفض هذه العملية وتأكيد إعادة المال (لن يُحتسب أي شيء في الصندوق أو الديون)؟")) return;
        try {
            await VeraDB.rpc("resolve_pending_inbox_item", {
                p_session_token: VeraDB.getSessionToken(),
                p_item_id: itemId,
                p_action: "rejected_returned"
            });
            VeraApp.toast("↩️ تم رفض العملية وتسجيل إعادة المال", "ok");
            await refreshInbox();
        } catch (err) {
            VeraApp.toast(err.message, "err");
        }
    }

    function openResolveModal(itemId) {
        const it = inboxItems.find(x => x.id === itemId);
        if (!it) return;
        const html = `
            <form id="pi-resolve-form">
                <div class="form-grid">
                    <div class="form-group">
                        <label>المبلغ (${VeraApp.esc(it.currency)}) *</label>
                        <input type="number" id="pi-amt" min="0.01" step="0.01" value="${it.amount}" required />
                    </div>
                    <div class="form-group">
                        <label>التصنيف *</label>
                        <select id="pi-cat">
                            <option value="personal_debt" ${it.category === "personal_debt" ? "selected" : ""}>👤 أكل / شخصي (دين عليّ)</option>
                            <option value="packaging" ${it.category === "packaging" ? "selected" : ""}>📦 تغليف</option>
                            <option value="transport" ${it.category === "transport" ? "selected" : ""}>🚗 بنزين / نقل</option>
                            <option value="workers" ${it.category === "workers" ? "selected" : ""}>🎧 عمال التأكيد</option>
                            <option value="stock_buy" ${it.category === "stock_buy" ? "selected" : ""}>🛒 شراء سلعة</option>
                            <option value="debt_payment" ${it.category === "debt_payment" ? "selected" : ""}>🤝 دين / دفعة لشخص</option>
                            <option value="expense" ${it.category === "expense" ? "selected" : ""}>🧾 مصروف شركة</option>
                            <option value="capital_in" ${it.category === "capital_in" ? "selected" : ""}>➕ إيداع بالصندوق</option>
                        </select>
                    </div>
                </div>
                <div class="form-group">
                    <label>السبب / التوضيح *</label>
                    <input type="text" id="pi-reason" value="${VeraApp.esc(it.reason || "")}" required placeholder="اكتب السبب بوضوح..." />
                </div>
                <div class="form-group">
                    <label>اسم الشخص (إن كان ديناً)</label>
                    <input type="text" id="pi-person" value="${VeraApp.esc(it.person_name || "")}" placeholder="مثال: قضي شوب / هشام انا..." />
                </div>
                <div style="display:flex;justify-content:space-between;gap:8px;margin-top:12px;flex-wrap:wrap;">
                    <button type="button" class="btn btn-danger" onclick="VeraApp.closeModal('generic-modal');VeraQuick.rejectItem('${it.id}')">↩️ مرفوضة (أعدت المال)</button>
                    <button type="submit" class="btn btn-gold">✅ تأكيد واحتساب الآن</button>
                </div>
            </form>
        `;
        VeraApp.openModal("✏️ توضيح وتأكيد العملية", html);
        document.getElementById("pi-resolve-form").addEventListener("submit", async (e) => {
            e.preventDefault();
            try {
                await VeraDB.rpc("resolve_pending_inbox_item", {
                    p_session_token: VeraDB.getSessionToken(),
                    p_item_id: it.id,
                    p_action: "confirmed",
                    p_final_amount: Number(document.getElementById("pi-amt").value),
                    p_final_category: document.getElementById("pi-cat").value,
                    p_final_reason: document.getElementById("pi-reason").value.trim(),
                    p_final_person: document.getElementById("pi-person").value.trim() || null
                });
                VeraApp.closeModal("generic-modal");
                VeraApp.toast("✅ تم توضيح السبب واحتساب العملية في السجل", "ok");
                await refreshInbox();
                await VeraApp.refreshTopbar();
                if (VeraApp.state.currentView === "dashboard" || VeraApp.state.currentView === "ledger" || VeraApp.state.currentView === "finance") {
                    await VeraApp.switchView(VeraApp.state.currentView);
                }
            } catch (err) {
                VeraApp.toast(err.message, "err");
            }
        });
    }

    function bindEvents() {
        document.getElementById("fab-gemini-voice")?.addEventListener("click", openGeminiVoiceModal);
        document.getElementById("fab-quick-minus")?.addEventListener("click", openQuickMinusModal);
    }

    return {
        bindEvents,
        refreshInbox,
        openQuickMinusModal,
        openGeminiVoiceModal,
        fillQuickReason,
        quickConfirm,
        rejectItem,
        openResolveModal
    };
})();
