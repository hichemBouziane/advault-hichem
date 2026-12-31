-- ============================================================================
-- منح صلاحية التعديل والحذف الكاملة لجميع صفوف "السجل الشامل" (unified_activity_log)
-- يدعم تعديل/حذف حركات الصندوق، والديون الجديدة (مثل kddishop ombalage)، والدفعات
-- مع تحديث الصندوق وحساب الدين تلقائياً عبر قاعدة البيانات
-- ============================================================================

-- 1. إضافة عمود source_table إلى unified_activity_log
DROP VIEW IF EXISTS unified_activity_log;
CREATE VIEW unified_activity_log AS
SELECT
    ct.id,
    'cashbox'::TEXT AS source_table,
    ct.tx_date AS entry_date,
    ct.created_at,
    CASE
        WHEN ct.reason ILIKE 'بيع مباشر:%' OR ct.reason ILIKE 'بيع بساعي بريد:%' THEN 'direct_sale'
        WHEN ct.tx_type = 'income_payout' THEN 'excel_payout'
        WHEN ct.reason ILIKE 'شراء % USDT%' THEN 'usdt_buy'
        WHEN ct.reason ILIKE 'سحب لشراء:%' OR ct.reason ILIKE 'شراء %×%' THEN 'stock_buy'
        WHEN ct.tx_type IN ('debt_in', 'debt_out') THEN 'debt'
        WHEN ct.reason ILIKE '%عمال التأكيد%' OR ct.reason ILIKE '%تأكيد الطلب%' THEN 'confirmation_pay'
        WHEN ct.tx_type = 'expense_daily' THEN 'expense'
        WHEN ct.tx_type IN ('adjustment_surplus', 'adjustment_deficit') THEN 'audit'
        ELSE 'cashbox'
    END AS category,
    ct.tx_type,
    ct.signed_amount_dzd AS amount_dzd,
    'DZD'::TEXT AS currency,
    ct.reason AS description
FROM cashbox_transactions ct
UNION ALL
SELECT
    dp.id,
    'debt_payment'::TEXT AS source_table,
    dp.payment_date AS entry_date,
    dp.created_at,
    'debt'::TEXT AS category,
    dp.entry_type AS tx_type,
    CASE
        WHEN COALESCE(dp.entry_direction, CASE WHEN dp.entry_type = 'addition' THEN 'owed_by_me' ELSE 'owed_to_me' END) = 'owed_to_me'
        THEN -ABS(dp.amount_dzd)
        ELSE ABS(dp.amount_dzd)
    END AS amount_dzd,
    d.currency,
    d.person_name || ' — ' || COALESCE(NULLIF(trim(dp.notes), ''), CASE WHEN dp.entry_direction = 'owed_by_me' THEN 'أعطاني/دين عليّ' ELSE 'أعطيته/سحبت منه' END) AS description
FROM debt_payments dp
JOIN debts d ON d.id = dp.debt_id
WHERE dp.affect_cashbox = FALSE;

-- 2. دالة تعديل أي عملية في السجل الشامل
CREATE OR REPLACE FUNCTION edit_any_ledger_entry(
    p_session_token UUID,
    p_id UUID,
    p_source_table TEXT,
    p_new_amount NUMERIC,
    p_new_date DATE,
    p_new_reason TEXT
)
RETURNS JSONB AS $$
DECLARE
    v_uid UUID;
    v_ct cashbox_transactions%ROWTYPE;
    v_new_signed NUMERIC;
    v_delta NUMERIC;
    v_dp debt_payments%ROWTYPE;
    v_debt debts%ROWTYPE;
BEGIN
    v_uid := get_session_user_id(p_session_token);
    IF v_uid IS NULL THEN RAISE EXCEPTION 'جلسة غير صالحة'; END IF;
    IF p_new_amount IS NULL OR p_new_amount <= 0 THEN RAISE EXCEPTION 'المبلغ يجب أن يكون أكبر من الصفر'; END IF;

    IF p_source_table = 'debt_payment' THEN
        RETURN update_debt_ledger_entry(p_session_token, p_id, p_new_amount, p_new_date, p_new_reason);
    END IF;

    SELECT * INTO v_ct FROM cashbox_transactions WHERE id = p_id;
    IF v_ct.id IS NULL THEN RAISE EXCEPTION 'العملية غير موجودة'; END IF;

    v_new_signed := CASE WHEN v_ct.signed_amount_dzd < 0 THEN -ABS(p_new_amount) ELSE ABS(p_new_amount) END;
    v_delta := v_new_signed - v_ct.signed_amount_dzd;

    UPDATE cashbox_transactions
    SET amount_dzd = ABS(p_new_amount),
        signed_amount_dzd = v_new_signed,
        tx_date = COALESCE(p_new_date, tx_date),
        reason = COALESCE(NULLIF(trim(p_new_reason), ''), reason)
    WHERE id = p_id;

    UPDATE cashbox_state
    SET current_balance_dzd = current_balance_dzd + v_delta,
        updated_at = now()
    WHERE id = 1;

    -- مزامنة التعديل مع جدول الديون إذا كانت الحركة مرتبطة بدفعة دين أو بدين أولي (مثل kddishop ombalage)
    IF v_ct.reference_id IS NOT NULL THEN
        SELECT * INTO v_dp FROM debt_payments WHERE id = v_ct.reference_id;
        IF v_dp.id IS NOT NULL THEN
            PERFORM set_config('veralux.manual_ledger_op', '1', true);
            UPDATE debt_payments
            SET amount_dzd = CASE
                    WHEN (SELECT currency FROM debts WHERE id = v_dp.debt_id) = 'USDT'
                    THEN ROUND(ABS(p_new_amount) / COALESCE((SELECT usdt_exchange_rate FROM system_settings WHERE id = 1), 245), 2)
                    ELSE ABS(p_new_amount)
                END,
                payment_date = COALESCE(p_new_date, payment_date)
            WHERE id = v_dp.id;
            PERFORM recalculate_debt_from_ledger(v_dp.debt_id);
            PERFORM set_config('veralux.manual_ledger_op', '0', true);
        ELSE
            SELECT * INTO v_debt FROM debts WHERE id = v_ct.reference_id;
            IF v_debt.id IS NOT NULL THEN
                UPDATE debts
                SET total_amount_dzd = CASE
                        WHEN currency = 'USDT'
                        THEN ROUND(ABS(p_new_amount) / COALESCE((SELECT usdt_exchange_rate FROM system_settings WHERE id = 1), 245), 2)
                        ELSE ABS(p_new_amount)
                    END
                WHERE id = v_debt.id;
            END IF;
        END IF;
    END IF;

    RETURN jsonb_build_object('ok', TRUE, 'id', p_id, 'new_amount', v_new_signed);
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- 3. دالة حذف أي عملية في السجل الشامل وعكس تأثيرها على الصندوق والدين
CREATE OR REPLACE FUNCTION delete_any_ledger_entry(
    p_session_token UUID,
    p_id UUID,
    p_source_table TEXT
)
RETURNS JSONB AS $$
DECLARE
    v_uid UUID;
    v_ct cashbox_transactions%ROWTYPE;
    v_dp debt_payments%ROWTYPE;
    v_pay_cnt INTEGER;
BEGIN
    v_uid := get_session_user_id(p_session_token);
    IF v_uid IS NULL THEN RAISE EXCEPTION 'جلسة غير صالحة'; END IF;

    IF p_source_table = 'debt_payment' THEN
        RETURN delete_debt_ledger_entry(p_session_token, p_id, FALSE);
    END IF;

    SELECT * INTO v_ct FROM cashbox_transactions WHERE id = p_id;
    IF v_ct.id IS NULL THEN RAISE EXCEPTION 'العملية غير موجودة'; END IF;

    -- حذف حركة الصندوق (الزناد trg_cashbox_transactions_ad يعكس رصيد الصندوق تلقائياً!)
    DELETE FROM cashbox_transactions WHERE id = p_id;

    -- إذا كانت مرتبطة بدفعة دين أو دين أولي بلا دفعات، نحذفه ونعيد الحساب
    IF v_ct.reference_id IS NOT NULL THEN
        SELECT * INTO v_dp FROM debt_payments WHERE id = v_ct.reference_id;
        IF v_dp.id IS NOT NULL THEN
            PERFORM set_config('veralux.manual_ledger_op', '1', true);
            DELETE FROM debt_payments WHERE id = v_dp.id;
            PERFORM recalculate_debt_from_ledger(v_dp.debt_id);
            PERFORM set_config('veralux.manual_ledger_op', '0', true);
        ELSE
            SELECT COUNT(*) INTO v_pay_cnt FROM debt_payments WHERE debt_id = v_ct.reference_id;
            IF v_pay_cnt = 0 THEN
                DELETE FROM debts WHERE id = v_ct.reference_id;
            END IF;
        END IF;
    END IF;

    RETURN jsonb_build_object('ok', TRUE, 'deleted_id', p_id);
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

GRANT SELECT ON unified_activity_log TO anon, authenticated;
GRANT EXECUTE ON FUNCTION edit_any_ledger_entry(UUID, UUID, TEXT, NUMERIC, DATE, TEXT) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION delete_any_ledger_entry(UUID, UUID, TEXT) TO anon, authenticated;
