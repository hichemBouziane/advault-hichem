-- ============================================================================
-- مزامنة دفعات فيسبوك المدفوعة (Paid Transactions) تلقائياً إلى "قضي شوب (حساب $)"
-- 1. إضافة عمود external_tx_id الفريد لمنع أي تكرار نهائياً
-- 2. مطابقة الدفعات القديمة المسجلة يدوياً (نفس المبلغ ±0.05$ وضمن ±3 أيام)
--    وربط رقم Transaction ID بها بدون تكرار!
-- 3. إضافة الدفعات الجديدة فقط كـ 'owed_by_me' (بدون المساس بالصندوق)
-- ============================================================================

ALTER TABLE debt_payments
ADD COLUMN IF NOT EXISTS external_tx_id TEXT;

CREATE UNIQUE INDEX IF NOT EXISTS idx_debt_payments_external_tx_id
ON debt_payments(external_tx_id)
WHERE external_tx_id IS NOT NULL;

CREATE OR REPLACE FUNCTION sync_fb_billing_to_kadi_shop(
    p_session_token UUID,
    p_since_date DATE DEFAULT '2026-11-01'
)
RETURNS JSONB AS $$
DECLARE
    v_uid UUID;
    v_fb_token TEXT;
    v_api_ver TEXT;
    v_debt_id UUID;
    v_acc fb_ad_accounts%ROWTYPE;
    v_act_id TEXT;
    v_url TEXT;
    v_res RECORD;
    v_json JSONB;
    v_row JSONB;
    v_tx_id TEXT;
    v_status TEXT;
    v_tx_date DATE;
    v_amount NUMERIC;
    v_match_id UUID;
    v_added INTEGER := 0;
    v_linked INTEGER := 0;
    v_skipped_dup INTEGER := 0;
    v_skipped_failed INTEGER := 0;
    v_errors TEXT[] := ARRAY[]::TEXT[];
    v_raw_amt NUMERIC;
    v_time_raw TEXT;
BEGIN
    v_uid := get_session_user_id(p_session_token);
    IF v_uid IS NULL THEN
        RAISE EXCEPTION 'جلسة غير صالحة';
    END IF;

    SELECT secret_value INTO v_fb_token FROM app_secrets WHERE secret_key = 'fb_access_token';
    IF v_fb_token IS NULL OR length(trim(v_fb_token)) < 10 THEN
        RETURN jsonb_build_object('ok', FALSE, 'error', 'لم يتم إدخال توكن Facebook API في الإعدادات بعد');
    END IF;

    SELECT id INTO v_debt_id
    FROM debts
    WHERE person_name LIKE '%قضي شوب%' AND currency = 'USDT'
    ORDER BY created_at ASC
    LIMIT 1;

    IF v_debt_id IS NULL THEN
        RETURN jsonb_build_object('ok', FALSE, 'error', 'لم يتم العثور على حساب قضي شوب (حساب $) في جدول الديون');
    END IF;

    SELECT fb_api_version INTO v_api_ver FROM system_settings WHERE id = 1;
    v_api_ver := COALESCE(NULLIF(v_api_ver, ''), 'v21.0');

    BEGIN
        PERFORM http_set_curlopt('CURLOPT_TIMEOUT_MS', '35000');
    EXCEPTION WHEN OTHERS THEN NULL;
    END;

    PERFORM set_config('veralux.manual_ledger_op', '1', true);

    FOR v_acc IN SELECT * FROM fb_ad_accounts WHERE is_active = TRUE
    LOOP
        v_act_id := CASE WHEN v_acc.ad_account_id LIKE 'act_%' THEN v_acc.ad_account_id ELSE 'act_' || v_acc.ad_account_id END;
        -- استخدام نقطة النهاية الرسمية في Meta Graph API v21.0 (لأن /transactions أُلغيت من فيسبوك)
        v_url := 'https://graph.facebook.com/' || v_api_ver || '/' || v_act_id
              || '/activities?fields=event_type,event_time,extra_data,translated_event_type'
              || '&since=' || EXTRACT(EPOCH FROM (p_since_date::TIMESTAMPTZ))::BIGINT::TEXT
              || '&limit=500'
              || '&access_token=' || trim(v_fb_token);

        BEGIN
            SELECT * INTO v_res FROM http_get(v_url);
            v_json := v_res.content::JSONB;

            IF v_json ? 'error' THEN
                v_errors := array_append(v_errors, v_acc.account_name || ': ' || COALESCE(v_json->'error'->>'message', 'خطأ من فيسبوك'));
            ELSIF v_json ? 'data' THEN
                FOR v_row IN SELECT * FROM jsonb_array_elements(v_json->'data')
                LOOP
                    v_status := lower(trim(COALESCE(v_row->>'event_type', '')));

                    -- نأخذ فقط عمليات السحب الناجحة من البطاقة (ad_account_billing_charge)
                    IF v_status = 'ad_account_billing_charge_failed' THEN
                        v_skipped_failed := v_skipped_failed + 1;
                        CONTINUE;
                    END IF;
                    IF v_status <> 'ad_account_billing_charge' THEN
                        CONTINUE;
                    END IF;

                    -- استخراج التاريخ
                    v_time_raw := COALESCE(v_row->>'event_time', '');
                    IF v_time_raw <> '' THEN
                        v_tx_date := (v_time_raw::TIMESTAMPTZ AT TIME ZONE 'Africa/Algiers')::DATE;
                    ELSE
                        v_tx_date := CURRENT_DATE;
                    END IF;

                    IF v_tx_date < p_since_date THEN
                        CONTINUE;
                    END IF;

                    -- استخراج المبلغ ورقم المعاملة من extra_data (JSON string)
                    v_amount := NULL;
                    v_tx_id := '';
                    BEGIN
                        IF v_row->>'extra_data' IS NOT NULL AND v_row->>'extra_data' <> '' THEN
                            DECLARE
                                v_extra JSONB := (v_row->>'extra_data')::JSONB;
                            BEGIN
                                IF v_extra ? 'new_value' AND (v_extra->>'new_value') ~ '^[0-9.]+$' THEN
                                    v_raw_amt := (v_extra->>'new_value')::NUMERIC;
                                    v_amount := ROUND(v_raw_amt / 100.0, 2);
                                END IF;
                                IF v_extra ? 'transaction_id' THEN
                                    v_tx_id := trim(COALESCE(v_extra->>'transaction_id', ''));
                                END IF;
                            END;
                        END IF;
                    EXCEPTION WHEN OTHERS THEN
                        v_amount := NULL;
                    END;

                    IF v_amount IS NULL OR v_amount <= 0 THEN
                        CONTINUE;
                    END IF;

                    -- إذا لم يرجع فيسبوك transaction_id نولّد معرفاً فريداً ثابتاً من (الحساب + الوقت + المبلغ)
                    IF v_tx_id = '' THEN
                        v_tx_id := v_act_id || '_' || v_time_raw || '_' || v_amount::TEXT;
                    END IF;

                    -- 1. إذا كان Transaction ID مربوطاً مسبقاً → تخطَّ مباشرة
                    IF EXISTS (SELECT 1 FROM debt_payments WHERE external_tx_id = v_tx_id) THEN
                        v_skipped_dup := v_skipped_dup + 1;
                        CONTINUE;
                    END IF;

                    -- 2. مطابقة مع دفعة يدوية قديمة (نفس المبلغ ±0.05$ وضمن ±3 أيام) دون تكرار!
                    SELECT dp.id INTO v_match_id
                    FROM debt_payments dp
                    WHERE dp.debt_id = v_debt_id
                      AND dp.external_tx_id IS NULL
                      AND dp.entry_direction = 'owed_by_me'
                      AND ABS(dp.amount_dzd - v_amount) <= 0.05
                      AND ABS(dp.payment_date - v_tx_date) <= 3
                    ORDER BY ABS(dp.payment_date - v_tx_date) ASC, dp.created_at ASC
                    LIMIT 1;

                    IF v_match_id IS NOT NULL THEN
                        UPDATE debt_payments
                        SET external_tx_id = v_tx_id,
                            notes = COALESCE(notes, 'سلفلي دولار') || ' [FB#' || right(v_tx_id, 6) || ']'
                        WHERE id = v_match_id;
                        v_linked := v_linked + 1;
                    ELSE
                        -- 3. دفعة جديدة تماماً → إضافتها كـ owed_by_me داخل قضي شوب ($)
                        INSERT INTO debt_payments (
                            debt_id, amount_dzd, payment_date, affect_cashbox,
                            entry_type, entry_direction, external_tx_id, notes, created_by
                        ) VALUES (
                            v_debt_id, v_amount, v_tx_date, FALSE,
                            'addition', 'owed_by_me', v_tx_id,
                            'فاتورة فيسبوك تلقائية [FB#' || right(v_tx_id, 6) || ']',
                            v_uid
                        );
                        v_added := v_added + 1;
                    END IF;
                END LOOP;
            END IF;
        EXCEPTION WHEN OTHERS THEN
            v_errors := array_append(v_errors, v_acc.account_name || ': ' || SQLERRM);
        END;
    END LOOP;

    PERFORM recalculate_debt_from_ledger(v_debt_id);
    PERFORM set_config('veralux.manual_ledger_op', '0', true);

    RETURN jsonb_build_object(
        'ok', (array_length(v_errors, 1) IS NULL OR v_added > 0 OR v_linked > 0 OR v_skipped_dup > 0),
        'added_new', v_added,
        'linked_existing', v_linked,
        'skipped_already_synced', v_skipped_dup,
        'skipped_failed', v_skipped_failed,
        'errors', to_jsonb(v_errors)
    );
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

ALTER FUNCTION sync_fb_billing_to_kadi_shop(UUID, DATE) SET statement_timeout = '60s';
GRANT EXECUTE ON FUNCTION sync_fb_billing_to_kadi_shop(UUID, DATE) TO anon, authenticated;
