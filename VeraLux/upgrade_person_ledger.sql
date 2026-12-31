-- ============================================================================
-- ترقية كشف حساب الشخص (Person Ledger) للديون:
-- 1. إضافة نوع الحركة entry_type ('payment' أو 'addition') داخل debt_payments
-- 2. إتاحة إضافة دين أو زيادة رصيد في نفس النافذة مع عكس الرصيد تلقائياً عند تجاوز الصافي
-- 3. إتاحة حذف أي حركة خاطئة مع اختيار هل يُحتسب الحذف في الصندوق أم لا
-- ============================================================================

ALTER TABLE debt_payments
ADD COLUMN IF NOT EXISTS entry_type TEXT NOT NULL DEFAULT 'payment'
CHECK (entry_type IN ('payment', 'addition'));

-- تحديث زناد debt_payments ليحترم entry_type ويحترم خيار تخطي الصندوق عند الحذف
CREATE OR REPLACE FUNCTION trg_fn_debt_payments()
RETURNS TRIGGER AS $$
DECLARE
    v_debt debts%ROWTYPE;
    v_tx_type TEXT;
    v_rate NUMERIC := 245;
    v_dzd_amount NUMERIC;
    v_skip_cb TEXT;
BEGIN
    -- إذا كانت الدالة RPC تتولى تحديث debt و cashbox يدوياً نخرج لتجنب الازدواجية
    IF current_setting('veralux.manual_ledger_op', true) = '1' THEN
        IF TG_OP = 'DELETE' THEN RETURN OLD; END IF;
        RETURN NEW;
    END IF;

    IF TG_OP = 'INSERT' THEN
        SELECT * INTO v_debt FROM debts WHERE id = NEW.debt_id;
        IF NEW.entry_type = 'addition' THEN
            UPDATE debts
            SET total_amount_dzd = total_amount_dzd + NEW.amount_dzd
            WHERE id = NEW.debt_id;
        ELSE
            UPDATE debts
            SET paid_amount_dzd = LEAST(total_amount_dzd, paid_amount_dzd + NEW.amount_dzd)
            WHERE id = NEW.debt_id;
        END IF;

        IF NEW.affect_cashbox THEN
            SELECT COALESCE(usdt_exchange_rate, 245) INTO v_rate FROM system_settings WHERE id = 1;
            v_dzd_amount := CASE WHEN v_debt.currency = 'USDT' THEN ROUND(NEW.amount_dzd * v_rate, 2) ELSE NEW.amount_dzd END;

            IF NEW.entry_type = 'addition' THEN
                v_tx_type := CASE WHEN v_debt.direction = 'owed_by_me' THEN 'debt_in' ELSE 'debt_out' END;
            ELSE
                v_tx_type := CASE WHEN v_debt.direction = 'owed_by_me' THEN 'debt_out' ELSE 'debt_in' END;
            END IF;

            INSERT INTO cashbox_transactions (tx_type, amount_dzd, reason, reference_id, tx_date, created_by)
            VALUES (
                v_tx_type,
                v_dzd_amount,
                v_debt.person_name || ': ' || COALESCE(NULLIF(trim(NEW.notes), ''), NEW.entry_type) || ' (' || NEW.amount_dzd || ' ' || v_debt.currency || ')',
                NEW.id,
                NEW.payment_date,
                NEW.created_by
            );
        END IF;
        RETURN NEW;
    ELSIF TG_OP = 'DELETE' THEN
        IF OLD.entry_type = 'addition' THEN
            UPDATE debts
            SET total_amount_dzd = GREATEST(0, total_amount_dzd - OLD.amount_dzd)
            WHERE id = OLD.debt_id;
        ELSE
            UPDATE debts
            SET paid_amount_dzd = GREATEST(0, paid_amount_dzd - OLD.amount_dzd)
            WHERE id = OLD.debt_id;
        END IF;

        v_skip_cb := current_setting('veralux.skip_cashbox_on_delete', true);
        IF COALESCE(v_skip_cb, '0') <> '1' THEN
            DELETE FROM cashbox_transactions WHERE reference_id = OLD.id;
        END IF;
        RETURN OLD;
    END IF;
    RETURN NULL;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- دالة إضافة حركة (دين عليّ / أعطاني مال أو أعطيته / سحبت منه) داخل كشف حساب شخص واحد
CREATE OR REPLACE FUNCTION add_debt_ledger_entry(
    p_session_token UUID,
    p_debt_id UUID,
    p_entry_direction TEXT, -- 'owed_by_me' (أعطاني مال / دين عليّ) | 'owed_to_me' (أعطيته مال / سحبت)
    p_amount NUMERIC,
    p_entry_date DATE,
    p_affect_cashbox BOOLEAN,
    p_notes TEXT DEFAULT NULL
)
RETURNS JSONB AS $$
DECLARE
    v_uid UUID;
    v_debt debts%ROWTYPE;
    v_rate NUMERIC := 245;
    v_dzd_amount NUMERIC;
    v_tx_type TEXT;
    v_pay_id UUID;
    v_excess NUMERIC;
    v_action TEXT;
    v_entry_type TEXT;
BEGIN
    v_uid := get_session_user_id(p_session_token);
    IF v_uid IS NULL THEN
        RAISE EXCEPTION 'جلسة غير صالحة';
    END IF;
    IF p_amount IS NULL OR p_amount <= 0 THEN
        RAISE EXCEPTION 'المبلغ يجب أن يكون أكبر من الصفر';
    END IF;
    IF p_entry_direction NOT IN ('owed_by_me', 'owed_to_me') THEN
        RAISE EXCEPTION 'اتجاه غير صالح';
    END IF;

    SELECT * INTO v_debt FROM debts WHERE id = p_debt_id;
    IF v_debt.id IS NULL THEN
        RAISE EXCEPTION 'الحساب غير موجود';
    END IF;

    PERFORM set_config('veralux.manual_ledger_op', '1', true);

    IF v_debt.status = 'paid' THEN
        -- إذا كان الحساب مصفّى، تصبح الحركة الجديدة بداية رصيد جديد بالاتجاه المطلوب
        v_entry_type := 'addition';
        UPDATE debts
        SET direction = p_entry_direction,
            total_amount_dzd = p_amount,
            paid_amount_dzd = 0
        WHERE id = v_debt.id;
        v_action := 'reopened';
    ELSIF p_entry_direction = v_debt.direction THEN
        -- نفس اتجاه الرصيد المفتوح: زيادة في إجمالي الحساب
        v_entry_type := 'addition';
        UPDATE debts
        SET total_amount_dzd = total_amount_dzd + p_amount
        WHERE id = v_debt.id;
        v_action := 'added';
    ELSE
        -- اتجاه معاكس: مقاصة / سداد، وإذا تجاوز المتبقي يُعكس اتجاه الحساب تلقائياً
        v_entry_type := 'payment';
        IF p_amount <= v_debt.remaining_amount_dzd THEN
            UPDATE debts
            SET paid_amount_dzd = paid_amount_dzd + p_amount
            WHERE id = v_debt.id;
            v_action := 'paid';
        ELSE
            v_excess := p_amount - v_debt.remaining_amount_dzd;
            UPDATE debts
            SET direction = p_entry_direction,
                total_amount_dzd = v_excess,
                paid_amount_dzd = 0
            WHERE id = v_debt.id;
            v_action := 'flipped';
        END IF;
    END IF;

    INSERT INTO debt_payments (
        debt_id, amount_dzd, payment_date, affect_cashbox, notes, entry_type, created_by
    ) VALUES (
        v_debt.id, p_amount, COALESCE(p_entry_date, CURRENT_DATE), COALESCE(p_affect_cashbox, FALSE),
        p_notes, v_entry_type, v_uid
    ) RETURNING id INTO v_pay_id;

    IF COALESCE(p_affect_cashbox, FALSE) THEN
        SELECT COALESCE(usdt_exchange_rate, 245) INTO v_rate FROM system_settings WHERE id = 1;
        v_dzd_amount := CASE WHEN v_debt.currency = 'USDT' THEN ROUND(p_amount * v_rate, 2) ELSE p_amount END;
        -- أعطاني مال (owed_by_me) = دخل للصندوق | أعطيته/سحبت منه (owed_to_me) = خرج من الصندوق
        v_tx_type := CASE WHEN p_entry_direction = 'owed_by_me' THEN 'debt_in' ELSE 'debt_out' END;

        INSERT INTO cashbox_transactions (tx_type, amount_dzd, reason, reference_id, tx_date, created_by)
        VALUES (
            v_tx_type,
            v_dzd_amount,
            v_debt.person_name || ' — ' || COALESCE(NULLIF(trim(p_notes), ''), CASE WHEN p_entry_direction = 'owed_by_me' THEN 'أعطاني مال / دين عليّ' ELSE 'أعطيته / دفعة' END)
                || ' (' || p_amount || ' ' || v_debt.currency || ')',
            v_pay_id,
            COALESCE(p_entry_date, CURRENT_DATE),
            v_uid
        );
    END IF;

    PERFORM set_config('veralux.manual_ledger_op', '0', true);

    SELECT * INTO v_debt FROM debts WHERE id = v_debt.id;
    RETURN jsonb_build_object(
        'ok', TRUE,
        'action', v_action,
        'payment_id', v_pay_id,
        'direction', v_debt.direction,
        'remaining', v_debt.remaining_amount_dzd,
        'status', v_debt.status
    );
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- دالة حذف حركة خاطئة من كشف حساب الشخص مع اختيار: هل يُحتسب الحذف في الصندوق أم لا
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
    v_new_total NUMERIC;
    v_new_paid NUMERIC;
    v_rem NUMERIC;
BEGIN
    v_uid := get_session_user_id(p_session_token);
    IF v_uid IS NULL THEN
        RAISE EXCEPTION 'جلسة غير صالحة';
    END IF;

    SELECT * INTO v_pay FROM debt_payments WHERE id = p_payment_id;
    IF v_pay.id IS NULL THEN
        RAISE EXCEPTION 'الحركة غير موجودة';
    END IF;

    SELECT * INTO v_debt FROM debts WHERE id = v_pay.debt_id;

    PERFORM set_config('veralux.manual_ledger_op', '1', true);

    IF p_affect_cashbox THEN
        DELETE FROM cashbox_transactions WHERE reference_id = v_pay.id;
    END IF;

    DELETE FROM debt_payments WHERE id = v_pay.id;

    IF v_pay.entry_type = 'addition' THEN
        v_new_total := v_debt.total_amount_dzd - v_pay.amount_dzd;
        IF v_new_total >= v_debt.paid_amount_dzd THEN
            UPDATE debts SET total_amount_dzd = v_new_total WHERE id = v_debt.id;
        ELSE
            -- إذا نقص الإجمالي عن المسدد ينقلب الفرق للاتجاه المعاكس
            v_rem := v_debt.paid_amount_dzd - v_new_total;
            UPDATE debts
            SET direction = CASE WHEN direction = 'owed_by_me' THEN 'owed_to_me' ELSE 'owed_by_me' END,
                total_amount_dzd = v_rem,
                paid_amount_dzd = 0
            WHERE id = v_debt.id;
        END IF;
    ELSE
        v_new_paid := GREATEST(0, v_debt.paid_amount_dzd - v_pay.amount_dzd);
        UPDATE debts SET paid_amount_dzd = v_new_paid WHERE id = v_debt.id;
    END IF;

    PERFORM set_config('veralux.manual_ledger_op', '0', true);

    SELECT * INTO v_debt FROM debts WHERE id = v_debt.id;
    RETURN jsonb_build_object(
        'ok', TRUE,
        'direction', v_debt.direction,
        'remaining', v_debt.remaining_amount_dzd,
        'status', v_debt.status
    );
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

GRANT EXECUTE ON FUNCTION add_debt_ledger_entry(UUID, UUID, TEXT, NUMERIC, DATE, BOOLEAN, TEXT) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION delete_debt_ledger_entry(UUID, UUID, BOOLEAN) TO anon, authenticated;
