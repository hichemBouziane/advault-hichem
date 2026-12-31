-- ============================================================================
-- ترقية VeraLux:
-- 1. جدول المبيعات المباشرة وساعي البريد (بدون شركة توصيل)
-- 2. ربط المبيعات المباشرة بصافي الفائدة الشهرية في get_financial_forecast_snapshot
-- 3. دوال العمليات الموحّدة (record_direct_sale, record_stock_purchase, record_usdt_purchase)
-- 4. عرض SQL موحّد (unified_activity_log) يجمع جميع حركات الشركة في جدول واحد
-- 5. حفظ تقسيم أظرف الصندوق الـ 5 داخل سجل الجرد (cashbox_audit_logs)
-- ============================================================================

-- 1. جدول المبيعات المباشرة وساعي البريد (بدون شركة توصيل)
CREATE TABLE IF NOT EXISTS direct_sales (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    sale_date DATE NOT NULL DEFAULT CURRENT_DATE,
    product_id UUID REFERENCES products(id) ON DELETE SET NULL,
    quantity INTEGER NOT NULL DEFAULT 1 CHECK (quantity > 0),
    customer_name TEXT,
    delivery_method TEXT NOT NULL DEFAULT 'direct' CHECK (delivery_method IN ('direct', 'courier')),
    gross_amount_dzd NUMERIC(12, 2) NOT NULL DEFAULT 0,
    courier_fee_dzd NUMERIC(12, 2) NOT NULL DEFAULT 0,
    net_received_dzd NUMERIC(12, 2) NOT NULL DEFAULT 0,
    unit_cost_dzd NUMERIC(12, 2) NOT NULL DEFAULT 0,
    packaging_fee_dzd NUMERIC(12, 2) NOT NULL DEFAULT 0,
    confirmation_fee_dzd NUMERIC(12, 2) NOT NULL DEFAULT 0,
    net_profit_dzd NUMERIC(12, 2) NOT NULL DEFAULT 0,
    notes TEXT,
    created_by UUID REFERENCES users(id),
    created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_direct_sales_date ON direct_sales(sale_date DESC);

ALTER TABLE direct_sales ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "Session access direct_sales" ON direct_sales;
CREATE POLICY "Session access direct_sales" ON direct_sales
FOR ALL USING (is_valid_session()) WITH CHECK (is_valid_session());

GRANT SELECT, INSERT, UPDATE, DELETE ON direct_sales TO anon, authenticated;

-- عمود تقسيم أظرف الصندوق الـ 5 داخل جدول الجرد
ALTER TABLE cashbox_audit_logs
ADD COLUMN IF NOT EXISTS envelopes_json JSONB;

-- 2. دالة تسجيل بيع مباشر / ساعي بريد (بدون شركة توصيل)
CREATE OR REPLACE FUNCTION record_direct_sale(
    p_session_token UUID,
    p_product_id UUID,
    p_quantity INTEGER,
    p_gross_dzd NUMERIC,
    p_courier_fee_dzd NUMERIC DEFAULT 0,
    p_packaging_fee_dzd NUMERIC DEFAULT 0,
    p_confirmation_fee_dzd NUMERIC DEFAULT 0,
    p_customer_name TEXT DEFAULT NULL,
    p_delivery_method TEXT DEFAULT 'direct',
    p_sale_date DATE DEFAULT NULL,
    p_notes TEXT DEFAULT NULL
)
RETURNS JSONB AS $$
DECLARE
    v_uid UUID;
    v_prod products%ROWTYPE;
    v_date DATE := COALESCE(p_sale_date, (now() AT TIME ZONE 'Africa/Algiers')::DATE);
    v_net_rec NUMERIC;
    v_net_profit NUMERIC;
    v_sale_id UUID;
BEGIN
    v_uid := get_session_user_id(p_session_token);
    IF v_uid IS NULL THEN RAISE EXCEPTION 'جلسة غير صالحة'; END IF;
    IF p_quantity IS NULL OR p_quantity <= 0 THEN RAISE EXCEPTION 'الكمية يجب أن تكون أكبر من الصفر'; END IF;

    SELECT * INTO v_prod FROM products WHERE id = p_product_id;
    IF v_prod.id IS NULL THEN RAISE EXCEPTION 'المنتج غير موجود'; END IF;

    v_net_rec := COALESCE(p_gross_dzd, 0) - COALESCE(p_courier_fee_dzd, 0);
    v_net_profit := v_net_rec
        - COALESCE(p_packaging_fee_dzd, 0)
        - COALESCE(p_confirmation_fee_dzd, 0)
        - (COALESCE(v_prod.cost_price_dzd, 0) * p_quantity);

    INSERT INTO direct_sales (
        sale_date, product_id, quantity, customer_name, delivery_method,
        gross_amount_dzd, courier_fee_dzd, net_received_dzd,
        unit_cost_dzd, packaging_fee_dzd, confirmation_fee_dzd, net_profit_dzd,
        notes, created_by
    ) VALUES (
        v_date, p_product_id, p_quantity, NULLIF(trim(p_customer_name), ''),
        CASE WHEN p_delivery_method = 'courier' THEN 'courier' ELSE 'direct' END,
        COALESCE(p_gross_dzd, 0), COALESCE(p_courier_fee_dzd, 0), v_net_rec,
        COALESCE(v_prod.cost_price_dzd, 0), COALESCE(p_packaging_fee_dzd, 0), COALESCE(p_confirmation_fee_dzd, 0), v_net_profit,
        NULLIF(trim(p_notes), ''), v_uid
    ) RETURNING id INTO v_sale_id;

    -- خصم الكمية من المستودع مباشرة (لا تذهب لشركة توصيل)
    INSERT INTO warehouse_movements (product_id, movement_type, quantity, movement_date, notes, created_by)
    VALUES (
        p_product_id, 'adjustment', -p_quantity, v_date,
        CASE WHEN p_delivery_method = 'courier' THEN 'ساعي بريد: ' ELSE 'بيع مباشر: ' END || v_prod.name
            || COALESCE(' — ' || NULLIF(trim(p_customer_name), ''), ''),
        v_uid
    );

    -- إضافة صافي المبلغ إلى الصندوق
    IF v_net_rec > 0 THEN
        INSERT INTO cashbox_transactions (tx_type, amount_dzd, reason, reference_id, tx_date, created_by)
        VALUES (
            'income_payout', v_net_rec,
            CASE WHEN p_delivery_method = 'courier' THEN 'بيع بساعي بريد: ' ELSE 'بيع مباشر: ' END
                || p_quantity || '× ' || v_prod.name
                || COALESCE(' (' || NULLIF(trim(p_customer_name), '') || ')', ''),
            v_sale_id, v_date, v_uid
        );
    END IF;

    RETURN jsonb_build_object('ok', TRUE, 'id', v_sale_id, 'net_received_dzd', v_net_rec, 'net_profit_dzd', v_net_profit);
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- 3. دالة تسجيل شراء سلعة (إدخال للمستودع + خصم من الصندوق + حفظ الباقي في الصرف المعلّق إن وُجد)
CREATE OR REPLACE FUNCTION record_stock_purchase(
    p_session_token UUID,
    p_product_id UUID,
    p_quantity INTEGER,
    p_withdrawn_dzd NUMERIC,
    p_actual_cost_dzd NUMERIC DEFAULT NULL,
    p_purchase_date DATE DEFAULT NULL,
    p_notes TEXT DEFAULT NULL
)
RETURNS JSONB AS $$
DECLARE
    v_uid UUID;
    v_prod products%ROWTYPE;
    v_date DATE := COALESCE(p_purchase_date, (now() AT TIME ZONE 'Africa/Algiers')::DATE);
    v_reason TEXT;
    v_pc JSONB;
BEGIN
    v_uid := get_session_user_id(p_session_token);
    IF v_uid IS NULL THEN RAISE EXCEPTION 'جلسة غير صالحة'; END IF;
    IF p_quantity IS NULL OR p_quantity <= 0 THEN RAISE EXCEPTION 'الكمية يجب أن تكون أكبر من الصفر'; END IF;

    SELECT * INTO v_prod FROM products WHERE id = p_product_id;
    IF v_prod.id IS NULL THEN RAISE EXCEPTION 'المنتج غير موجود'; END IF;

    INSERT INTO warehouse_movements (product_id, movement_type, quantity, unit_cost_dzd, movement_date, notes, created_by)
    VALUES (
        p_product_id, 'in', p_quantity,
        CASE WHEN p_actual_cost_dzd IS NOT NULL AND p_quantity > 0 THEN ROUND(p_actual_cost_dzd / p_quantity, 2) ELSE v_prod.cost_price_dzd END,
        v_date, COALESCE(NULLIF(trim(p_notes), ''), 'شراء سلعة من السجل الشامل'), v_uid
    );

    v_reason := 'شراء ' || p_quantity || '× ' || v_prod.name || COALESCE(' — ' || NULLIF(trim(p_notes), ''), '');

    -- إذا لم تُحدد التكلفة أو كان هناك باقٍ نستخدم الصرف المعلّق؛ وإلا نخصم مباشرة من الصندوق
    IF p_actual_cost_dzd IS NULL OR p_withdrawn_dzd > p_actual_cost_dzd THEN
        v_pc := create_pending_change(p_session_token, v_reason, p_withdrawn_dzd, p_actual_cost_dzd, v_date);
    ELSE
        INSERT INTO cashbox_transactions (tx_type, amount_dzd, reason, tx_date, created_by)
        VALUES ('capital_out', p_withdrawn_dzd, v_reason, v_date, v_uid);
        v_pc := jsonb_build_object('change_amount_dzd', 0);
    END IF;

    RETURN jsonb_build_object('ok', TRUE, 'pending_change', v_pc);
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- 4. دالة تسجيل شراء USDT (خصم من الصندوق + تحديث سعر الصرف والسجل التاريخي)
CREATE OR REPLACE FUNCTION record_usdt_purchase(
    p_session_token UUID,
    p_dzd_spent NUMERIC,
    p_usdt_received NUMERIC,
    p_purchase_date DATE DEFAULT NULL,
    p_notes TEXT DEFAULT NULL
)
RETURNS JSONB AS $$
DECLARE
    v_uid UUID;
    v_date DATE := COALESCE(p_purchase_date, (now() AT TIME ZONE 'Africa/Algiers')::DATE);
    v_rate NUMERIC;
BEGIN
    v_uid := get_session_user_id(p_session_token);
    IF v_uid IS NULL THEN RAISE EXCEPTION 'جلسة غير صالحة'; END IF;
    IF p_dzd_spent IS NULL OR p_dzd_spent <= 0 OR p_usdt_received IS NULL OR p_usdt_received <= 0 THEN
        RAISE EXCEPTION 'يرجى إدخال المبلغ بالدينار وكمية USDT بشكل صحيح';
    END IF;

    v_rate := ROUND(p_dzd_spent / p_usdt_received, 2);

    INSERT INTO cashbox_transactions (tx_type, amount_dzd, reason, tx_date, created_by)
    VALUES (
        'capital_out', p_dzd_spent,
        'شراء ' || p_usdt_received || ' USDT (سعر: ' || v_rate || ' دج)' || COALESCE(' — ' || NULLIF(trim(p_notes), ''), ''),
        v_date, v_uid
    );

    UPDATE system_settings SET usdt_exchange_rate = v_rate, updated_at = now() WHERE id = 1;
    INSERT INTO usdt_rate_history (rate_dzd, usdt_bought_amount, notes, created_by)
    VALUES (v_rate, p_usdt_received, p_notes, v_uid);

    RETURN jsonb_build_object('ok', TRUE, 'calculated_rate', v_rate);
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- 5. عرض SQL موحّد (unified_activity_log) يجمع جميع حركات الشركة تلقائياً في جدول واحد
CREATE OR REPLACE VIEW unified_activity_log AS
SELECT
    ct.id,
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
    dp.payment_date AS entry_date,
    dp.created_at,
    'debt'::TEXT AS category,
    dp.entry_type AS tx_type,
    CASE WHEN dp.entry_type = 'addition' THEN -dp.amount_dzd ELSE dp.amount_dzd END AS amount_dzd,
    d.currency,
    d.person_name || ' — ' || COALESCE(NULLIF(trim(dp.notes), ''), CASE WHEN dp.entry_type = 'addition' THEN 'زيادة/دين' ELSE 'دفعة/مقاصة' END) AS description
FROM debt_payments dp
JOIN debts d ON d.id = dp.debt_id
WHERE dp.affect_cashbox = FALSE;

-- 6. تحديث دالة جرد الصندوق لحفظ تقسيم الأظرف الـ 5 (الفائدة، السلع، الدولار، العمال، الفائض)
CREATE OR REPLACE FUNCTION submit_cashbox_audit(
    p_session_token UUID,
    p_period TEXT,
    p_actual_counted_dzd NUMERIC,
    p_deficit_reason TEXT DEFAULT NULL,
    p_auto_adjust BOOLEAN DEFAULT TRUE,
    p_envelopes_json JSONB DEFAULT NULL
)
RETURNS JSONB AS $$
DECLARE
    v_uid UUID;
    v_today DATE;
    v_sys_bal NUMERIC;
    v_diff NUMERIC;
    v_log_id UUID;
BEGIN
    v_uid := get_session_user_id(p_session_token);
    IF v_uid IS NULL THEN
        RAISE EXCEPTION 'جلسة غير صالحة';
    END IF;

    v_today := (now() AT TIME ZONE 'Africa/Algiers')::DATE;
    SELECT current_balance_dzd INTO v_sys_bal FROM cashbox_state WHERE id = 1;
    v_diff := p_actual_counted_dzd - v_sys_bal;

    IF v_diff < 0 AND (p_deficit_reason IS NULL OR length(trim(p_deficit_reason)) < 2) THEN
        RAISE EXCEPTION 'يرجى كتابة سبب النقص في الصندوق لكي لا تُنسى المصاريف اليومية';
    END IF;

    INSERT INTO cashbox_audit_logs (
        audit_date, period, system_balance_dzd, actual_counted_dzd, difference_dzd, deficit_reason, auto_adjusted, envelopes_json, created_by
    ) VALUES (
        v_today, p_period, v_sys_bal, p_actual_counted_dzd, v_diff, p_deficit_reason, p_auto_adjust, p_envelopes_json, v_uid
    )
    ON CONFLICT (audit_date, period) DO UPDATE
    SET system_balance_dzd = EXCLUDED.system_balance_dzd,
        actual_counted_dzd = EXCLUDED.actual_counted_dzd,
        difference_dzd = EXCLUDED.difference_dzd,
        deficit_reason = EXCLUDED.deficit_reason,
        auto_adjusted = EXCLUDED.auto_adjusted,
        envelopes_json = EXCLUDED.envelopes_json,
        created_by = v_uid
    RETURNING id INTO v_log_id;

    IF p_auto_adjust AND v_diff <> 0 THEN
        INSERT INTO cashbox_transactions (
            tx_type, amount_dzd, reason, reference_id, tx_date, created_by
        ) VALUES (
            CASE WHEN v_diff < 0 THEN 'adjustment_deficit' ELSE 'adjustment_surplus' END,
            ABS(v_diff),
            CASE WHEN v_diff < 0
                 THEN 'عجز جرد الصندوق (' || p_period || '): ' || COALESCE(p_deficit_reason, '')
                 ELSE 'فائض جرد الصندوق (' || p_period || '): ' || COALESCE(p_deficit_reason, 'فرق جرد') END,
            v_log_id,
            v_today,
            v_uid
        );
    END IF;

    RETURN jsonb_build_object(
        'ok', TRUE,
        'difference_dzd', v_diff,
        'new_balance_dzd', CASE WHEN p_auto_adjust THEN p_actual_counted_dzd ELSE v_sys_bal END
    );
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

GRANT SELECT ON unified_activity_log TO anon, authenticated;
GRANT EXECUTE ON FUNCTION record_direct_sale(UUID, UUID, INTEGER, NUMERIC, NUMERIC, NUMERIC, NUMERIC, TEXT, TEXT, DATE, TEXT) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION record_stock_purchase(UUID, UUID, INTEGER, NUMERIC, NUMERIC, DATE, TEXT) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION record_usdt_purchase(UUID, NUMERIC, NUMERIC, DATE, TEXT) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION submit_cashbox_audit(UUID, TEXT, NUMERIC, TEXT, BOOLEAN, JSONB) TO anon, authenticated;
