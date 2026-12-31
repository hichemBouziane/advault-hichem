-- ============================================================================
-- ميزة "الصرف المعلّق / العُهَد" (Pending Change) لنظام VeraLux
-- تحفظ الفرق عند سحب مبلغ مدوّر لشراء سلعة وتسمح بتسويته بضغطة واحدة:
-- إرجاع للصندوق | تحويله لدين شخصي (هشام انا) | مصروف شركة
-- ============================================================================

CREATE TABLE IF NOT EXISTS pending_change_items (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    reason TEXT NOT NULL,
    withdrawn_amount_dzd NUMERIC(14, 2) NOT NULL CHECK (withdrawn_amount_dzd > 0),
    actual_cost_dzd NUMERIC(14, 2),
    change_amount_dzd NUMERIC(14, 2) NOT NULL DEFAULT 0,
    status TEXT NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'returned_cashbox', 'personal_debt', 'company_expense')),
    resolution_note TEXT,
    cashbox_out_tx_id UUID,
    tx_date DATE NOT NULL DEFAULT CURRENT_DATE,
    resolved_at TIMESTAMPTZ,
    created_by UUID REFERENCES users(id),
    created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_pending_change_status ON pending_change_items(status, created_at DESC);

ALTER TABLE pending_change_items ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "Session access pending_change_items" ON pending_change_items;
CREATE POLICY "Session access pending_change_items" ON pending_change_items
FOR ALL USING (is_valid_session()) WITH CHECK (is_valid_session());

GRANT SELECT, INSERT, UPDATE, DELETE ON pending_change_items TO anon, authenticated;

-- 1. تسجيل سحب لشراء سلعة (يخصم المبلغ المسحوب كاملاً من الصندوق ويحفظ الباقي كمعلّق)
CREATE OR REPLACE FUNCTION create_pending_change(
    p_session_token UUID,
    p_reason TEXT,
    p_withdrawn_dzd NUMERIC,
    p_actual_cost_dzd NUMERIC DEFAULT NULL,
    p_tx_date DATE DEFAULT NULL
)
RETURNS JSONB AS $$
DECLARE
    v_uid UUID;
    v_date DATE := COALESCE(p_tx_date, (now() AT TIME ZONE 'Africa/Algiers')::DATE);
    v_change NUMERIC;
    v_tx_id UUID;
    v_item pending_change_items%ROWTYPE;
BEGIN
    v_uid := get_session_user_id(p_session_token);
    IF v_uid IS NULL THEN
        RAISE EXCEPTION 'جلسة غير صالحة';
    END IF;
    IF p_withdrawn_dzd IS NULL OR p_withdrawn_dzd <= 0 THEN
        RAISE EXCEPTION 'المبلغ المسحوب يجب أن يكون أكبر من الصفر';
    END IF;
    IF p_actual_cost_dzd IS NOT NULL AND p_actual_cost_dzd < 0 THEN
        RAISE EXCEPTION 'التكلفة الفعلية غير صالحة';
    END IF;

    v_change := CASE
        WHEN p_actual_cost_dzd IS NULL THEN p_withdrawn_dzd
        ELSE GREATEST(0, p_withdrawn_dzd - p_actual_cost_dzd)
    END;

    -- خصم المبلغ المدوّر كاملاً من الصندوق ليطابق الواقع عند الجرد
    INSERT INTO cashbox_transactions (tx_type, amount_dzd, reason, tx_date, created_by)
    VALUES (
        'capital_out',
        p_withdrawn_dzd,
        'سحب لشراء: ' || trim(p_reason) || CASE WHEN p_actual_cost_dzd IS NOT NULL THEN ' (تكلفة ' || p_actual_cost_dzd || ' | باقي ' || v_change || ')' ELSE ' (بانتظار تحديد التكلفة)' END,
        v_date,
        v_uid
    ) RETURNING id INTO v_tx_id;

    INSERT INTO pending_change_items (
        reason, withdrawn_amount_dzd, actual_cost_dzd, change_amount_dzd, status, cashbox_out_tx_id, tx_date, created_by
    ) VALUES (
        trim(p_reason),
        p_withdrawn_dzd,
        p_actual_cost_dzd,
        v_change,
        CASE WHEN p_actual_cost_dzd IS NOT NULL AND v_change <= 0 THEN 'company_expense' ELSE 'pending' END,
        v_tx_id,
        v_date,
        v_uid
    ) RETURNING * INTO v_item;

    RETURN row_to_json(v_item)::jsonb;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- 2. تحديد أو تعديل التكلفة الفعلية بعد العودة من الشراء
CREATE OR REPLACE FUNCTION update_pending_change_cost(
    p_session_token UUID,
    p_item_id UUID,
    p_actual_cost_dzd NUMERIC
)
RETURNS JSONB AS $$
DECLARE
    v_item pending_change_items%ROWTYPE;
    v_change NUMERIC;
BEGIN
    IF NOT is_valid_session(p_session_token) THEN
        RAISE EXCEPTION 'جلسة غير صالحة';
    END IF;
    SELECT * INTO v_item FROM pending_change_items WHERE id = p_item_id;
    IF v_item.id IS NULL THEN
        RAISE EXCEPTION 'السجل غير موجود';
    END IF;
    IF p_actual_cost_dzd < 0 OR p_actual_cost_dzd > v_item.withdrawn_amount_dzd THEN
        RAISE EXCEPTION 'التكلفة الفعلية يجب أن تكون بين 0 والمبلغ المسحوب';
    END IF;

    v_change := v_item.withdrawn_amount_dzd - p_actual_cost_dzd;

    UPDATE pending_change_items
    SET actual_cost_dzd = p_actual_cost_dzd,
        change_amount_dzd = v_change,
        status = CASE WHEN v_change <= 0 THEN 'company_expense' ELSE 'pending' END,
        resolved_at = CASE WHEN v_change <= 0 THEN now() ELSE NULL END
    WHERE id = p_item_id
    RETURNING * INTO v_item;

    RETURN row_to_json(v_item)::jsonb;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- 3. تسوية الصرف المعلّق بضغطة واحدة
CREATE OR REPLACE FUNCTION resolve_pending_change(
    p_session_token UUID,
    p_item_id UUID,
    p_resolution TEXT, -- 'returned_cashbox' | 'personal_debt' | 'company_expense'
    p_note TEXT DEFAULT NULL
)
RETURNS JSONB AS $$
DECLARE
    v_uid UUID;
    v_item pending_change_items%ROWTYPE;
    v_today DATE := (now() AT TIME ZONE 'Africa/Algiers')::DATE;
    v_debt_id UUID;
BEGIN
    v_uid := get_session_user_id(p_session_token);
    IF v_uid IS NULL THEN
        RAISE EXCEPTION 'جلسة غير صالحة';
    END IF;
    IF p_resolution NOT IN ('returned_cashbox', 'personal_debt', 'company_expense') THEN
        RAISE EXCEPTION 'نوع تسوية غير صالح';
    END IF;

    SELECT * INTO v_item FROM pending_change_items WHERE id = p_item_id AND status = 'pending';
    IF v_item.id IS NULL THEN
        RAISE EXCEPTION 'هذا البند غير موجود أو تمت تسويته مسبقاً';
    END IF;

    IF p_resolution = 'returned_cashbox' THEN
        INSERT INTO cashbox_transactions (tx_type, amount_dzd, reason, reference_id, tx_date, created_by)
        VALUES (
            'capital_in',
            v_item.change_amount_dzd,
            'إرجاع باقي صرف: ' || v_item.reason || COALESCE(' — ' || NULLIF(trim(p_note), ''), ''),
            v_item.id,
            v_today,
            v_uid
        );
    ELSIF p_resolution = 'personal_debt' THEN
        -- إضافة الباقي تلقائياً لحساب هشام انا (سحوبات دج) بدون خصم إضافي من الصندوق
        SELECT id INTO v_debt_id
        FROM debts
        WHERE person_name = 'هشام انا (سحوبات دج)' AND currency = 'DZD'
        LIMIT 1;

        IF v_debt_id IS NULL THEN
            SELECT id INTO v_debt_id
            FROM debts
            WHERE person_name ILIKE '%هشام%' AND currency = 'DZD'
            ORDER BY created_at ASC
            LIMIT 1;
        END IF;

        IF v_debt_id IS NOT NULL THEN
            PERFORM add_debt_ledger_entry(
                p_session_token,
                v_debt_id,
                'owed_to_me',
                v_item.change_amount_dzd,
                v_today,
                FALSE,
                'صرف معلّق: ' || v_item.reason || COALESCE(' — ' || NULLIF(trim(p_note), ''), '')
            );
        ELSE
            INSERT INTO debts (person_name, direction, currency, total_amount_dzd, priority_order, notes, created_by)
            VALUES (
                'هشام انا (سحوبات دج)',
                'owed_to_me',
                'DZD',
                v_item.change_amount_dzd,
                3,
                'صرف معلّق: ' || v_item.reason,
                v_uid
            );
        END IF;
    END IF;

    UPDATE pending_change_items
    SET status = p_resolution,
        resolution_note = NULLIF(trim(p_note), ''),
        resolved_at = now()
    WHERE id = v_item.id
    RETURNING * INTO v_item;

    RETURN row_to_json(v_item)::jsonb;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

GRANT EXECUTE ON FUNCTION create_pending_change(UUID, TEXT, NUMERIC, NUMERIC, DATE) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION update_pending_change_cost(UUID, UUID, NUMERIC) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION resolve_pending_change(UUID, UUID, TEXT, TEXT) TO anon, authenticated;
