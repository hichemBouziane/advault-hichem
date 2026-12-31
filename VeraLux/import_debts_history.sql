-- ============================================================================
-- ترقية جدول الديون لدعم عملة USDT + استيراد جميع الديون والمخرجات والملاحظات
-- مع الحفاظ التام على رصيد الصندوق الحالي دون أي تغيير (affect_cashbox = FALSE)
-- ============================================================================

-- 1. إضافة عمود العملة (DZD / USDT) لجدول الديون إذا لم يكن موجوداً
ALTER TABLE debts
ADD COLUMN IF NOT EXISTS currency TEXT NOT NULL DEFAULT 'DZD' CHECK (currency IN ('DZD', 'USDT'));

-- 2. تحديث زناد دفعات الديون لتحويل USDT للدينار عند تفعيل التأثير على الصندوق مستقبلاً
CREATE OR REPLACE FUNCTION trg_fn_debt_payments()
RETURNS TRIGGER AS $$
DECLARE
    v_debt debts%ROWTYPE;
    v_tx_type TEXT;
    v_rate NUMERIC := 245;
    v_dzd_amount NUMERIC;
BEGIN
    IF TG_OP = 'INSERT' THEN
        SELECT * INTO v_debt FROM debts WHERE id = NEW.debt_id;
        UPDATE debts
        SET paid_amount_dzd = LEAST(total_amount_dzd, paid_amount_dzd + NEW.amount_dzd)
        WHERE id = NEW.debt_id;

        IF NEW.affect_cashbox THEN
            SELECT COALESCE(usdt_exchange_rate, 245) INTO v_rate FROM system_settings WHERE id = 1;
            v_dzd_amount := CASE WHEN v_debt.currency = 'USDT' THEN ROUND(NEW.amount_dzd * v_rate, 2) ELSE NEW.amount_dzd END;
            v_tx_type := CASE WHEN v_debt.direction = 'owed_by_me' THEN 'debt_out' ELSE 'debt_in' END;
            INSERT INTO cashbox_transactions (tx_type, amount_dzd, reason, reference_id, tx_date, created_by)
            VALUES (
                v_tx_type,
                v_dzd_amount,
                CASE WHEN v_debt.direction = 'owed_by_me'
                     THEN 'سداد دين لـ: ' || v_debt.person_name || ' (' || NEW.amount_dzd || ' ' || v_debt.currency || ')'
                     ELSE 'استرجاع دين من: ' || v_debt.person_name || ' (' || NEW.amount_dzd || ' ' || v_debt.currency || ')' END,
                NEW.id,
                NEW.payment_date,
                NEW.created_by
            );
        END IF;
        RETURN NEW;
    ELSIF TG_OP = 'DELETE' THEN
        UPDATE debts
        SET paid_amount_dzd = GREATEST(0, paid_amount_dzd - OLD.amount_dzd)
        WHERE id = OLD.debt_id;

        DELETE FROM cashbox_transactions WHERE reference_id = OLD.id;
        RETURN OLD;
    END IF;
    RETURN NULL;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- 3. استيراد جميع الديون والدفعات التاريخية بالتفصيل (بدون المساس بالصندوق)
DO $$
DECLARE
    v_id UUID;
BEGIN
    -- 1) نجم الدين (USDT - دين عليّ: 180$ مسدد 100$ متبقي 80$)
    INSERT INTO debts (person_name, direction, currency, total_amount_dzd, priority_order, notes)
    VALUES ('نجم الدين', 'owed_by_me', 'USDT', 180.00, 1, 'خدمة | سلفلي دولار (2026-11-01)')
    RETURNING id INTO v_id;
    INSERT INTO debt_payments (debt_id, amount_dzd, payment_date, affect_cashbox, notes)
    VALUES (v_id, 100.00, '2026-11-01', FALSE, 'سداد جزئي من أصل 180$ - المتبقي 80$');

    -- 2) دراهم بانكا (DZD - دين عليّ: 105,000 دج)
    INSERT INTO debts (person_name, direction, currency, total_amount_dzd, priority_order, notes)
    VALUES ('دراهم بانكا', 'owed_by_me', 'DZD', 105000.00, 2, 'راس مال | investisement (2026-11-19)');

    -- 3) هشام انا - رأس مال USDT (USDT - دين عليّ: 9.46$)
    INSERT INTO debts (person_name, direction, currency, total_amount_dzd, priority_order, notes)
    VALUES ('هشام انا (رأس مال $)', 'owed_by_me', 'USDT', 9.46, 3, 'راس مال | versement usdt ras elmal (2026-11-10)');

    -- 4) قضي شوب - حساب الدولار (USDT - دين لي عنده: صافي متبقي 105.02$)
    INSERT INTO debts (person_name, direction, currency, total_amount_dzd, priority_order, notes)
    VALUES ('قضي شوب (حساب $)', 'owed_to_me', 'USDT', 236.62, 1, 'خدمة | إجمالي versement مرسل: 76.92 (11-22)، 100 (11-26)، 29.85 (12-03)، 29.85 (12-07)')
    RETURNING id INTO v_id;
    INSERT INTO debt_payments (debt_id, amount_dzd, payment_date, affect_cashbox, notes) VALUES
    (v_id, 38.54, '2026-11-06', FALSE, 'سلفلي دولار'),
    (v_id, 24.00, '2026-11-12', FALSE, 'سلفلي دولار'),
    (v_id, 24.00, '2026-11-21', FALSE, 'سلفلي دولار'),
    (v_id, 24.00, '2026-11-23', FALSE, 'سلفلي دولار'),
    (v_id, 21.06, '2026-11-26', FALSE, 'سلفلي دولار');

    -- 5) askim (DZD - دين لي عندها: مسحوب 46,000 دج - مسترجع 40,000 دج - متبقي 6,000 دج)
    INSERT INTO debts (person_name, direction, currency, total_amount_dzd, priority_order, notes)
    VALUES ('askim', 'owed_to_me', 'DZD', 46000.00, 2, 'khadma | 40,000 (madithom l askim 3la jal operation) + 6,000 (bach ma thawadtch vote) بتاريخ 2026-11-19')
    RETURNING id INTO v_id;
    INSERT INTO debt_payments (debt_id, amount_dzd, payment_date, affect_cashbox, notes) VALUES
    (v_id, 10000.00, '2026-11-25', FALSE, '3awad dithom man 3andha bach nakhdem'),
    (v_id, 30000.00, '2026-11-26', FALSE, '3awad dithom man 3andha bach nakhdem');

    -- 6) هشام انا - سحوبات ومصاريف شخصية بالدينار (DZD - إجمالي خارج 25,070 دج، داخل 8,600 دج، متبقي 16,470 دج)
    INSERT INTO debts (person_name, direction, currency, total_amount_dzd, priority_order, notes)
    VALUES ('هشام انا (سحوبات دج)', 'owed_to_me', 'DZD', 25070.00, 3, 'سحوبات من الفائدة ومصاريف: 1000 فووراب + 2000 فيديو + 2500+6000+1000×5 نصرف/موستا + 2000 لبسة + 5350 دار باب الزوار + 1000+1220 بيرمي')
    RETURNING id INTO v_id;
    INSERT INTO debt_payments (debt_id, amount_dzd, payment_date, affect_cashbox, notes) VALUES
    (v_id, 1000.00, '2026-11-08', FALSE, 'خلصت فوور واب (داخل)'),
    (v_id, 2000.00, '2026-11-10', FALSE, 'خلصت لي خدمني الفيديو (داخل)'),
    (v_id, 5600.00, '2026-12-07', FALSE, 'رايح نرد شوي دراهم للشركة من دراهم سبونسور لي نخدمها');

    -- 7) السجلات المسددة بالكامل (للأرشيف والشفافية)
    -- شيخ عمر (9$ مسدد بالكامل)
    INSERT INTO debts (person_name, direction, currency, total_amount_dzd, priority_order, notes)
    VALUES ('شيخ عمر', 'owed_by_me', 'USDT', 9.00, 10, 'خدمة | سلفلي دولار (2026-11-06)')
    RETURNING id INTO v_id;
    INSERT INTO debt_payments (debt_id, amount_dzd, payment_date, affect_cashbox, notes)
    VALUES (v_id, 9.00, '2026-11-06', FALSE, 'مسدد بالكامل');

    -- فاروق خويا (2,600 دج مسدد بالكامل)
    INSERT INTO debts (person_name, direction, currency, total_amount_dzd, priority_order, notes)
    VALUES ('فاروق خويا', 'owed_by_me', 'DZD', 2600.00, 10, 'خدمة | خرجت بايمون فيه دراهمو (2026-11-10)')
    RETURNING id INTO v_id;
    INSERT INTO debt_payments (debt_id, amount_dzd, payment_date, affect_cashbox, notes) VALUES
    (v_id, 2400.00, '2026-11-10', FALSE, 'خرجت بايمون فيه دراهمو'),
    (v_id, 200.00, '2026-11-12', FALSE, 'رجعتلو دراهمو');

    -- قضي شوب - حساب الدينار (أومبالاج 1,740 دج مسدد بالكامل)
    INSERT INTO debts (person_name, direction, currency, total_amount_dzd, priority_order, notes)
    VALUES ('قضي شوب (أومبالاج دج)', 'owed_by_me', 'DZD', 1740.00, 10, 'خدمة | أومبالاج: 120 (11-10)، 270 (11-12)، 480 (11-19)، 90 (11-26)، 270 (11-29)، 360 (12-01)، 150 (12-03)')
    RETURNING id INTO v_id;
    INSERT INTO debt_payments (debt_id, amount_dzd, payment_date, affect_cashbox, notes) VALUES
    (v_id, 20.00, '2026-11-10', FALSE, 'أومبالاج'),
    (v_id, 100.00, '2026-11-12', FALSE, 'أومبالاج'),
    (v_id, 480.00, '2026-11-19', FALSE, 'أومبالاج'),
    (v_id, 1140.00, '2026-12-03', FALSE, 'خلصت اومبالاج');
END $$;
