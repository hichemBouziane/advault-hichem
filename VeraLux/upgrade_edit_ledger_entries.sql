-- ============================================================================
-- ترقية VeraLux: تعديل أي حركة في سجل الديون مباشرة مع تحديث الإجمالي/المسدد تلقائياً
-- ============================================================================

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
    v_diff NUMERIC;
BEGIN
    v_uid := get_session_user_id(p_session_token);
    IF v_uid IS NULL THEN RAISE EXCEPTION 'جلسة غير صالحة'; END IF;
    IF p_new_amount IS NULL OR p_new_amount <= 0 THEN RAISE EXCEPTION 'المبلغ يجب أن يكون أكبر من الصفر'; END IF;

    SELECT * INTO v_pay FROM debt_payments WHERE id = p_payment_id;
    IF v_pay.id IS NULL THEN RAISE EXCEPTION 'الحركة غير موجودة'; END IF;

    SELECT * INTO v_debt FROM debts WHERE id = v_pay.debt_id;
    v_diff := p_new_amount - v_pay.amount_dzd;

    PERFORM set_config('veralux.manual_ledger_op', '1', true);

    UPDATE debt_payments
    SET amount_dzd = p_new_amount,
        payment_date = COALESCE(p_new_date, payment_date),
        notes = p_new_notes
    WHERE id = p_payment_id;

    IF v_pay.entry_type = 'addition' THEN
        UPDATE debts SET total_amount_dzd = GREATEST(0, total_amount_dzd + v_diff) WHERE id = v_debt.id;
    ELSE
        UPDATE debts SET paid_amount_dzd = GREATEST(0, paid_amount_dzd + v_diff) WHERE id = v_debt.id;
    END IF;

    -- تحديث سجل الصندوق المرتبط إذا كان موجوداً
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

    RETURN jsonb_build_object('ok', TRUE, 'payment_id', p_payment_id);
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

GRANT EXECUTE ON FUNCTION update_debt_ledger_entry(UUID, UUID, NUMERIC, DATE, TEXT) TO anon, authenticated;
