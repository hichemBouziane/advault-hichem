-- ============================================================================
-- إصلاح عرض واتجاه "الصرف المعلّق" عند تحويل الباقي إلى دين شخصي (personal_debt):
-- 1. تحديث unified_activity_log ليعتمد على entry_direction الحقيقي:
--      'owed_to_me' (أخذت مال / سددت / دين شخصي) = سالب (-) بالأحمر
--      'owed_by_me' (أعطاني مال / دين عليّ)      = موجب (+) بالأخضر
-- 2. تحديث resolve_pending_change بحيث عند اختيار "دين عليّ (نفسي)":
--      يُعدّل سحب شراء السلعة إلى التكلفة الفعلية (مثلاً 26,250 دج)
--      ويُسجّل الباقي (1,250 دج) كسحب دين (-1,250 دج) — دون أي تغيير خاطئ على الصندوق!
-- 3. تصحيح سجل 2026-12-21 (raya7 nachri sal3a + livraison) الحالي فوراً.
-- ============================================================================

-- 1. تحديث عرض السجل الشامل (unified_activity_log)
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

-- 2. تحديث resolve_pending_change ليفصل ثمن شراء السلعة الفعلي عن الباقي المأخوذ كدين شخصي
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
    v_pay_res JSONB;
    v_pay_id UUID;
BEGIN
    v_uid := get_session_user_id(p_session_token);
    IF v_uid IS NULL THEN RAISE EXCEPTION 'جلسة غير صالحة'; END IF;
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
        -- فصل العملية في الصندوق: تعديل حركة الشراء إلى التكلفة الفعلية + تسجيل الباقي كـ debt_out (-)
        -- (المجموع الخارج من الصندوق يبقى مطابقاً تماماً: تكلفة فعلية + باقي = مبلغ مسحوب!)
        IF v_item.cashbox_out_tx_id IS NOT NULL AND v_item.actual_cost_dzd IS NOT NULL AND v_item.actual_cost_dzd > 0 THEN
            DELETE FROM cashbox_transactions WHERE id = v_item.cashbox_out_tx_id;
            INSERT INTO cashbox_transactions (tx_type, amount_dzd, reason, tx_date, created_by)
            VALUES (
                'capital_out',
                v_item.actual_cost_dzd,
                'شراء سلعة (التكلفة الفعلية): ' || v_item.reason,
                v_item.tx_date,
                v_uid
            );
        END IF;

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
            v_pay_res := add_debt_ledger_entry(
                p_session_token,
                v_debt_id,
                'owed_to_me',
                v_item.change_amount_dzd,
                v_today,
                (v_item.cashbox_out_tx_id IS NOT NULL AND v_item.actual_cost_dzd IS NOT NULL AND v_item.actual_cost_dzd > 0),
                'صرف معلّق: ' || v_item.reason || COALESCE(' — ' || NULLIF(trim(p_note), ''), '')
            );
        ELSE
            INSERT INTO debts (person_name, direction, currency, total_amount_dzd, priority_order, notes, created_by)
            VALUES ('هشام انا (سحوبات دج)', 'owed_to_me', 'DZD', v_item.change_amount_dzd, 3, 'صرف معلّق: ' || v_item.reason, v_uid);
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

-- 3. تصحيح سجل الشراء الحالي (raya7 nachri sal3a + livraison):
--    يغيّر حركة الشراء من -27,500 إلى التكلفة الفعلية (-26,250) ويحول +1,250 إلى -1,250
--    مع بقاء مجموع الصندوق مطابقاً تماماً (-26,250 - 1,250 = -27,500)
DO $$
DECLARE
    v_item pending_change_items%ROWTYPE;
    v_dp debt_payments%ROWTYPE;
BEGIN
    SELECT * INTO v_item
    FROM pending_change_items
    WHERE status = 'personal_debt'
      AND withdrawn_amount_dzd = 27500
      AND actual_cost_dzd IS NOT NULL
    ORDER BY created_at DESC
    LIMIT 1;

    IF v_item.id IS NOT NULL AND v_item.cashbox_out_tx_id IS NOT NULL THEN
        IF EXISTS (SELECT 1 FROM cashbox_transactions WHERE id = v_item.cashbox_out_tx_id AND amount_dzd = 27500) THEN
            DELETE FROM cashbox_transactions WHERE id = v_item.cashbox_out_tx_id;
            INSERT INTO cashbox_transactions (tx_type, amount_dzd, reason, tx_date, created_by)
            VALUES (
                'capital_out',
                v_item.actual_cost_dzd,
                'شراء سلعة (التكلفة الفعلية): ' || v_item.reason,
                v_item.tx_date,
                v_item.created_by
            );

            SELECT * INTO v_dp
            FROM debt_payments
            WHERE amount_dzd = v_item.change_amount_dzd
              AND notes ILIKE '%صرف معلّق:%'
              AND affect_cashbox = FALSE
            ORDER BY created_at DESC
            LIMIT 1;

            IF v_dp.id IS NOT NULL THEN
                UPDATE debt_payments
                SET affect_cashbox = TRUE,
                    entry_direction = 'owed_to_me'
                WHERE id = v_dp.id;

                INSERT INTO cashbox_transactions (tx_type, amount_dzd, reason, reference_id, tx_date, created_by)
                VALUES (
                    'debt_out',
                    v_item.change_amount_dzd,
                    'هشام انا (سحوبات دج) — ' || v_dp.notes,
                    v_dp.id,
                    v_dp.payment_date,
                    v_dp.created_by
                );
            END IF;
        END IF;
    END IF;
END $$;

GRANT SELECT ON unified_activity_log TO anon, authenticated;
GRANT EXECUTE ON FUNCTION resolve_pending_change(UUID, UUID, TEXT, TEXT) TO anon, authenticated;
