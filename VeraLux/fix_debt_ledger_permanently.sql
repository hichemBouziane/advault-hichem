-- ============================================================================
-- الإصلاح الجذري والنهائي لنظام كشف حساب الديون (لا يصفّر مجموع الدفعات أبداً!)
-- ============================================================================
-- المبدأ:
-- لكل صف داخل debt_payments عمود ثابت entry_direction:
--   'owed_by_me' = أعطاني مال / دين عليّ (له عندي)
--   'owed_to_me' = أعطيته مال / سددت له (لي عنده)
-- وعند أي إضافة / تعديل / حذف يُعاد حساب الإجمالي والمسدد والصافي مباشرة
-- من مجموع الصفوف الحقيقية في debt_payments (مستحيل أن يصبح 0 بالخطأ!)
-- ============================================================================

-- 1. إضافة عمود entry_direction على جدول debt_payments
ALTER TABLE debt_payments
ADD COLUMN IF NOT EXISTS entry_direction TEXT CHECK (entry_direction IN ('owed_by_me', 'owed_to_me'));

-- 2. تعبئة entry_direction لجميع الصفوف القديمة بدقة
-- أ. لحساب قضي شوب (حساب $): الدفعات التي أرسلتها له (versement / chrit / radit) = owed_to_me
--    والباقي (سلفلي دولار / foorweb / جيميناي) = owed_by_me
UPDATE debt_payments dp
SET entry_direction = CASE
    WHEN dp.notes ILIKE '%versement%'
      OR dp.notes ILIKE '%chrit usdt%'
      OR dp.notes ILIKE '%radit draham%'
      OR dp.notes ILIKE '%دفعت%'
      OR dp.notes ILIKE '%سددت%'
    THEN 'owed_to_me'
    ELSE 'owed_by_me'
END
FROM debts d
WHERE dp.debt_id = d.id
  AND d.person_name LIKE '%قضي شوب%'
  AND d.currency = 'USDT'
  AND dp.entry_direction IS NULL;

-- ب. لبقية الأشخاص: استنتاج الاتجاه الحقيقي من نوع الحركة واتجاه الحساب
UPDATE debt_payments dp
SET entry_direction = CASE
    WHEN dp.entry_type = 'addition' THEN d.direction
    ELSE CASE WHEN d.direction = 'owed_by_me' THEN 'owed_to_me' ELSE 'owed_by_me' END
END
FROM debts d
WHERE dp.debt_id = d.id
  AND dp.entry_direction IS NULL;

-- جعل العمود غير قابل للفراغ بقيمة افتراضية
UPDATE debt_payments SET entry_direction = 'owed_by_me' WHERE entry_direction IS NULL;

-- 3. الدالة الموحّدة لإعادة حساب أي دين من واقع صفوفه الحقيقية في debt_payments
CREATE OR REPLACE FUNCTION recalculate_debt_from_ledger(p_debt_id UUID)
RETURNS debts AS $$
DECLARE
    v_cnt INTEGER := 0;
    v_sum_by_me NUMERIC := 0;
    v_sum_to_me NUMERIC := 0;
    v_debt debts%ROWTYPE;
BEGIN
    SELECT COUNT(*),
           COALESCE(SUM(CASE WHEN entry_direction = 'owed_by_me' THEN amount_dzd ELSE 0 END), 0),
           COALESCE(SUM(CASE WHEN entry_direction = 'owed_to_me' THEN amount_dzd ELSE 0 END), 0)
    INTO v_cnt, v_sum_by_me, v_sum_to_me
    FROM debt_payments
    WHERE debt_id = p_debt_id;

    -- إذا كان الحساب لا يزال بدون حركات فرعية لا نلمسه
    IF v_cnt = 0 THEN
        SELECT * INTO v_debt FROM debts WHERE id = p_debt_id;
        RETURN v_debt;
    END IF;

    IF v_sum_by_me >= v_sum_to_me THEN
        UPDATE debts
        SET direction = 'owed_by_me',
            total_amount_dzd = v_sum_by_me,
            paid_amount_dzd = v_sum_to_me
        WHERE id = p_debt_id
        RETURNING * INTO v_debt;
    ELSE
        UPDATE debts
        SET direction = 'owed_to_me',
            total_amount_dzd = v_sum_to_me,
            paid_amount_dzd = v_sum_by_me
        WHERE id = p_debt_id
        RETURNING * INTO v_debt;
    END IF;

    RETURN v_debt;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- 4. تحديث add_debt_ledger_entry لتستخدم إعادة الحساب الحقيقية (بدون تصفير paid_amount_dzd أبداً)
CREATE OR REPLACE FUNCTION add_debt_ledger_entry(
    p_session_token UUID,
    p_debt_id UUID,
    p_entry_direction TEXT,
    p_amount NUMERIC,
    p_entry_date DATE,
    p_affect_cashbox BOOLEAN,
    p_notes TEXT DEFAULT NULL
)
RETURNS JSONB AS $$
DECLARE
    v_uid UUID;
    v_debt debts%ROWTYPE;
    v_old_dir TEXT;
    v_rate NUMERIC := 245;
    v_dzd_amount NUMERIC;
    v_tx_type TEXT;
    v_pay_id UUID;
BEGIN
    v_uid := get_session_user_id(p_session_token);
    IF v_uid IS NULL THEN RAISE EXCEPTION 'جلسة غير صالحة'; END IF;
    IF p_amount IS NULL OR p_amount <= 0 THEN RAISE EXCEPTION 'المبلغ يجب أن يكون أكبر من الصفر'; END IF;
    IF p_entry_direction NOT IN ('owed_by_me', 'owed_to_me') THEN RAISE EXCEPTION 'اتجاه غير صالح'; END IF;

    SELECT * INTO v_debt FROM debts WHERE id = p_debt_id;
    IF v_debt.id IS NULL THEN RAISE EXCEPTION 'الحساب غير موجود'; END IF;
    v_old_dir := v_debt.direction;

    PERFORM set_config('veralux.manual_ledger_op', '1', true);

    INSERT INTO debt_payments (
        debt_id, amount_dzd, payment_date, affect_cashbox, notes, entry_type, entry_direction, created_by
    ) VALUES (
        v_debt.id, p_amount, COALESCE(p_entry_date, CURRENT_DATE), COALESCE(p_affect_cashbox, FALSE),
        p_notes,
        CASE WHEN p_entry_direction = 'owed_by_me' THEN 'addition' ELSE 'payment' END,
        p_entry_direction,
        v_uid
    ) RETURNING id INTO v_pay_id;

    v_debt := recalculate_debt_from_ledger(v_debt.id);

    IF COALESCE(p_affect_cashbox, FALSE) THEN
        SELECT COALESCE(usdt_exchange_rate, 245) INTO v_rate FROM system_settings WHERE id = 1;
        v_dzd_amount := CASE WHEN v_debt.currency = 'USDT' THEN ROUND(p_amount * v_rate, 2) ELSE p_amount END;
        v_tx_type := CASE WHEN p_entry_direction = 'owed_by_me' THEN 'debt_in' ELSE 'debt_out' END;

        INSERT INTO cashbox_transactions (tx_type, amount_dzd, reason, reference_id, tx_date, created_by)
        VALUES (
            v_tx_type, v_dzd_amount,
            v_debt.person_name || ' — ' || COALESCE(NULLIF(trim(p_notes), ''), CASE WHEN p_entry_direction = 'owed_by_me' THEN 'أعطاني مال / دين عليّ' ELSE 'أعطيته / دفعة' END)
                || ' (' || p_amount || ' ' || v_debt.currency || ')',
            v_pay_id, COALESCE(p_entry_date, CURRENT_DATE), v_uid
        );
    END IF;

    PERFORM set_config('veralux.manual_ledger_op', '0', true);

    RETURN jsonb_build_object(
        'ok', TRUE,
        'action', CASE WHEN v_debt.direction <> v_old_dir THEN 'flipped' ELSE 'added' END,
        'payment_id', v_pay_id,
        'direction', v_debt.direction,
        'remaining', v_debt.remaining_amount_dzd,
        'status', v_debt.status
    );
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- 5. تحديث update_debt_ledger_entry لتعيد الحساب من مجموع الصفوف
CREATE OR REPLACE FUNCTION update_debt_ledger_entry(
    p_session_token UUID,
    p_payment_id UUID,
    p_new_amount NUMERIC,
    p_new_date DATE,
    p_new_notes TEXT DEFAULT NULL
)
RETURNS JSONB AS $$
DECLARE
    v_uid UUID;
    v_pay debt_payments%ROWTYPE;
    v_debt debts%ROWTYPE;
BEGIN
    v_uid := get_session_user_id(p_session_token);
    IF v_uid IS NULL THEN RAISE EXCEPTION 'جلسة غير صالحة'; END IF;
    IF p_new_amount IS NULL OR p_new_amount <= 0 THEN RAISE EXCEPTION 'المبلغ يجب أن يكون أكبر من الصفر'; END IF;

    SELECT * INTO v_pay FROM debt_payments WHERE id = p_payment_id;
    IF v_pay.id IS NULL THEN RAISE EXCEPTION 'الحركة غير موجودة'; END IF;

    PERFORM set_config('veralux.manual_ledger_op', '1', true);

    UPDATE debt_payments
    SET amount_dzd = p_new_amount,
        payment_date = COALESCE(p_new_date, payment_date),
        notes = p_new_notes
    WHERE id = p_payment_id;

    v_debt := recalculate_debt_from_ledger(v_pay.debt_id);

    IF v_pay.affect_cashbox THEN
        UPDATE cashbox_transactions
        SET amount_dzd = CASE
                WHEN v_debt.currency = 'USDT' THEN ROUND(p_new_amount * COALESCE((SELECT usdt_exchange_rate FROM system_settings WHERE id = 1), 245), 2)
                ELSE p_new_amount
            END,
            tx_date = COALESCE(p_new_date, tx_date),
            reason = v_debt.person_name || ' — ' || COALESCE(NULLIF(trim(p_new_notes), ''), 'تعديل حركة') || ' (' || p_new_amount || ' ' || v_debt.currency || ')'
        WHERE reference_id = v_pay.id;
    END IF;

    PERFORM set_config('veralux.manual_ledger_op', '0', true);
    RETURN jsonb_build_object('ok', TRUE, 'payment_id', p_payment_id, 'remaining', v_debt.remaining_amount_dzd);
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- 6. تحديث delete_debt_ledger_entry لتعيد الحساب من مجموع الصفوف المتبقية
CREATE OR REPLACE FUNCTION delete_debt_ledger_entry(
    p_session_token UUID,
    p_payment_id UUID,
    p_affect_cashbox BOOLEAN DEFAULT TRUE
)
RETURNS JSONB AS $$
DECLARE
    v_uid UUID;
    v_pay debt_payments%ROWTYPE;
    v_debt debts%ROWTYPE;
BEGIN
    v_uid := get_session_user_id(p_session_token);
    IF v_uid IS NULL THEN RAISE EXCEPTION 'جلسة غير صالحة'; END IF;

    SELECT * INTO v_pay FROM debt_payments WHERE id = p_payment_id;
    IF v_pay.id IS NULL THEN RAISE EXCEPTION 'الحركة غير موجودة'; END IF;

    PERFORM set_config('veralux.manual_ledger_op', '1', true);

    IF p_affect_cashbox THEN
        DELETE FROM cashbox_transactions WHERE reference_id = v_pay.id;
    END IF;

    DELETE FROM debt_payments WHERE id = v_pay.id;
    v_debt := recalculate_debt_from_ledger(v_pay.debt_id);

    PERFORM set_config('veralux.manual_ledger_op', '0', true);

    RETURN jsonb_build_object('ok', TRUE, 'direction', v_debt.direction, 'remaining', v_debt.remaining_amount_dzd, 'status', v_debt.status);
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- 7. إعادة حساب جميع الحسابات الحالية الآن لإصلاح أي حساب تصفّر بالخطأ (بما فيها قضي شوب!)
DO $$
DECLARE
    r RECORD;
BEGIN
    FOR r IN SELECT DISTINCT debt_id FROM debt_payments
    LOOP
        PERFORM recalculate_debt_from_ledger(r.debt_id);
    END LOOP;
END $$;

GRANT EXECUTE ON FUNCTION recalculate_debt_from_ledger(UUID) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION add_debt_ledger_entry(UUID, UUID, TEXT, NUMERIC, DATE, BOOLEAN, TEXT) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION update_debt_ledger_entry(UUID, UUID, NUMERIC, DATE, TEXT) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION delete_debt_ledger_entry(UUID, UUID, BOOLEAN) TO anon, authenticated;

-- عرض النتيجة الفورية للتحقق
SELECT person_name, direction, currency, total_amount_dzd, paid_amount_dzd, remaining_amount_dzd, status
FROM debts
ORDER BY direction ASC, priority_order ASC;
