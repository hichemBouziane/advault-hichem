-- ============================================================================
-- تفعيل الجمع والمقاصة التلقائية للديون المفتوحة لنفس الشخص ونفس العملة
-- + دمج صفَّي قضي شوب (32.32$ و 24.00$) داخل حسابه المفتوح (105.02$ -> 48.70$)
-- ============================================================================

CREATE OR REPLACE FUNCTION add_or_merge_debt(
    p_session_token UUID,
    p_person_name TEXT,
    p_direction TEXT,
    p_currency TEXT,
    p_amount NUMERIC,
    p_priority INTEGER DEFAULT 1,
    p_phone TEXT DEFAULT NULL,
    p_due_date DATE DEFAULT NULL,
    p_notes TEXT DEFAULT NULL
)
RETURNS JSONB AS $$
DECLARE
    v_uid UUID;
    v_existing debts%ROWTYPE;
    v_excess NUMERIC;
    v_note_line TEXT;
    v_today DATE := (now() AT TIME ZONE 'Africa/Algiers')::DATE;
BEGIN
    v_uid := get_session_user_id(p_session_token);
    IF v_uid IS NULL THEN
        RAISE EXCEPTION 'جلسة غير صالحة';
    END IF;
    IF p_amount IS NULL OR p_amount <= 0 THEN
        RAISE EXCEPTION 'المبلغ يجب أن يكون أكبر من الصفر';
    END IF;

    v_note_line := COALESCE(NULLIF(trim(p_notes), ''), 'إضافة رصيد (' || v_today::TEXT || ')');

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

        RETURN jsonb_build_object('action', 'created', 'debt_id', v_existing.id, 'remaining', v_existing.remaining_amount_dzd);
    END IF;

    IF v_existing.direction = p_direction THEN
        UPDATE debts
        SET total_amount_dzd = total_amount_dzd + p_amount,
            phone = COALESCE(NULLIF(trim(p_phone), ''), phone),
            due_date = COALESCE(p_due_date, due_date),
            notes = CASE
                WHEN notes IS NULL OR notes = '' THEN v_note_line || ' (+' || p_amount || ')'
                ELSE notes || ' | ' || v_note_line || ' (+' || p_amount || ')'
            END
        WHERE id = v_existing.id
        RETURNING * INTO v_existing;

        RETURN jsonb_build_object('action', 'merged_same', 'debt_id', v_existing.id, 'remaining', v_existing.remaining_amount_dzd);
    END IF;

    IF p_amount <= v_existing.remaining_amount_dzd THEN
        INSERT INTO debt_payments (debt_id, amount_dzd, payment_date, affect_cashbox, notes, created_by)
        VALUES (v_existing.id, p_amount, v_today, FALSE, 'مقاصة تلقائية: ' || v_note_line, v_uid);

        SELECT * INTO v_existing FROM debts WHERE id = v_existing.id;
        RETURN jsonb_build_object('action', 'netted', 'debt_id', v_existing.id, 'remaining', v_existing.remaining_amount_dzd);
    ELSE
        v_excess := p_amount - v_existing.remaining_amount_dzd;
        INSERT INTO debt_payments (debt_id, amount_dzd, payment_date, affect_cashbox, notes, created_by)
        VALUES (v_existing.id, v_existing.remaining_amount_dzd, v_today, FALSE, 'تصفية ومقاصة: ' || v_note_line, v_uid);

        INSERT INTO debts (
            person_name, direction, currency, total_amount_dzd, priority_order, phone, due_date, notes, created_by
        ) VALUES (
            trim(p_person_name), p_direction, p_currency, v_excess, COALESCE(p_priority, 1), p_phone, p_due_date,
            'فائض بعد المقاصة: ' || v_note_line, v_uid
        ) RETURNING * INTO v_existing;

        RETURN jsonb_build_object('action', 'flipped', 'debt_id', v_existing.id, 'remaining', v_existing.remaining_amount_dzd);
    END IF;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

GRANT EXECUTE ON FUNCTION add_or_merge_debt(UUID, TEXT, TEXT, TEXT, NUMERIC, INTEGER, TEXT, DATE, TEXT) TO anon, authenticated;

-- دمج السجلين الإضافيين الحاليين لـ "قضي شوب (حساب $)" (32.32$ و 24.00$) في حسابه المفتوح ليصبح المتبقي 48.70$
DO $$
DECLARE
    v_main_id UUID;
    v_row RECORD;
BEGIN
    SELECT id INTO v_main_id
    FROM debts
    WHERE person_name = 'قضي شوب (حساب $)' AND currency = 'USDT' AND direction = 'owed_to_me' AND status <> 'paid'
    LIMIT 1;

    IF v_main_id IS NOT NULL THEN
        FOR v_row IN
            SELECT id, total_amount_dzd, notes
            FROM debts
            WHERE person_name = 'قضي شوب (حساب $)' AND currency = 'USDT' AND direction = 'owed_by_me' AND status <> 'paid'
        LOOP
            INSERT INTO debt_payments (debt_id, amount_dzd, payment_date, affect_cashbox, notes)
            VALUES (v_main_id, v_row.total_amount_dzd, CURRENT_DATE, FALSE, 'مقاصة تلقائية: ' || COALESCE(v_row.notes, ''));
            DELETE FROM debts WHERE id = v_row.id;
        END LOOP;
    END IF;
END $$;
