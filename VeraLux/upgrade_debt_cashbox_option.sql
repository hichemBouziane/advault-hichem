-- ============================================================================
-- إضافة خيار احتساب الديون في الصندوق (p_affect_cashbox) داخل دالة add_or_merge_debt
-- + إضافة حركة +30 دج (هشام انا - versement بتاريخ 2026-12-20) إلى الصندوق
-- ============================================================================

DROP FUNCTION IF EXISTS add_or_merge_debt(UUID, TEXT, TEXT, TEXT, NUMERIC, INTEGER, TEXT, DATE, TEXT);

CREATE OR REPLACE FUNCTION add_or_merge_debt(
    p_session_token UUID,
    p_person_name TEXT,
    p_direction TEXT,
    p_currency TEXT,
    p_amount NUMERIC,
    p_priority INTEGER DEFAULT 1,
    p_phone TEXT DEFAULT NULL,
    p_due_date DATE DEFAULT NULL,
    p_notes TEXT DEFAULT NULL,
    p_affect_cashbox BOOLEAN DEFAULT TRUE
)
RETURNS JSONB AS $$
DECLARE
    v_uid UUID;
    v_existing debts%ROWTYPE;
    v_excess NUMERIC;
    v_note_line TEXT;
    v_today DATE := (now() AT TIME ZONE 'Africa/Algiers')::DATE;
    v_rate NUMERIC := 245;
    v_dzd_amount NUMERIC;
    v_tx_type TEXT;
    v_ref_id UUID;
BEGIN
    v_uid := get_session_user_id(p_session_token);
    IF v_uid IS NULL THEN RAISE EXCEPTION 'جلسة غير صالحة'; END IF;
    IF p_amount IS NULL OR p_amount <= 0 THEN RAISE EXCEPTION 'المبلغ يجب أن يكون أكبر من الصفر'; END IF;

    v_note_line := COALESCE(NULLIF(trim(p_notes), ''), 'إضافة رصيد (' || v_today::TEXT || ')');

    SELECT COALESCE(usdt_exchange_rate, 245) INTO v_rate FROM system_settings WHERE id = 1;
    v_dzd_amount := CASE WHEN p_currency = 'USDT' THEN ROUND(p_amount * v_rate, 2) ELSE p_amount END;
    v_tx_type := CASE WHEN p_direction = 'owed_by_me' THEN 'debt_in' ELSE 'debt_out' END;

    SELECT * INTO v_existing
    FROM debts
    WHERE lower(trim(person_name)) = lower(trim(p_person_name))
      AND currency = p_currency
      AND status <> 'paid'
    ORDER BY created_at ASC
    LIMIT 1;

    IF v_existing.id IS NULL THEN
        INSERT INTO debts (
            person_name, direction, currency, total_amount_dzd, priority_order, phone, due_date, notes, created_by
        ) VALUES (
            trim(p_person_name), p_direction, p_currency, p_amount, COALESCE(p_priority, 1), p_phone, p_due_date, p_notes, v_uid
        ) RETURNING * INTO v_existing;

        v_ref_id := v_existing.id;
        IF COALESCE(p_affect_cashbox, FALSE) THEN
            INSERT INTO cashbox_transactions (tx_type, amount_dzd, reason, reference_id, tx_date, created_by)
            VALUES (v_tx_type, v_dzd_amount, trim(p_person_name) || ' — ' || v_note_line || ' (' || p_amount || ' ' || p_currency || ')', v_ref_id, v_today, v_uid);
        END IF;

        RETURN jsonb_build_object('action', 'created', 'debt_id', v_existing.id, 'remaining', v_existing.remaining_amount_dzd);
    END IF;

    IF v_existing.direction = p_direction THEN
        UPDATE debts
        SET total_amount_dzd = total_amount_dzd + p_amount,
            phone = COALESCE(NULLIF(trim(p_phone), ''), phone),
            due_date = COALESCE(p_due_date, due_date),
            notes = CASE WHEN notes IS NULL OR notes = '' THEN v_note_line || ' (+' || p_amount || ')' ELSE notes || ' | ' || v_note_line || ' (+' || p_amount || ')' END
        WHERE id = v_existing.id
        RETURNING * INTO v_existing;

        INSERT INTO debt_payments (debt_id, amount_dzd, payment_date, affect_cashbox, notes, entry_type, created_by)
        VALUES (v_existing.id, p_amount, v_today, COALESCE(p_affect_cashbox, FALSE), v_note_line, 'addition', v_uid)
        RETURNING id INTO v_ref_id;

        -- ملاحظة: زناد debt_payments يتكفل بإدخال حركة الصندوق عند affect_cashbox = TRUE
        RETURN jsonb_build_object('action', 'merged_same', 'debt_id', v_existing.id, 'remaining', v_existing.remaining_amount_dzd);
    END IF;

    IF p_amount <= v_existing.remaining_amount_dzd THEN
        INSERT INTO debt_payments (debt_id, amount_dzd, payment_date, affect_cashbox, notes, entry_type, created_by)
        VALUES (v_existing.id, p_amount, v_today, COALESCE(p_affect_cashbox, FALSE), 'مقاصة تلقائية: ' || v_note_line, 'payment', v_uid);

        SELECT * INTO v_existing FROM debts WHERE id = v_existing.id;
        RETURN jsonb_build_object('action', 'netted', 'debt_id', v_existing.id, 'remaining', v_existing.remaining_amount_dzd);
    ELSE
        v_excess := p_amount - v_existing.remaining_amount_dzd;
        INSERT INTO debt_payments (debt_id, amount_dzd, payment_date, affect_cashbox, notes, entry_type, created_by)
        VALUES (v_existing.id, v_existing.remaining_amount_dzd, v_today, FALSE, 'تصفية ومقاصة: ' || v_note_line, 'payment', v_uid);

        INSERT INTO debts (
            person_name, direction, currency, total_amount_dzd, priority_order, phone, due_date, notes, created_by
        ) VALUES (
            trim(p_person_name), p_direction, p_currency, v_excess, COALESCE(p_priority, 1), p_phone, p_due_date,
            'فائض بعد المقاصة: ' || v_note_line, v_uid
        ) RETURNING * INTO v_existing;

        IF COALESCE(p_affect_cashbox, FALSE) THEN
            INSERT INTO cashbox_transactions (tx_type, amount_dzd, reason, reference_id, tx_date, created_by)
            VALUES (v_tx_type, v_dzd_amount, trim(p_person_name) || ' — ' || v_note_line || ' (' || p_amount || ' ' || p_currency || ')', v_existing.id, v_today, v_uid);
        END IF;

        RETURN jsonb_build_object('action', 'flipped', 'debt_id', v_existing.id, 'remaining', v_existing.remaining_amount_dzd);
    END IF;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

GRANT EXECUTE ON FUNCTION add_or_merge_debt(UUID, TEXT, TEXT, TEXT, NUMERIC, INTEGER, TEXT, DATE, TEXT, BOOLEAN) TO anon, authenticated;

-- إضافة الـ 30 دج (هشام انا - versement بتاريخ 2026-12-20) إلى الصندوق إن لم تكن مضافة
DO $$
DECLARE
    v_dp RECORD;
BEGIN
    SELECT dp.id, dp.amount_dzd, dp.payment_date, dp.notes, d.person_name
    INTO v_dp
    FROM debt_payments dp
    JOIN debts d ON d.id = dp.debt_id
    WHERE d.person_name ILIKE '%هشام%'
      AND dp.amount_dzd = 30
      AND dp.payment_date = '2026-12-20'
      AND dp.affect_cashbox = FALSE
    ORDER BY dp.created_at DESC
    LIMIT 1;

    IF v_dp.id IS NOT NULL THEN
        UPDATE debt_payments SET affect_cashbox = TRUE WHERE id = v_dp.id;
        INSERT INTO cashbox_transactions (tx_type, amount_dzd, reason, reference_id, tx_date)
        VALUES ('debt_in', 30, v_dp.person_name || ' — ' || COALESCE(v_dp.notes, 'versement'), v_dp.id, v_dp.payment_date);
    END IF;
END $$;
