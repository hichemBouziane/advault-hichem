-- ============================================================================
-- إصلاح حسابي "askim" و "هشام انا (سحوبات دج)" بإضافة صفوف الأرشيف الأصلية
-- التي كانت محفوظة كإجمالي فقط داخل debts.total_amount_dzd قبل تشغيل دالة إعادة الحساب
-- بدون المساس بالصندوق أو بحساب قضي شوب أو بأي حركات جديدة بعد 2026-12-07
-- ============================================================================

DO $$
DECLARE
    v_askim_id UUID;
    v_hichem_id UUID;
BEGIN
    PERFORM set_config('veralux.manual_ledger_op', '1', true);

    -- 1) إصلاح حساب askim (DZD): إضافة السحبين الأصليين (40,000 + 6,000 = 46,000 owed_to_me)
    SELECT id INTO v_askim_id
    FROM debts
    WHERE person_name = 'askim' AND currency = 'DZD'
    LIMIT 1;

    IF v_askim_id IS NOT NULL THEN
        -- إضافة الصفين الناقصين فقط إن لم يكونا موجودين مسبقاً
        IF NOT EXISTS (
            SELECT 1 FROM debt_payments
            WHERE debt_id = v_askim_id AND amount_dzd = 40000 AND notes ILIKE '%operation%'
        ) THEN
            INSERT INTO debt_payments (debt_id, amount_dzd, payment_date, affect_cashbox, entry_type, entry_direction, notes)
            VALUES (v_askim_id, 40000.00, '2026-11-19', FALSE, 'payment', 'owed_to_me', 'madithom l askim 3la jal operation');
        END IF;

        IF NOT EXISTS (
            SELECT 1 FROM debt_payments
            WHERE debt_id = v_askim_id AND amount_dzd = 6000 AND notes ILIKE '%vote%'
        ) THEN
            INSERT INTO debt_payments (debt_id, amount_dzd, payment_date, affect_cashbox, entry_type, entry_direction, notes)
            VALUES (v_askim_id, 6000.00, '2026-11-19', FALSE, 'payment', 'owed_to_me', 'madithom l askim bach ma thawadtch vote');
        END IF;

        -- التأكد أن الإرجاعين (10,000 و 30,000) باتجاه owed_by_me
        UPDATE debt_payments
        SET entry_direction = 'owed_by_me', entry_type = 'addition'
        WHERE debt_id = v_askim_id AND notes ILIKE '%3awad dithom%';

        PERFORM recalculate_debt_from_ledger(v_askim_id);
    END IF;

    -- 2) إصلاح حساب هشام انا (سحوبات دج): إضافة صفوف الأرشيف الأصلية (25,070 owed_to_me)
    SELECT id INTO v_hichem_id
    FROM debts
    WHERE person_name = 'هشام انا (سحوبات دج)' AND currency = 'DZD'
    LIMIT 1;

    IF v_hichem_id IS NOT NULL THEN
        IF NOT EXISTS (
            SELECT 1 FROM debt_payments
            WHERE debt_id = v_hichem_id AND notes = 'dite bach nadi dar bab zouar'
        ) THEN
            INSERT INTO debt_payments (debt_id, amount_dzd, payment_date, affect_cashbox, entry_type, entry_direction, notes) VALUES
            (v_hichem_id, 1000.00, '2026-11-08', FALSE, 'payment', 'owed_to_me', 'خلصت فوور واب'),
            (v_hichem_id, 2000.00, '2026-11-10', FALSE, 'payment', 'owed_to_me', 'خلصت لي خدمني الفيديو'),
            (v_hichem_id, 2500.00, '2026-11-14', FALSE, 'payment', 'owed_to_me', 'dite man fayda bach nasref'),
            (v_hichem_id, 6000.00, '2026-11-14', FALSE, 'payment', 'owed_to_me', 'dite man fayda bach nhawad mosta'),
            (v_hichem_id, 2000.00, '2026-11-19', FALSE, 'payment', 'owed_to_me', 'chrit bihom l sadja labsa'),
            (v_hichem_id, 1000.00, '2026-11-22', FALSE, 'payment', 'owed_to_me', 'dite man fayda bach nasref'),
            (v_hichem_id, 1000.00, '2026-11-23', FALSE, 'payment', 'owed_to_me', 'dite man fayda bach nasref'),
            (v_hichem_id, 1000.00, '2026-11-25', FALSE, 'payment', 'owed_to_me', 'dite man fayda bach nasref'),
            (v_hichem_id, 1000.00, '2026-11-27', FALSE, 'payment', 'owed_to_me', 'dite man fayda bach nasref'),
            (v_hichem_id, 5350.00, '2026-11-28', FALSE, 'payment', 'owed_to_me', 'dite bach nadi dar bab zouar'),
            (v_hichem_id, 1000.00, '2026-11-29', FALSE, 'payment', 'owed_to_me', 'khalast biha examen ta3 permis'),
            (v_hichem_id, 1220.00, '2026-11-30', FALSE, 'payment', 'owed_to_me', 'tslft ki nkhles nrodha bch nrkeb permis w nchri tembre');
        END IF;

        -- التأكد أن الإرجاعات الثلاثة القديمة باتجاه owed_by_me
        UPDATE debt_payments
        SET entry_direction = 'owed_by_me', entry_type = 'addition'
        WHERE debt_id = v_hichem_id
          AND payment_date <= '2026-12-07'
          AND (notes ILIKE '%(داخل)%' OR notes ILIKE '%رايح نرد%');

        PERFORM recalculate_debt_from_ledger(v_hichem_id);
    END IF;

    PERFORM set_config('veralux.manual_ledger_op', '0', true);
END $$;

-- عرض النتيجة النهائية لجميع الحسابات
SELECT person_name, direction, currency, total_amount_dzd, paid_amount_dzd, remaining_amount_dzd, status
FROM debts
ORDER BY direction ASC, priority_order ASC;
