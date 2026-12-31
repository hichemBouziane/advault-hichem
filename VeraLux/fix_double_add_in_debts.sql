-- ============================================================================
-- إصلاح خطأ الإضافة المزدوجة في دالة add_or_merge_debt (مثل +400 مرتين في kddishop ombalage)
-- السبب: كانت الدالة تضيف المبلغ إلى debts.total_amount_dzd ثم تُدرج في debt_payments
-- فيقوم الزناد trg_fn_debt_payments بإضافة نفس المبلغ مرة ثانية!
-- ============================================================================

-- 1. تعبئة أي entry_direction فارغ في debt_payments
UPDATE debt_payments dp
SET entry_direction = CASE
    WHEN dp.entry_type = 'addition' THEN d.direction
    ELSE CASE WHEN d.direction = 'owed_by_me' THEN 'owed_to_me' ELSE 'owed_by_me' END
END
FROM debts d
WHERE dp.debt_id = d.id
  AND dp.entry_direction IS NULL;

-- 2. تحديث add_or_merge_debt لمنع الإضافة المزدوجة نهائياً وإضافة entry_direction الصحيح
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
    v_note_line TEXT;
    v_today DATE := (now() AT TIME ZONE 'Africa/Algiers')::DATE;
    v_rate NUMERIC := 245;
    v_dzd_amount NUMERIC;
    v_tx_type TEXT;
    v_pay_id UUID;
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

    -- أ. إذا لم يكن هناك حساب مفتوح: ننشئ حساباً جديداً ونُسجّل الحركة كأول صف في debt_payments أيضاً
    IF v_existing.id IS NULL THEN
        PERFORM set_config('veralux.manual_ledger_op', '1', true);

        INSERT INTO debts (
            person_name, direction, currency, total_amount_dzd, paid_amount_dzd, priority_order, phone, due_date, notes, created_by
        ) VALUES (
            trim(p_person_name), p_direction, p_currency, p_amount, 0, COALESCE(p_priority, 1), p_phone, p_due_date, p_notes, v_uid
        ) RETURNING * INTO v_existing;

        INSERT INTO debt_payments (
            debt_id, amount_dzd, payment_date, affect_cashbox, notes, entry_type, entry_direction, created_by
        ) VALUES (
            v_existing.id, p_amount, v_today, COALESCE(p_affect_cashbox, FALSE), v_note_line,
            CASE WHEN p_direction = 'owed_by_me' THEN 'addition' ELSE 'payment' END,
            p_direction, v_uid
        ) RETURNING id INTO v_pay_id;

        IF COALESCE(p_affect_cashbox, FALSE) THEN
            INSERT INTO cashbox_transactions (tx_type, amount_dzd, reason, reference_id, tx_date, created_by)
            VALUES (v_tx_type, v_dzd_amount, trim(p_person_name) || ' — ' || v_note_line || ' (' || p_amount || ' ' || p_currency || ')', v_pay_id, v_today, v_uid);
        END IF;

        PERFORM set_config('veralux.manual_ledger_op', '0', true);
        RETURN jsonb_build_object('action', 'created', 'debt_id', v_existing.id, 'remaining', v_existing.remaining_amount_dzd);
    END IF;

    -- ب. إذا كان هناك حساب مفتوح لنفس الشخص: نستخدم add_debt_ledger_entry مباشرة (بدون أي ازدواجية!)
    RETURN add_debt_ledger_entry(
        p_session_token,
        v_existing.id,
        p_direction,
        p_amount,
        v_today,
        COALESCE(p_affect_cashbox, FALSE),
        v_note_line
    );
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- 3. تصحيح حساب kddishop ombalage الآن (طرح الـ 400 المكررة ليصبح 940 دج)
UPDATE debts
SET total_amount_dzd = 940
WHERE person_name ILIKE '%kddishop ombalage%'
  AND total_amount_dzd = 1340;

GRANT EXECUTE ON FUNCTION add_or_merge_debt(UUID, TEXT, TEXT, TEXT, NUMERIC, INTEGER, TEXT, DATE, TEXT, BOOLEAN) TO anon, authenticated;

-- للتحقق الفوري من kddishop ombalage
SELECT person_name, direction, currency, total_amount_dzd, paid_amount_dzd, remaining_amount_dzd
FROM debts
WHERE person_name ILIKE '%kddishop ombalage%';
