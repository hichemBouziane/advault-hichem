-- ============================================================================
-- إعادة ترتيب حساب "قضي شوب (حساب $)" إلى 17 حركة واضحة ومنفصلة بالتاريخ
-- بدون أي تعديل على الصندوق أو على باقي الأشخاص
-- الإجمالي المرسل له (owed_to_me / addition): 336.25 USDT (6 دفعات)
-- الإجمالي المستلم منه (payment):             238.06 USDT (11 دفعة)
-- الصافي المتبقي لك عنده (مدان لي):            98.19 USDT
-- ============================================================================

DO $$
DECLARE
    v_debt_id UUID;
BEGIN
    PERFORM set_config('veralux.manual_ledger_op', '1', true);

    -- حذف السجلات القديمة الخاصة بحساب قضي شوب بالدولار فقط (دون لمس حساب الدينار أو الصندوق)
    DELETE FROM debt_payments
    WHERE debt_id IN (
        SELECT id FROM debts
        WHERE person_name LIKE '%قضي شوب%' AND currency = 'USDT'
    );

    DELETE FROM debts
    WHERE person_name LIKE '%قضي شوب%' AND currency = 'USDT';

    -- إنشاء الحساب الموحّد النظيف
    INSERT INTO debts (
        person_name, direction, currency, total_amount_dzd, paid_amount_dzd, priority_order, notes
    ) VALUES (
        'قضي شوب (حساب $)',
        'owed_to_me',
        'USDT',
        336.25,
        238.06,
        1,
        'حساب موحّد معاد ترتيبه (6 دفعات مرسلة = 336.25$ | 11 سلفة مستلمة = 238.06$ | الصافي لك عنده = 98.19$)'
    ) RETURNING id INTO v_debt_id;

    -- 1) كل ما أرسلته له (6 دفعات = 336.25$) — entry_type = 'addition'
    INSERT INTO debt_payments (debt_id, amount_dzd, payment_date, affect_cashbox, entry_type, notes) VALUES
    (v_debt_id, 76.92,  '2026-11-22', FALSE, 'addition', 'versement'),
    (v_debt_id, 100.00, '2026-11-26', FALSE, 'addition', 'versement'),
    (v_debt_id, 29.85,  '2026-12-03', FALSE, 'addition', 'versement'),
    (v_debt_id, 29.85,  '2026-12-07', FALSE, 'addition', 'versement'),
    (v_debt_id, 40.59,  '2026-12-19', FALSE, 'addition', 'chrit usdt (11,000 دج)'),
    (v_debt_id, 59.04,  '2026-12-20', FALSE, 'addition', 'radit draham usdt');

    -- 2) كل ما أعطاك إياه / دفعه عنك (11 سلفة = 238.06$) — entry_type = 'payment'
    INSERT INTO debt_payments (debt_id, amount_dzd, payment_date, affect_cashbox, entry_type, notes) VALUES
    (v_debt_id, 38.54, '2026-11-06', FALSE, 'payment', 'سلفلي دولار'),
    (v_debt_id, 24.00, '2026-11-12', FALSE, 'payment', 'سلفلي دولار'),
    (v_debt_id, 24.00, '2026-11-21', FALSE, 'payment', 'سلفلي دولار'),
    (v_debt_id, 24.00, '2026-11-23', FALSE, 'payment', 'سلفلي دولار'),
    (v_debt_id, 21.06, '2026-11-26', FALSE, 'payment', 'سلفلي دولار'),
    (v_debt_id, 24.00, '2026-11-28', FALSE, 'payment', 'سلفلي دولار (مقاصة 12/12)'),
    (v_debt_id, 32.32, '2026-12-02', FALSE, 'payment', 'سلفلي دولار (مقاصة 12/12)'),
    (v_debt_id, 4.50,  '2026-12-07', FALSE, 'payment', 'سلفلي دولار (مقاصة 12/12)'),
    (v_debt_id, 31.50, '2026-12-07', FALSE, 'payment', 'سلفلي دولار 2eme (مقاصة 12/12)'),
    (v_debt_id, 4.26,  '2026-12-14', FALSE, 'payment', 'khalast foorweb'),
    (v_debt_id, 9.88,  '2026-12-19', FALSE, 'payment', 'خلصت جيميناي لاخطرش راني نطور في المنصة');

    PERFORM set_config('veralux.manual_ledger_op', '0', true);
END $$;

-- للتحقق الفوري من النتيجة
SELECT person_name, direction, currency, total_amount_dzd, paid_amount_dzd, remaining_amount_dzd, status
FROM debts
WHERE person_name = 'قضي شوب (حساب $)';
