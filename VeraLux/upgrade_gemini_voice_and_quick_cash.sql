-- ============================================================================
-- ترقية VeraLux (المرحلتان 1 و 2):
-- 1. ربط شراء USDT تلقائياً بحساب "قضي شوب (حساب $)" كدفعة (بدون خصم مزدوج من الصندوق)
-- 2. جدول "صندوق المراجعة والتأكيد" (pending_inbox) لعمليات الزر السريع (-) ومايك جيميناي
-- 3. دالة تحليل الصوت/النص بالدارجة عبر Gemini API من السيرفر (parse_gemini_voice_to_inbox)
-- 4. دالة تأكيد / تعديل / رفض (تم إعادة المال) أي عملية من صندوق المراجعة
-- ============================================================================

-- 1. تحديث دالة شراء USDT لتربط الدفعة تلقائياً بـ "قضي شوب (حساب $)"
DROP FUNCTION IF EXISTS record_usdt_purchase(UUID, NUMERIC, NUMERIC, DATE, TEXT);

CREATE OR REPLACE FUNCTION record_usdt_purchase(
    p_session_token UUID,
    p_dzd_spent NUMERIC,
    p_usdt_received NUMERIC,
    p_purchase_date DATE DEFAULT NULL,
    p_notes TEXT DEFAULT NULL,
    p_link_kadi_shop BOOLEAN DEFAULT TRUE
)
RETURNS JSONB AS $$
DECLARE
    v_uid UUID;
    v_date DATE := COALESCE(p_purchase_date, (now() AT TIME ZONE 'Africa/Algiers')::DATE);
    v_rate NUMERIC;
    v_kadi_id UUID;
    v_linked BOOLEAN := FALSE;
BEGIN
    v_uid := get_session_user_id(p_session_token);
    IF v_uid IS NULL THEN RAISE EXCEPTION 'جلسة غير صالحة'; END IF;
    IF p_dzd_spent IS NULL OR p_dzd_spent <= 0 OR p_usdt_received IS NULL OR p_usdt_received <= 0 THEN
        RAISE EXCEPTION 'يرجى إدخال المبلغ بالدينار وكمية USDT بشكل صحيح';
    END IF;

    v_rate := ROUND(p_dzd_spent / p_usdt_received, 2);

    -- خصم الدينار من الصندوق مرة واحدة فقط
    INSERT INTO cashbox_transactions (tx_type, amount_dzd, reason, tx_date, created_by)
    VALUES (
        'capital_out', p_dzd_spent,
        'شراء ' || p_usdt_received || ' USDT (سعر: ' || v_rate || ' دج)' || COALESCE(' — ' || NULLIF(trim(p_notes), ''), ''),
        v_date, v_uid
    );

    UPDATE system_settings SET usdt_exchange_rate = v_rate, updated_at = now() WHERE id = 1;
    INSERT INTO usdt_rate_history (rate_dzd, usdt_bought_amount, notes, created_by)
    VALUES (v_rate, p_usdt_received, p_notes, v_uid);

    -- إضافة كمية USDT تلقائياً كدفعة داخل حساب قضي شوب ($) بدون خصم إضافي من الصندوق
    IF COALESCE(p_link_kadi_shop, TRUE) THEN
        SELECT id INTO v_kadi_id
        FROM debts
        WHERE person_name LIKE '%قضي شوب%' AND currency = 'USDT'
        ORDER BY created_at ASC
        LIMIT 1;

        IF v_kadi_id IS NOT NULL THEN
            PERFORM add_debt_ledger_entry(
                p_session_token,
                v_kadi_id,
                'owed_to_me',
                p_usdt_received,
                v_date,
                FALSE,
                'شراء USDT تلقائي (' || p_dzd_spent || ' دج بسعر ' || v_rate || ')' || COALESCE(' — ' || NULLIF(trim(p_notes), ''), '')
            );
            v_linked := TRUE;
        END IF;
    END IF;

    RETURN jsonb_build_object('ok', TRUE, 'calculated_rate', v_rate, 'linked_kadi_shop', v_linked);
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- 2. جدول صندوق المراجعة والتأكيد (Pending Inbox)
CREATE TABLE IF NOT EXISTS pending_inbox (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    source TEXT NOT NULL DEFAULT 'quick_minus' CHECK (source IN ('quick_minus', 'gemini_voice', 'ecotrack_api', 'manual')),
    direction TEXT NOT NULL DEFAULT 'out' CHECK (direction IN ('out', 'in')),
    amount NUMERIC(14, 2) NOT NULL CHECK (amount > 0),
    currency TEXT NOT NULL DEFAULT 'DZD' CHECK (currency IN ('DZD', 'USDT')),
    category TEXT NOT NULL DEFAULT 'unknown' CHECK (category IN (
        'unknown', 'expense', 'personal_debt', 'stock_buy', 'workers', 'packaging', 'transport', 'debt_payment', 'capital_in', 'delivery_payout'
    )),
    person_name TEXT,
    reason TEXT,
    raw_transcript TEXT,
    status TEXT NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'confirmed', 'rejected_returned')),
    tx_date DATE NOT NULL DEFAULT CURRENT_DATE,
    resolved_at TIMESTAMPTZ,
    created_by UUID REFERENCES users(id),
    created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_pending_inbox_status ON pending_inbox(status, created_at DESC);

ALTER TABLE pending_inbox ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "Session access pending_inbox" ON pending_inbox;
CREATE POLICY "Session access pending_inbox" ON pending_inbox
FOR ALL USING (is_valid_session()) WITH CHECK (is_valid_session());

GRANT SELECT, INSERT, UPDATE, DELETE ON pending_inbox TO anon, authenticated;

-- 3. إضافة حركة سريعة إلى صندوق المراجعة (السبب اختياري!)
CREATE OR REPLACE FUNCTION add_pending_inbox_item(
    p_session_token UUID,
    p_source TEXT,
    p_direction TEXT,
    p_amount NUMERIC,
    p_currency TEXT DEFAULT 'DZD',
    p_category TEXT DEFAULT 'unknown',
    p_person_name TEXT DEFAULT NULL,
    p_reason TEXT DEFAULT NULL,
    p_raw_transcript TEXT DEFAULT NULL,
    p_tx_date DATE DEFAULT NULL
)
RETURNS JSONB AS $$
DECLARE
    v_uid UUID;
    v_item pending_inbox%ROWTYPE;
    v_date DATE := COALESCE(p_tx_date, (now() AT TIME ZONE 'Africa/Algiers')::DATE);
BEGIN
    v_uid := get_session_user_id(p_session_token);
    IF v_uid IS NULL THEN RAISE EXCEPTION 'جلسة غير صالحة'; END IF;
    IF p_amount IS NULL OR p_amount <= 0 THEN RAISE EXCEPTION 'المبلغ يجب أن يكون أكبر من الصفر'; END IF;

    INSERT INTO pending_inbox (
        source, direction, amount, currency, category, person_name, reason, raw_transcript, status, tx_date, created_by
    ) VALUES (
        COALESCE(NULLIF(trim(p_source), ''), 'quick_minus'),
        CASE WHEN p_direction = 'in' THEN 'in' ELSE 'out' END,
        p_amount,
        CASE WHEN p_currency = 'USDT' THEN 'USDT' ELSE 'DZD' END,
        COALESCE(NULLIF(trim(p_category), ''), CASE WHEN NULLIF(trim(p_reason), '') IS NULL THEN 'unknown' ELSE 'expense' END),
        NULLIF(trim(p_person_name), ''),
        NULLIF(trim(p_reason), ''),
        NULLIF(trim(p_raw_transcript), ''),
        'pending',
        v_date,
        v_uid
    ) RETURNING * INTO v_item;

    RETURN row_to_json(v_item)::jsonb;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- 4. تحليل نص/صوت بالدارجة الجزائرية عبر Gemini API وحفظه في صندوق المراجعة
CREATE OR REPLACE FUNCTION parse_gemini_voice_to_inbox(
    p_session_token UUID,
    p_transcript TEXT
)
RETURNS JSONB AS $$
DECLARE
    v_uid UUID;
    v_gemini_key TEXT;
    v_model TEXT;
    v_prompt TEXT;
    v_url TEXT;
    v_body TEXT;
    v_res RECORD;
    v_resp_json JSONB;
    v_ai_text TEXT;
    v_parsed JSONB;
    v_amount NUMERIC;
    v_dir TEXT := 'out';
    v_cur TEXT := 'DZD';
    v_cat TEXT := 'expense';
    v_person TEXT := NULL;
    v_reason TEXT := NULL;
    v_item JSONB;
    v_num_match TEXT[];
BEGIN
    v_uid := get_session_user_id(p_session_token);
    IF v_uid IS NULL THEN RAISE EXCEPTION 'جلسة غير صالحة'; END IF;
    IF p_transcript IS NULL OR length(trim(p_transcript)) < 2 THEN
        RAISE EXCEPTION 'النص الصوتي فارغ';
    END IF;

    SELECT secret_value INTO v_gemini_key FROM app_secrets WHERE secret_key = 'gemini_api_key';
    SELECT COALESCE(NULLIF(gemini_model, ''), 'gemini-2.5-flash') INTO v_model FROM system_settings WHERE id = 1;

    IF v_gemini_key IS NOT NULL AND length(trim(v_gemini_key)) > 10 THEN
        BEGIN
            PERFORM http_set_curlopt('CURLOPT_TIMEOUT_MS', '25000');
        EXCEPTION WHEN OTHERS THEN NULL;
        END;

        v_prompt := 'أنت مساعد محاسبة لشركة جزائرية (VeraLux). حلل الجملة التالية (قد تكون بالدارجة الجزائرية) وأرجع JSON فقط بدون أي نص إضافي أو ```:' || E'\n'
            || '{"direction":"out أو in","amount":رقم موجب,"currency":"DZD أو USDT","category":"expense أو personal_debt أو stock_buy أو workers أو packaging أو transport أو debt_payment أو capital_in","person_name":"اسم الشخص إن ذُكر وإلا null","reason":"وصف مختصر بالعربية"}' || E'\n'
            || 'الجملة: ' || trim(p_transcript);

        v_url := 'https://generativelanguage.googleapis.com/v1beta/models/' || v_model || ':generateContent?key=' || trim(v_gemini_key);
        v_body := jsonb_build_object(
            'contents', jsonb_build_array(jsonb_build_object('parts', jsonb_build_array(jsonb_build_object('text', v_prompt)))),
            'generationConfig', jsonb_build_object('temperature', 0.1)
        )::TEXT;

        BEGIN
            SELECT * INTO v_res FROM http_post(v_url, v_body, 'application/json');
            v_resp_json := v_res.content::JSONB;
            v_ai_text := v_resp_json->'candidates'->0->'content'->'parts'->0->>'text';
            v_ai_text := regexp_replace(COALESCE(v_ai_text, ''), '```json|```', '', 'gi');
            v_parsed := trim(v_ai_text)::JSONB;

            v_amount := NULLIF(v_parsed->>'amount', '')::NUMERIC;
            v_dir := COALESCE(NULLIF(v_parsed->>'direction', ''), 'out');
            v_cur := COALESCE(NULLIF(v_parsed->>'currency', ''), 'DZD');
            v_cat := COALESCE(NULLIF(v_parsed->>'category', ''), 'expense');
            v_person := NULLIF(trim(COALESCE(v_parsed->>'person_name', '')), '');
            v_reason := COALESCE(NULLIF(trim(COALESCE(v_parsed->>'reason', '')), ''), trim(p_transcript));
        EXCEPTION WHEN OTHERS THEN
            v_amount := NULL;
        END;
    END IF;

    -- خطة احتياطية ذكية إذا لم يرجع Gemini مبلغاً واضحاً
    IF v_amount IS NULL OR v_amount <= 0 THEN
        v_num_match := regexp_match(replace(p_transcript, ',', ''), '([0-9]+(?:\.[0-9]+)?)');
        IF v_num_match IS NULL THEN
            RETURN jsonb_build_object('ok', FALSE, 'error', 'لم أتمكن من قراءة المبلغ من كلامك — قل أو اكتب المبلغ بالأرقام (مثال: ديت 2000 تغليف)');
        END IF;
        v_amount := v_num_match[1]::NUMERIC;
        v_reason := trim(p_transcript);
        v_cat := 'unknown';
        IF p_transcript ILIKE '%دولار%' OR p_transcript ILIKE '%usdt%' OR p_transcript ILIKE '%$%' THEN
            v_cur := 'USDT';
        END IF;
        IF p_transcript ILIKE '%رجعت%' OR p_transcript ILIKE '%رديت%' OR p_transcript ILIKE '%دخلت%' OR p_transcript ILIKE '%وضعت%' THEN
            v_dir := 'in';
        END IF;
    END IF;

    v_item := add_pending_inbox_item(
        p_session_token, 'gemini_voice', v_dir, v_amount, v_cur, v_cat, v_person, v_reason, trim(p_transcript), NULL
    );

    RETURN jsonb_build_object('ok', TRUE, 'item', v_item);
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- 5. تأكيد أو تعديل أو رفض (تم إعادة المال) أي حركة داخل صندوق المراجعة
CREATE OR REPLACE FUNCTION resolve_pending_inbox_item(
    p_session_token UUID,
    p_item_id UUID,
    p_action TEXT, -- 'confirmed' | 'rejected_returned'
    p_final_amount NUMERIC DEFAULT NULL,
    p_final_category TEXT DEFAULT NULL,
    p_final_reason TEXT DEFAULT NULL,
    p_final_person TEXT DEFAULT NULL
)
RETURNS JSONB AS $$
DECLARE
    v_uid UUID;
    v_item pending_inbox%ROWTYPE;
    v_amt NUMERIC;
    v_cat TEXT;
    v_reason TEXT;
    v_person TEXT;
    v_rate NUMERIC := 245;
    v_dzd_amt NUMERIC;
    v_debt_id UUID;
BEGIN
    v_uid := get_session_user_id(p_session_token);
    IF v_uid IS NULL THEN RAISE EXCEPTION 'جلسة غير صالحة'; END IF;

    SELECT * INTO v_item FROM pending_inbox WHERE id = p_item_id AND status = 'pending';
    IF v_item.id IS NULL THEN RAISE EXCEPTION 'هذا العنصر غير موجود أو تمت معالجته مسبقاً'; END IF;

    IF p_action = 'rejected_returned' THEN
        UPDATE pending_inbox
        SET status = 'rejected_returned',
            reason = COALESCE(NULLIF(trim(p_final_reason), ''), COALESCE(reason, '') || ' [مرفوضة وتم إعادة المال]'),
            resolved_at = now()
        WHERE id = v_item.id
        RETURNING * INTO v_item;
        RETURN jsonb_build_object('ok', TRUE, 'status', 'rejected_returned', 'item', row_to_json(v_item)::jsonb);
    END IF;

    v_amt := COALESCE(p_final_amount, v_item.amount);
    v_cat := COALESCE(NULLIF(trim(p_final_category), ''), v_item.category);
    v_reason := COALESCE(NULLIF(trim(p_final_reason), ''), v_item.reason, 'عملية مؤكدة من صندوق المراجعة');
    v_person := COALESCE(NULLIF(trim(p_final_person), ''), v_item.person_name);

    SELECT COALESCE(usdt_exchange_rate, 245) INTO v_rate FROM system_settings WHERE id = 1;
    v_dzd_amt := CASE WHEN v_item.currency = 'USDT' THEN ROUND(v_amt * v_rate, 2) ELSE v_amt END;

    IF v_cat = 'personal_debt' THEN
        SELECT id INTO v_debt_id FROM debts WHERE person_name = 'هشام انا (سحوبات دج)' AND currency = 'DZD' LIMIT 1;
        IF v_debt_id IS NULL THEN
            SELECT id INTO v_debt_id FROM debts WHERE person_name ILIKE '%هشام%' AND currency = 'DZD' ORDER BY created_at ASC LIMIT 1;
        END IF;
        IF v_debt_id IS NOT NULL THEN
            PERFORM add_debt_ledger_entry(p_session_token, v_debt_id, 'owed_to_me', v_dzd_amt, v_item.tx_date, TRUE, v_reason);
        ELSE
            INSERT INTO cashbox_transactions (tx_type, amount_dzd, reason, tx_date, created_by)
            VALUES ('debt_out', v_dzd_amt, 'سحب شخصي: ' || v_reason, v_item.tx_date, v_uid);
        END IF;
    ELSIF v_cat = 'debt_payment' AND v_person IS NOT NULL THEN
        PERFORM add_or_merge_debt(
            p_session_token, v_person,
            CASE WHEN v_item.direction = 'in' THEN 'owed_by_me' ELSE 'owed_to_me' END,
            v_item.currency, v_amt, 1, NULL, NULL, v_reason, TRUE
        );
    ELSIF v_cat = 'workers' THEN
        INSERT INTO cashbox_transactions (tx_type, amount_dzd, reason, tx_date, created_by)
        VALUES ('expense_daily', v_dzd_amt, 'عمال التأكيد: ' || v_reason, v_item.tx_date, v_uid);
    ELSIF v_cat = 'packaging' THEN
        INSERT INTO cashbox_transactions (tx_type, amount_dzd, reason, tx_date, created_by)
        VALUES ('expense_daily', v_dzd_amt, '[تغليف] ' || v_reason, v_item.tx_date, v_uid);
    ELSIF v_cat = 'transport' THEN
        INSERT INTO cashbox_transactions (tx_type, amount_dzd, reason, tx_date, created_by)
        VALUES ('expense_daily', v_dzd_amt, '[نقل وبنزين] ' || v_reason, v_item.tx_date, v_uid);
    ELSIF v_cat = 'stock_buy' THEN
        INSERT INTO cashbox_transactions (tx_type, amount_dzd, reason, tx_date, created_by)
        VALUES ('capital_out', v_dzd_amt, 'شراء سلعة: ' || v_reason, v_item.tx_date, v_uid);
    ELSIF v_item.direction = 'in' OR v_cat = 'capital_in' THEN
        INSERT INTO cashbox_transactions (tx_type, amount_dzd, reason, tx_date, created_by)
        VALUES ('capital_in', v_dzd_amt, v_reason, v_item.tx_date, v_uid);
    ELSE
        INSERT INTO cashbox_transactions (tx_type, amount_dzd, reason, tx_date, created_by)
        VALUES ('expense_daily', v_dzd_amt, v_reason, v_item.tx_date, v_uid);
    END IF;

    UPDATE pending_inbox
    SET status = 'confirmed',
        amount = v_amt,
        category = v_cat,
        reason = v_reason,
        person_name = v_person,
        resolved_at = now()
    WHERE id = v_item.id
    RETURNING * INTO v_item;

    RETURN jsonb_build_object('ok', TRUE, 'status', 'confirmed', 'item', row_to_json(v_item)::jsonb);
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

ALTER FUNCTION parse_gemini_voice_to_inbox(UUID, TEXT) SET statement_timeout = '40s';
GRANT EXECUTE ON FUNCTION record_usdt_purchase(UUID, NUMERIC, NUMERIC, DATE, TEXT, BOOLEAN) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION add_pending_inbox_item(UUID, TEXT, TEXT, NUMERIC, TEXT, TEXT, TEXT, TEXT, TEXT, DATE) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION parse_gemini_voice_to_inbox(UUID, TEXT) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION resolve_pending_inbox_item(UUID, UUID, TEXT, NUMERIC, TEXT, TEXT, TEXT) TO anon, authenticated;
