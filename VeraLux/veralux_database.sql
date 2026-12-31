-- ============================================================================
-- VeraLux ERP & Financial Intelligence System - Complete Supabase PostgreSQL Schema
-- ============================================================================
-- قواعد الأمان المطبقة:
-- 1. تفعيل Row Level Security (RLS) على جميع الجداول ومنع أي قراءة عامة بدون x-session-token.
-- 2. عزل الأسرار (Facebook Token / Gemini API Key) داخل جدول app_secrets المحظور قراءته من المتصفح.
-- 3. تنفيذ جميع العمليات الحسابية والمالية (الصندوق، الديون، المخزون، الأرباح) عبر SQL Triggers و RPCs.
-- 4. تنفيذ استدعاءات Facebook Marketing API و Gemini AI API من السيرفر مباشرة عبر مكتبة http.
-- ============================================================================

-- 1. تفعيل الإضافات المطلوبة
CREATE EXTENSION IF NOT EXISTS pgcrypto;
CREATE EXTENSION IF NOT EXISTS http;

-- ============================================================================
-- 2. الجداول الأساسية للنظام (Core Tables)
-- ============================================================================

-- أ. جدول المستخدمين (مبني ليدعم تعدد الحسابات والصلاحيات مستقبلاً، بدون صفحة تسجيل مفتوحة)
CREATE TABLE IF NOT EXISTS users (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    username TEXT UNIQUE NOT NULL,
    full_name TEXT NOT NULL,
    password_hash TEXT NOT NULL,
    role TEXT NOT NULL DEFAULT 'admin' CHECK (role IN ('admin', 'manager', 'warehouse', 'viewer')),
    is_active BOOLEAN NOT NULL DEFAULT TRUE,
    session_token UUID,
    last_login_at TIMESTAMPTZ,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- ب. جدول الإعدادات العامة الديناميكية (تُعدل من الواجهة بدون لمس الكود)
CREATE TABLE IF NOT EXISTS system_settings (
    id INTEGER PRIMARY KEY DEFAULT 1 CHECK (id = 1),
    company_name TEXT NOT NULL DEFAULT 'VeraLux',
    usdt_exchange_rate NUMERIC(12, 2) NOT NULL DEFAULT 245.00,
    default_packaging_fee_dzd NUMERIC(12, 2) NOT NULL DEFAULT 50.00,
    default_confirmation_fee_dzd NUMERIC(12, 2) NOT NULL DEFAULT 100.00,
    delivery_delay_alert_days INTEGER NOT NULL DEFAULT 5,
    low_profit_margin_pct NUMERIC(6, 2) NOT NULL DEFAULT 12.00,
    cashbox_morning_hour INTEGER NOT NULL DEFAULT 8,
    cashbox_evening_hour INTEGER NOT NULL DEFAULT 19,
    gemini_model TEXT NOT NULL DEFAULT 'gemini-2.5-flash',
    fb_api_version TEXT NOT NULL DEFAULT 'v21.0',
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- سجل تغييرات سعر صرف USDT كل مرة يتم الشراء فيها
CREATE TABLE IF NOT EXISTS usdt_rate_history (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    rate_dzd NUMERIC(12, 2) NOT NULL CHECK (rate_dzd > 0),
    usdt_bought_amount NUMERIC(12, 2) DEFAULT 0,
    notes TEXT,
    created_by UUID REFERENCES users(id),
    created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- ج. جدول الأسرار المشفر (ممنوع قراءته مباشرة من REST API نهائياً)
CREATE TABLE IF NOT EXISTS app_secrets (
    secret_key TEXT PRIMARY KEY,
    secret_value TEXT NOT NULL,
    updated_by UUID REFERENCES users(id),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- د. جدول الحسابات الإعلانية لفيسبوك (ديناميكي: يدعم حساب واحد أو عدة حسابات مستقبلاً)
CREATE TABLE IF NOT EXISTS fb_ad_accounts (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    account_name TEXT NOT NULL,
    ad_account_id TEXT UNIQUE NOT NULL,
    is_active BOOLEAN NOT NULL DEFAULT TRUE,
    last_synced_at TIMESTAMPTZ,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- هـ. جدول المنتجات والمستودع البسيط
CREATE TABLE IF NOT EXISTS products (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    ugs TEXT UNIQUE NOT NULL,
    name TEXT NOT NULL,
    aliases TEXT DEFAULT '',
    cost_price_dzd NUMERIC(12, 2) NOT NULL DEFAULT 0 CHECK (cost_price_dzd >= 0),
    selling_price_dzd NUMERIC(12, 2) NOT NULL DEFAULT 0 CHECK (selling_price_dzd >= 0),
    selling_price_with_delivery_dzd NUMERIC(12, 2) NOT NULL DEFAULT 0 CHECK (selling_price_with_delivery_dzd >= 0),
    confirmation_fee_dzd NUMERIC(12, 2) NOT NULL DEFAULT 100 CHECK (confirmation_fee_dzd >= 0),
    packaging_fee_dzd NUMERIC(12, 2) NOT NULL DEFAULT 50 CHECK (packaging_fee_dzd >= 0),
    min_stock_alert INTEGER NOT NULL DEFAULT 10,
    stock_in_warehouse INTEGER NOT NULL DEFAULT 0,
    stock_out_with_delivery INTEGER NOT NULL DEFAULT 0,
    is_active BOOLEAN NOT NULL DEFAULT TRUE,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- و. جدول حركات المستودع البسيطة (إدخال، إخراج يومي للتوصيل، مرتجع روتور، تسوية)
CREATE TABLE IF NOT EXISTS warehouse_movements (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    product_id UUID NOT NULL REFERENCES products(id) ON DELETE CASCADE,
    movement_type TEXT NOT NULL CHECK (movement_type IN ('in', 'out_delivery', 'return_in', 'adjustment')),
    quantity INTEGER NOT NULL CHECK (quantity <> 0),
    unit_cost_dzd NUMERIC(12, 2) DEFAULT 0,
    movement_date DATE NOT NULL DEFAULT CURRENT_DATE,
    notes TEXT,
    created_by UUID REFERENCES users(id),
    created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- ز. جدول بيانات إعلانات فيسبوك المخزنة في القاعدة (من السيرفر عبر API)
CREATE TABLE IF NOT EXISTS fb_ads_insights (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    ad_account_id TEXT NOT NULL,
    campaign_id TEXT,
    campaign_name TEXT,
    adset_id TEXT,
    adset_name TEXT,
    ad_id TEXT NOT NULL,
    ad_name TEXT,
    insight_date DATE NOT NULL,
    spend_usd NUMERIC(12, 4) NOT NULL DEFAULT 0,
    impressions BIGINT NOT NULL DEFAULT 0,
    clicks BIGINT NOT NULL DEFAULT 0,
    ctr NUMERIC(8, 4) NOT NULL DEFAULT 0,
    cpc NUMERIC(10, 4) NOT NULL DEFAULT 0,
    results INTEGER NOT NULL DEFAULT 0,
    product_id UUID REFERENCES products(id) ON DELETE SET NULL,
    ugs_matched TEXT,
    synced_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    UNIQUE (ad_id, insight_date)
);

-- ح. جدول دفعات استخراج المال من شركة التوصيل (ملفات Excel)
CREATE TABLE IF NOT EXISTS payout_batches (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    delivery_company TEXT NOT NULL DEFAULT 'ECOTRACK',
    payout_date DATE NOT NULL,
    file_name TEXT,
    total_orders INTEGER NOT NULL DEFAULT 0,
    total_gross_dzd NUMERIC(14, 2) NOT NULL DEFAULT 0,
    total_delivery_fees_dzd NUMERIC(14, 2) NOT NULL DEFAULT 0,
    total_net_recouvert_dzd NUMERIC(14, 2) NOT NULL DEFAULT 0,
    total_packaging_dzd NUMERIC(14, 2) NOT NULL DEFAULT 0,
    total_confirmation_dzd NUMERIC(14, 2) NOT NULL DEFAULT 0,
    total_product_cost_dzd NUMERIC(14, 2) NOT NULL DEFAULT 0,
    net_profit_dzd NUMERIC(14, 2) NOT NULL DEFAULT 0,
    added_to_cashbox BOOLEAN NOT NULL DEFAULT TRUE,
    notes TEXT,
    created_by UUID REFERENCES users(id),
    created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- ط. جدول تفاصيل الطلبيات داخل كل دفعة استخراج إكسال
CREATE TABLE IF NOT EXISTS payout_items (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    batch_id UUID NOT NULL REFERENCES payout_batches(id) ON DELETE CASCADE,
    tracking_code TEXT UNIQUE NOT NULL,
    reference TEXT,
    customer_name TEXT,
    phone TEXT,
    wilaya TEXT,
    commune TEXT,
    raw_products_text TEXT,
    product_id UUID REFERENCES products(id) ON DELETE SET NULL,
    quantity INTEGER NOT NULL DEFAULT 1 CHECK (quantity > 0),
    gross_amount_dzd NUMERIC(12, 2) NOT NULL DEFAULT 0,
    delivery_fee_dzd NUMERIC(12, 2) NOT NULL DEFAULT 0,
    service_fees_dzd NUMERIC(12, 2) NOT NULL DEFAULT 0,
    net_recouvert_dzd NUMERIC(12, 2) NOT NULL DEFAULT 0,
    unit_cost_dzd NUMERIC(12, 2) NOT NULL DEFAULT 0,
    packaging_fee_dzd NUMERIC(12, 2) NOT NULL DEFAULT 0,
    confirmation_fee_dzd NUMERIC(12, 2) NOT NULL DEFAULT 0,
    item_net_profit_dzd NUMERIC(12, 2) NOT NULL DEFAULT 0,
    delivered_at TIMESTAMPTZ,
    encaisse_at TIMESTAMPTZ,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- ي. جدول الديون (عليّ =owed_by_me، لي عند الناس =owed_to_me) مع دعم العملة DZD أو USDT
CREATE TABLE IF NOT EXISTS debts (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    person_name TEXT NOT NULL,
    phone TEXT,
    direction TEXT NOT NULL CHECK (direction IN ('owed_by_me', 'owed_to_me')),
    currency TEXT NOT NULL DEFAULT 'DZD' CHECK (currency IN ('DZD', 'USDT')),
    total_amount_dzd NUMERIC(14, 2) NOT NULL CHECK (total_amount_dzd > 0),
    paid_amount_dzd NUMERIC(14, 2) NOT NULL DEFAULT 0 CHECK (paid_amount_dzd >= 0),
    remaining_amount_dzd NUMERIC(14, 2) NOT NULL DEFAULT 0,
    priority_order INTEGER NOT NULL DEFAULT 1,
    due_date DATE,
    status TEXT NOT NULL DEFAULT 'unpaid' CHECK (status IN ('unpaid', 'partial', 'paid')),
    notes TEXT,
    created_by UUID REFERENCES users(id),
    created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- ك. جدول دفعات سداد الديون
CREATE TABLE IF NOT EXISTS debt_payments (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    debt_id UUID NOT NULL REFERENCES debts(id) ON DELETE CASCADE,
    amount_dzd NUMERIC(14, 2) NOT NULL CHECK (amount_dzd > 0),
    payment_date DATE NOT NULL DEFAULT CURRENT_DATE,
    affect_cashbox BOOLEAN NOT NULL DEFAULT TRUE,
    notes TEXT,
    created_by UUID REFERENCES users(id),
    created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- ل. جدول رصيد الصندوق بالعملة المحلية (الدينار الجزائري)
CREATE TABLE IF NOT EXISTS cashbox_state (
    id INTEGER PRIMARY KEY DEFAULT 1 CHECK (id = 1),
    current_balance_dzd NUMERIC(14, 2) NOT NULL DEFAULT 0,
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- م. جدول حركات الصندوق (المصدر الوحيد لتحديث رصيد الصندوق عبر Triggers)
CREATE TABLE IF NOT EXISTS cashbox_transactions (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    tx_type TEXT NOT NULL CHECK (tx_type IN (
        'income_payout',
        'expense_daily',
        'debt_in',
        'debt_out',
        'capital_in',
        'capital_out',
        'adjustment_surplus',
        'adjustment_deficit'
    )),
    amount_dzd NUMERIC(14, 2) NOT NULL CHECK (amount_dzd > 0),
    signed_amount_dzd NUMERIC(14, 2) NOT NULL DEFAULT 0,
    reason TEXT NOT NULL,
    reference_id UUID,
    tx_date DATE NOT NULL DEFAULT CURRENT_DATE,
    created_by UUID REFERENCES users(id),
    created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- ن. جدول جرد الصندوق اليومي (مرة صباحاً ومرة ليلاً)
CREATE TABLE IF NOT EXISTS cashbox_audit_logs (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    audit_date DATE NOT NULL DEFAULT CURRENT_DATE,
    period TEXT NOT NULL CHECK (period IN ('morning', 'evening')),
    system_balance_dzd NUMERIC(14, 2) NOT NULL,
    actual_counted_dzd NUMERIC(14, 2) NOT NULL,
    difference_dzd NUMERIC(14, 2) NOT NULL,
    deficit_reason TEXT,
    auto_adjusted BOOLEAN NOT NULL DEFAULT FALSE,
    created_by UUID REFERENCES users(id),
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    UNIQUE (audit_date, period)
);

-- س. جدول سجل تحليلات الذكاء الاصطناعي (Gemini AI)
CREATE TABLE IF NOT EXISTS ai_insights_logs (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    analysis_type TEXT NOT NULL DEFAULT 'general',
    user_question TEXT,
    snapshot_json JSONB,
    ai_response TEXT NOT NULL,
    created_by UUID REFERENCES users(id),
    created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- إنشاء فهارس لتحسين الأداء
CREATE INDEX IF NOT EXISTS idx_fb_ads_date ON fb_ads_insights(insight_date DESC);
CREATE INDEX IF NOT EXISTS idx_fb_ads_product ON fb_ads_insights(product_id);
CREATE INDEX IF NOT EXISTS idx_warehouse_mov_prod ON warehouse_movements(product_id, movement_date DESC);
CREATE INDEX IF NOT EXISTS idx_payout_items_batch ON payout_items(batch_id);
CREATE INDEX IF NOT EXISTS idx_payout_batches_date ON payout_batches(payout_date DESC);
CREATE INDEX IF NOT EXISTS idx_cashbox_tx_date ON cashbox_transactions(tx_date DESC);
CREATE INDEX IF NOT EXISTS idx_debts_dir_status ON debts(direction, status, priority_order);

-- ============================================================================
-- 3. دوال الأمان والتحقق من الجلسة (Authentication & Session Helpers)
-- ============================================================================

CREATE OR REPLACE FUNCTION get_header_session_token()
RETURNS UUID AS $$
DECLARE
    v_headers_raw TEXT;
    v_raw TEXT;
BEGIN
    v_headers_raw := current_setting('request.headers', true);
    IF v_headers_raw IS NOT NULL AND v_headers_raw <> '' THEN
        SELECT value INTO v_raw
        FROM jsonb_each_text(v_headers_raw::jsonb)
        WHERE lower(key) = 'x-session-token'
        LIMIT 1;
    END IF;

    IF v_raw IS NULL OR v_raw = '' THEN
        v_raw := current_setting('request.header.x-session-token', true);
    END IF;

    IF v_raw IS NULL OR trim(v_raw) = '' THEN
        RETURN NULL;
    END IF;
    v_raw := trim(v_raw);
    IF v_raw !~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$' THEN
        RETURN NULL;
    END IF;
    RETURN v_raw::UUID;
EXCEPTION WHEN OTHERS THEN
    RETURN NULL;
END;
$$ LANGUAGE plpgsql STABLE SECURITY DEFINER;

CREATE OR REPLACE FUNCTION get_session_user_id(p_token UUID DEFAULT NULL)
RETURNS UUID AS $$
DECLARE
    v_tok UUID;
    v_uid UUID;
BEGIN
    v_tok := COALESCE(p_token, get_header_session_token());
    IF v_tok IS NULL THEN
        RETURN NULL;
    END IF;
    SELECT id INTO v_uid
    FROM users
    WHERE session_token = v_tok AND is_active = TRUE;
    RETURN v_uid;
END;
$$ LANGUAGE plpgsql STABLE SECURITY DEFINER;

CREATE OR REPLACE FUNCTION is_valid_session(p_token UUID DEFAULT NULL)
RETURNS BOOLEAN AS $$
BEGIN
    RETURN get_session_user_id(p_token) IS NOT NULL;
END;
$$ LANGUAGE plpgsql STABLE SECURITY DEFINER;

CREATE OR REPLACE FUNCTION is_admin_session(p_token UUID DEFAULT NULL)
RETURNS BOOLEAN AS $$
DECLARE
    v_tok UUID;
BEGIN
    v_tok := COALESCE(p_token, get_header_session_token());
    IF v_tok IS NULL THEN
        RETURN FALSE;
    END IF;
    RETURN EXISTS (
        SELECT 1 FROM users
        WHERE session_token = v_tok
          AND is_active = TRUE
          AND role = 'admin'
    );
END;
$$ LANGUAGE plpgsql STABLE SECURITY DEFINER;

-- دالة تسجيل الدخول الآمنة (لا تُرجع كلمات المرور أبداً وتولد توكن جلسة جديد)
CREATE OR REPLACE FUNCTION verify_user_login(
    p_username TEXT,
    p_password TEXT
)
RETURNS TABLE (
    id UUID,
    username TEXT,
    full_name TEXT,
    role TEXT,
    session_token UUID
) AS $$
DECLARE
    v_user users%ROWTYPE;
    v_new_token UUID;
BEGIN
    SELECT * INTO v_user
    FROM users u
    WHERE lower(u.username) = lower(trim(p_username))
      AND u.is_active = TRUE
      AND u.password_hash = crypt(p_password, u.password_hash);

    IF v_user.id IS NULL THEN
        RETURN;
    END IF;

    v_new_token := gen_random_uuid();

    UPDATE users
    SET session_token = v_new_token,
        last_login_at = now()
    WHERE users.id = v_user.id;

    RETURN QUERY
    SELECT v_user.id, v_user.username, v_user.full_name, v_user.role, v_new_token;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- دالة التحقق الفوري من الجلسة والرتبة من السيرفر عند تحميل الـ DOM
CREATE OR REPLACE FUNCTION verify_session_role(
    p_session_token UUID,
    p_allowed_roles TEXT[] DEFAULT ARRAY['admin', 'manager', 'warehouse', 'viewer']
)
RETURNS TABLE (
    valid BOOLEAN,
    user_id UUID,
    username TEXT,
    full_name TEXT,
    role TEXT
) AS $$
DECLARE
    v_user users%ROWTYPE;
BEGIN
    IF p_session_token IS NULL THEN
        RETURN QUERY SELECT FALSE, NULL::UUID, NULL::TEXT, NULL::TEXT, NULL::TEXT;
        RETURN;
    END IF;

    SELECT * INTO v_user
    FROM users u
    WHERE u.session_token = p_session_token
      AND u.is_active = TRUE;

    IF v_user.id IS NULL OR NOT (v_user.role = ANY(p_allowed_roles)) THEN
        RETURN QUERY SELECT FALSE, NULL::UUID, NULL::TEXT, NULL::TEXT, NULL::TEXT;
        RETURN;
    END IF;

    RETURN QUERY SELECT TRUE, v_user.id, v_user.username, v_user.full_name, v_user.role;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- دالة فحص الاتصال الحي بقاعدة البيانات (للمراقب المستمر بدون كاش)
CREATE OR REPLACE FUNCTION ping_db()
RETURNS TIMESTAMPTZ AS $$
BEGIN
    RETURN now();
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- دالة إضافة دين أو دمجه/مقاصته تلقائياً مع دين مفتوح لنفس الشخص ونفس العملة
CREATE OR REPLACE FUNCTION add_or_merge_debt(
    p_session_token UUID,
    p_person_name TEXT,
    p_direction TEXT,
    p_currency TEXT,
    p_amount NUMERIC,
    p_priority INTEGER DEFAULT 1,
    p_phone TEXT DEFAULT NULL,
    p_due_date DATE DEFAULT NULL,
    p_notes TEXT DEFAULT NULL
)
RETURNS JSONB AS $$
DECLARE
    v_uid UUID;
    v_existing debts%ROWTYPE;
    v_excess NUMERIC;
    v_note_line TEXT;
    v_today DATE := (now() AT TIME ZONE 'Africa/Algiers')::DATE;
BEGIN
    v_uid := get_session_user_id(p_session_token);
    IF v_uid IS NULL THEN
        RAISE EXCEPTION 'جلسة غير صالحة';
    END IF;
    IF p_amount IS NULL OR p_amount <= 0 THEN
        RAISE EXCEPTION 'المبلغ يجب أن يكون أكبر من الصفر';
    END IF;

    v_note_line := COALESCE(NULLIF(trim(p_notes), ''), 'إضافة رصيد (' || v_today::TEXT || ')');

    -- البحث عن دين مفتوح لنفس الشخص ونفس العملة
    SELECT * INTO v_existing
    FROM debts
    WHERE lower(trim(person_name)) = lower(trim(p_person_name))
      AND currency = p_currency
      AND status <> 'paid'
    ORDER BY created_at ASC
    LIMIT 1;

    IF v_existing.id IS NULL THEN
        INSERT INTO debts (
            person_name, direction, currency, total_amount_dzd, priority_order, phone, due_date, notes, created_by
        ) VALUES (
            trim(p_person_name), p_direction, p_currency, p_amount, COALESCE(p_priority, 1), p_phone, p_due_date, p_notes, v_uid
        ) RETURNING * INTO v_existing;

        RETURN jsonb_build_object('action', 'created', 'debt_id', v_existing.id, 'remaining', v_existing.remaining_amount_dzd);
    END IF;

    -- نفس الاتجاه: نضيف المبلغ لإجمالي الدين المفتوح
    IF v_existing.direction = p_direction THEN
        UPDATE debts
        SET total_amount_dzd = total_amount_dzd + p_amount,
            phone = COALESCE(NULLIF(trim(p_phone), ''), phone),
            due_date = COALESCE(p_due_date, due_date),
            notes = CASE
                WHEN notes IS NULL OR notes = '' THEN v_note_line || ' (+' || p_amount || ')'
                ELSE notes || ' | ' || v_note_line || ' (+' || p_amount || ')'
            END
        WHERE id = v_existing.id
        RETURNING * INTO v_existing;

        RETURN jsonb_build_object('action', 'merged_same', 'debt_id', v_existing.id, 'remaining', v_existing.remaining_amount_dzd);
    END IF;

    -- اتجاه معاكس: مقاصة تلقائية (خصم من الدين المفتوح، وإن زاد يُفتح الباقي بالاتجاه المعاكس)
    IF p_amount <= v_existing.remaining_amount_dzd THEN
        INSERT INTO debt_payments (debt_id, amount_dzd, payment_date, affect_cashbox, notes, created_by)
        VALUES (v_existing.id, p_amount, v_today, FALSE, 'مقاصة تلقائية: ' || v_note_line, v_uid);

        SELECT * INTO v_existing FROM debts WHERE id = v_existing.id;
        RETURN jsonb_build_object('action', 'netted', 'debt_id', v_existing.id, 'remaining', v_existing.remaining_amount_dzd);
    ELSE
        v_excess := p_amount - v_existing.remaining_amount_dzd;
        INSERT INTO debt_payments (debt_id, amount_dzd, payment_date, affect_cashbox, notes, created_by)
        VALUES (v_existing.id, v_existing.remaining_amount_dzd, v_today, FALSE, 'تصفية ومقاصة: ' || v_note_line, v_uid);

        INSERT INTO debts (
            person_name, direction, currency, total_amount_dzd, priority_order, phone, due_date, notes, created_by
        ) VALUES (
            trim(p_person_name), p_direction, p_currency, v_excess, COALESCE(p_priority, 1), p_phone, p_due_date,
            'فائض بعد المقاصة: ' || v_note_line, v_uid
        ) RETURNING * INTO v_existing;

        RETURN jsonb_build_object('action', 'flipped', 'debt_id', v_existing.id, 'remaining', v_existing.remaining_amount_dzd);
    END IF;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- دالة قائمة المستخدمين للمدير بدون إرجاع كلمات المرور أو التوكنات
CREATE OR REPLACE FUNCTION list_users(p_session_token UUID)
RETURNS TABLE (
    id UUID,
    username TEXT,
    full_name TEXT,
    role TEXT,
    is_active BOOLEAN,
    last_login_at TIMESTAMPTZ,
    created_at TIMESTAMPTZ
) AS $$
BEGIN
    IF NOT is_admin_session(p_session_token) THEN
        RAISE EXCEPTION 'مخصص للمدير فقط';
    END IF;
    RETURN QUERY
    SELECT u.id, u.username, u.full_name, u.role, u.is_active, u.last_login_at, u.created_at
    FROM users u
    ORDER BY u.created_at ASC;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

CREATE OR REPLACE FUNCTION toggle_user_status(
    p_session_token UUID,
    p_target_user_id UUID,
    p_is_active BOOLEAN
)
RETURNS BOOLEAN AS $$
DECLARE
    v_me UUID;
BEGIN
    IF NOT is_admin_session(p_session_token) THEN
        RAISE EXCEPTION 'مخصص للمدير فقط';
    END IF;
    v_me := get_session_user_id(p_session_token);
    IF v_me = p_target_user_id AND NOT p_is_active THEN
        RAISE EXCEPTION 'لا يمكنك تعطيل حسابك الحالي';
    END IF;
    UPDATE users SET is_active = p_is_active, session_token = CASE WHEN NOT p_is_active THEN NULL ELSE session_token END
    WHERE id = p_target_user_id;
    RETURN TRUE;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- دالة فحص أرقام التتبع المكررة قبل حفظ ملف الإكسال
CREATE OR REPLACE FUNCTION check_existing_trackings(
    p_session_token UUID,
    p_trackings TEXT[]
)
RETURNS TABLE (tracking_code TEXT) AS $$
BEGIN
    IF NOT is_valid_session(p_session_token) THEN
        RAISE EXCEPTION 'جلسة غير صالحة';
    END IF;
    RETURN QUERY
    SELECT pi.tracking_code
    FROM payout_items pi
    WHERE pi.tracking_code = ANY(p_trackings);
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- دالة تحديث سعر صرف USDT مع تسجيل السجل التاريخي
CREATE OR REPLACE FUNCTION update_usdt_exchange_rate(
    p_session_token UUID,
    p_rate_dzd NUMERIC,
    p_usdt_amount NUMERIC DEFAULT 0,
    p_notes TEXT DEFAULT NULL
)
RETURNS BOOLEAN AS $$
DECLARE
    v_uid UUID;
BEGIN
    v_uid := get_session_user_id(p_session_token);
    IF v_uid IS NULL OR NOT is_admin_session(p_session_token) THEN
        RAISE EXCEPTION 'مخصص للمدير فقط';
    END IF;
    IF p_rate_dzd <= 0 THEN
        RAISE EXCEPTION 'سعر الصرف يجب أن يكون أكبر من الصفر';
    END IF;

    UPDATE system_settings SET usdt_exchange_rate = p_rate_dzd, updated_at = now() WHERE id = 1;
    INSERT INTO usdt_rate_history (rate_dzd, usdt_bought_amount, notes, created_by)
    VALUES (p_rate_dzd, COALESCE(p_usdt_amount, 0), p_notes, v_uid);
    RETURN TRUE;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- دالة تسجيل الخروج (إبطال التوكن في قاعدة البيانات)
CREATE OR REPLACE FUNCTION logout_session(p_session_token UUID)
RETURNS BOOLEAN AS $$
BEGIN
    UPDATE users SET session_token = NULL WHERE session_token = p_session_token;
    RETURN TRUE;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- ============================================================================
-- 4. زنادات العمليات الحسابية والمالية (Database-Level Math Triggers)
-- ============================================================================

-- أ. زناد تحديث رصيد الصندوق تلقائياً من جدول الحركات
CREATE OR REPLACE FUNCTION trg_fn_cashbox_transactions()
RETURNS TRIGGER AS $$
DECLARE
    v_sign NUMERIC;
BEGIN
    IF TG_OP = 'INSERT' THEN
        IF NEW.tx_type IN ('income_payout', 'debt_in', 'capital_in', 'adjustment_surplus') THEN
            v_sign := ABS(NEW.amount_dzd);
        ELSE
            v_sign := -ABS(NEW.amount_dzd);
        END IF;
        NEW.signed_amount_dzd := v_sign;

        UPDATE cashbox_state
        SET current_balance_dzd = current_balance_dzd + v_sign,
            updated_at = now()
        WHERE id = 1;
        RETURN NEW;
    ELSIF TG_OP = 'DELETE' THEN
        UPDATE cashbox_state
        SET current_balance_dzd = current_balance_dzd - OLD.signed_amount_dzd,
            updated_at = now()
        WHERE id = 1;
        RETURN OLD;
    END IF;
    RETURN NULL;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

DROP TRIGGER IF EXISTS trg_cashbox_transactions_bi ON cashbox_transactions;
CREATE TRIGGER trg_cashbox_transactions_bi
BEFORE INSERT ON cashbox_transactions
FOR EACH ROW EXECUTE FUNCTION trg_fn_cashbox_transactions();

DROP TRIGGER IF EXISTS trg_cashbox_transactions_ad ON cashbox_transactions;
CREATE TRIGGER trg_cashbox_transactions_ad
AFTER DELETE ON cashbox_transactions
FOR EACH ROW EXECUTE FUNCTION trg_fn_cashbox_transactions();

-- ب. زناد حركات المستودع (تحديث المتبقي في المستودع والسلعة في الخارج)
CREATE OR REPLACE FUNCTION trg_fn_warehouse_movements()
RETURNS TRIGGER AS $$
BEGIN
    IF TG_OP = 'INSERT' THEN
        IF NEW.movement_type = 'in' THEN
            UPDATE products
            SET stock_in_warehouse = stock_in_warehouse + NEW.quantity
            WHERE id = NEW.product_id;
        ELSIF NEW.movement_type = 'out_delivery' THEN
            UPDATE products
            SET stock_in_warehouse = stock_in_warehouse - NEW.quantity,
                stock_out_with_delivery = stock_out_with_delivery + NEW.quantity
            WHERE id = NEW.product_id;
        ELSIF NEW.movement_type = 'return_in' THEN
            UPDATE products
            SET stock_in_warehouse = stock_in_warehouse + NEW.quantity,
                stock_out_with_delivery = GREATEST(0, stock_out_with_delivery - NEW.quantity)
            WHERE id = NEW.product_id;
        ELSIF NEW.movement_type = 'adjustment' THEN
            UPDATE products
            SET stock_in_warehouse = stock_in_warehouse + NEW.quantity
            WHERE id = NEW.product_id;
        END IF;
        RETURN NEW;
    ELSIF TG_OP = 'DELETE' THEN
        IF OLD.movement_type = 'in' THEN
            UPDATE products SET stock_in_warehouse = stock_in_warehouse - OLD.quantity WHERE id = OLD.product_id;
        ELSIF OLD.movement_type = 'out_delivery' THEN
            UPDATE products
            SET stock_in_warehouse = stock_in_warehouse + OLD.quantity,
                stock_out_with_delivery = GREATEST(0, stock_out_with_delivery - OLD.quantity)
            WHERE id = OLD.product_id;
        ELSIF OLD.movement_type = 'return_in' THEN
            UPDATE products
            SET stock_in_warehouse = stock_in_warehouse - OLD.quantity,
                stock_out_with_delivery = stock_out_with_delivery + OLD.quantity
            WHERE id = OLD.product_id;
        ELSIF OLD.movement_type = 'adjustment' THEN
            UPDATE products SET stock_in_warehouse = stock_in_warehouse - OLD.quantity WHERE id = OLD.product_id;
        END IF;
        RETURN OLD;
    END IF;
    RETURN NULL;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

DROP TRIGGER IF EXISTS trg_warehouse_movements_ai ON warehouse_movements;
CREATE TRIGGER trg_warehouse_movements_ai
AFTER INSERT OR DELETE ON warehouse_movements
FOR EACH ROW EXECUTE FUNCTION trg_fn_warehouse_movements();

-- ج. زناد الديون ودفعات الديون (حساب المتبقي + الحالة + عكسها على الصندوق)
CREATE OR REPLACE FUNCTION trg_fn_debts_biu()
RETURNS TRIGGER AS $$
BEGIN
    NEW.remaining_amount_dzd := GREATEST(0, NEW.total_amount_dzd - NEW.paid_amount_dzd);
    IF NEW.remaining_amount_dzd <= 0 THEN
        NEW.status := 'paid';
    ELSIF NEW.paid_amount_dzd > 0 THEN
        NEW.status := 'partial';
    ELSE
        NEW.status := 'unpaid';
    END IF;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

DROP TRIGGER IF EXISTS trg_debts_biu ON debts;
CREATE TRIGGER trg_debts_biu
BEFORE INSERT OR UPDATE ON debts
FOR EACH ROW EXECUTE FUNCTION trg_fn_debts_biu();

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

DROP TRIGGER IF EXISTS trg_debt_payments_aid ON debt_payments;
CREATE TRIGGER trg_debt_payments_aid
AFTER INSERT OR DELETE ON debt_payments
FOR EACH ROW EXECUTE FUNCTION trg_fn_debt_payments();

-- د. زناد تفاصيل تسويات الإكسال (حساب فائدة الطلبية + خصم السلعة من الخارج + تحديث إجمالي الدفعة)
CREATE OR REPLACE FUNCTION trg_fn_payout_items_biu()
RETURNS TRIGGER AS $$
BEGIN
    NEW.item_net_profit_dzd :=
        COALESCE(NEW.net_recouvert_dzd, 0)
        - COALESCE(NEW.packaging_fee_dzd, 0)
        - COALESCE(NEW.confirmation_fee_dzd, 0)
        - (COALESCE(NEW.unit_cost_dzd, 0) * COALESCE(NEW.quantity, 1));
    RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

DROP TRIGGER IF EXISTS trg_payout_items_biu ON payout_items;
CREATE TRIGGER trg_payout_items_biu
BEFORE INSERT OR UPDATE ON payout_items
FOR EACH ROW EXECUTE FUNCTION trg_fn_payout_items_biu();

CREATE OR REPLACE FUNCTION trg_fn_payout_items_stock_and_totals()
RETURNS TRIGGER AS $$
DECLARE
    v_batch_id UUID;
BEGIN
    IF TG_OP = 'INSERT' THEN
        v_batch_id := NEW.batch_id;
        IF NEW.product_id IS NOT NULL THEN
            UPDATE products
            SET stock_out_with_delivery = GREATEST(0, stock_out_with_delivery - NEW.quantity)
            WHERE id = NEW.product_id;
        END IF;
    ELSIF TG_OP = 'UPDATE' THEN
        v_batch_id := NEW.batch_id;
        IF OLD.product_id IS NOT NULL THEN
            UPDATE products
            SET stock_out_with_delivery = stock_out_with_delivery + OLD.quantity
            WHERE id = OLD.product_id;
        END IF;
        IF NEW.product_id IS NOT NULL THEN
            UPDATE products
            SET stock_out_with_delivery = GREATEST(0, stock_out_with_delivery - NEW.quantity)
            WHERE id = NEW.product_id;
        END IF;
    ELSIF TG_OP = 'DELETE' THEN
        v_batch_id := OLD.batch_id;
        IF OLD.product_id IS NOT NULL THEN
            UPDATE products
            SET stock_out_with_delivery = stock_out_with_delivery + OLD.quantity
            WHERE id = OLD.product_id;
        END IF;
    END IF;

    UPDATE payout_batches b
    SET total_orders = COALESCE(s.cnt, 0),
        total_gross_dzd = COALESCE(s.gross, 0),
        total_delivery_fees_dzd = COALESCE(s.deliv, 0),
        total_net_recouvert_dzd = COALESCE(s.net_rec, 0),
        total_packaging_dzd = COALESCE(s.pack, 0),
        total_confirmation_dzd = COALESCE(s.conf, 0),
        total_product_cost_dzd = COALESCE(s.cost, 0),
        net_profit_dzd = COALESCE(s.profit, 0)
    FROM (
        SELECT
            COUNT(*)::INTEGER AS cnt,
            SUM(gross_amount_dzd) AS gross,
            SUM(delivery_fee_dzd) AS deliv,
            SUM(net_recouvert_dzd) AS net_rec,
            SUM(packaging_fee_dzd) AS pack,
            SUM(confirmation_fee_dzd) AS conf,
            SUM(unit_cost_dzd * quantity) AS cost,
            SUM(item_net_profit_dzd) AS profit
        FROM payout_items
        WHERE batch_id = v_batch_id
    ) s
    WHERE b.id = v_batch_id;

    RETURN NULL;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

DROP TRIGGER IF EXISTS trg_payout_items_aid ON payout_items;
CREATE TRIGGER trg_payout_items_aid
AFTER INSERT OR UPDATE OR DELETE ON payout_items
FOR EACH ROW EXECUTE FUNCTION trg_fn_payout_items_stock_and_totals();

-- حذف حركة الصندوق المرتبطة تلقائياً عند حذف دفعة استخراج إكسال
CREATE OR REPLACE FUNCTION trg_fn_payout_batch_delete()
RETURNS TRIGGER AS $$
BEGIN
    DELETE FROM cashbox_transactions WHERE reference_id = OLD.id;
    RETURN OLD;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

DROP TRIGGER IF EXISTS trg_payout_batch_ad ON payout_batches;
CREATE TRIGGER trg_payout_batch_ad
AFTER DELETE ON payout_batches
FOR EACH ROW EXECUTE FUNCTION trg_fn_payout_batch_delete();

-- ============================================================================
-- 5. دوال العمليات والربط الذكي (Business & Security RPCs)
-- ============================================================================

-- أ. ربط جميع إعلانات فيسبوك بالمنتجات تلقائياً عبر كلمة UGS
CREATE OR REPLACE FUNCTION relink_ads_to_products()
RETURNS INTEGER AS $$
DECLARE
    v_updated INTEGER := 0;
BEGIN
    WITH matched AS (
        SELECT DISTINCT ON (a.id)
            a.id AS ad_row_id,
            p.id AS prod_id,
            p.ugs AS prod_ugs
        FROM fb_ads_insights a
        JOIN products p ON p.is_active = TRUE
        WHERE length(trim(p.ugs)) > 0
          AND (
              COALESCE(a.ad_name, '') ILIKE '%' || p.ugs || '%'
              OR COALESCE(a.adset_name, '') ILIKE '%' || p.ugs || '%'
              OR COALESCE(a.campaign_name, '') ILIKE '%' || p.ugs || '%'
          )
        ORDER BY a.id, length(p.ugs) DESC
    )
    UPDATE fb_ads_insights f
    SET product_id = m.prod_id,
        ugs_matched = m.prod_ugs
    FROM matched m
    WHERE f.id = m.ad_row_id;

    GET DIAGNOSTICS v_updated = ROW_COUNT;
    RETURN v_updated;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- ب. حفظ دفعة إكسال كاملة من شركة التوصيل في معاملة ذرية واحدة
CREATE OR REPLACE FUNCTION save_ecotrack_payout_batch(
    p_session_token UUID,
    p_delivery_company TEXT,
    p_payout_date DATE,
    p_file_name TEXT,
    p_added_to_cashbox BOOLEAN,
    p_notes TEXT,
    p_items JSONB
)
RETURNS JSONB AS $$
DECLARE
    v_uid UUID;
    v_batch_id UUID;
    v_item JSONB;
    v_net_total NUMERIC := 0;
    v_dup_count INTEGER := 0;
    v_prod_id UUID;
BEGIN
    v_uid := get_session_user_id(p_session_token);
    IF v_uid IS NULL THEN
        RAISE EXCEPTION 'جلسة غير صالحة';
    END IF;

    IF p_items IS NULL OR jsonb_array_length(p_items) = 0 THEN
        RAISE EXCEPTION 'لا توجد طلبيات لحفظها';
    END IF;

    -- التحقق من عدم تكرار أرقام التتبع Tracking
    SELECT COUNT(*) INTO v_dup_count
    FROM payout_items pi
    WHERE pi.tracking_code IN (
        SELECT elem->>'tracking_code' FROM jsonb_array_elements(p_items) elem
    );

    IF v_dup_count > 0 THEN
        RAISE EXCEPTION 'يوجد % طلبية بأرقام تتبع مسجلة مسبقاً في قاعدة البيانات', v_dup_count;
    END IF;

    INSERT INTO payout_batches (
        delivery_company, payout_date, file_name, added_to_cashbox, notes, created_by
    ) VALUES (
        COALESCE(NULLIF(trim(p_delivery_company), ''), 'ECOTRACK'),
        p_payout_date,
        p_file_name,
        COALESCE(p_added_to_cashbox, TRUE),
        p_notes,
        v_uid
    ) RETURNING id INTO v_batch_id;

    FOR v_item IN SELECT * FROM jsonb_array_elements(p_items)
    LOOP
        v_prod_id := NULL;
        IF NULLIF(v_item->>'product_id', '') IS NOT NULL THEN
            v_prod_id := (v_item->>'product_id')::UUID;
        END IF;

        INSERT INTO payout_items (
            batch_id,
            tracking_code,
            reference,
            customer_name,
            phone,
            wilaya,
            commune,
            raw_products_text,
            product_id,
            quantity,
            gross_amount_dzd,
            delivery_fee_dzd,
            service_fees_dzd,
            net_recouvert_dzd,
            unit_cost_dzd,
            packaging_fee_dzd,
            confirmation_fee_dzd,
            delivered_at,
            encaisse_at
        ) VALUES (
            v_batch_id,
            trim(v_item->>'tracking_code'),
            v_item->>'reference',
            v_item->>'customer_name',
            v_item->>'phone',
            v_item->>'wilaya',
            v_item->>'commune',
            v_item->>'raw_products_text',
            v_prod_id,
            GREATEST(1, COALESCE((v_item->>'quantity')::INTEGER, 1)),
            COALESCE((v_item->>'gross_amount_dzd')::NUMERIC, 0),
            COALESCE((v_item->>'delivery_fee_dzd')::NUMERIC, 0),
            COALESCE((v_item->>'service_fees_dzd')::NUMERIC, 0),
            COALESCE((v_item->>'net_recouvert_dzd')::NUMERIC, 0),
            COALESCE((v_item->>'unit_cost_dzd')::NUMERIC, 0),
            COALESCE((v_item->>'packaging_fee_dzd')::NUMERIC, 0),
            COALESCE((v_item->>'confirmation_fee_dzd')::NUMERIC, 0),
            NULLIF(v_item->>'delivered_at', '')::TIMESTAMPTZ,
            NULLIF(v_item->>'encaisse_at', '')::TIMESTAMPTZ
        );
    END LOOP;

    SELECT total_net_recouvert_dzd INTO v_net_total FROM payout_batches WHERE id = v_batch_id;

    IF COALESCE(p_added_to_cashbox, TRUE) AND v_net_total > 0 THEN
        INSERT INTO cashbox_transactions (
            tx_type, amount_dzd, reason, reference_id, tx_date, created_by
        ) VALUES (
            'income_payout',
            v_net_total,
            'استخراج مال من ' || COALESCE(NULLIF(trim(p_delivery_company), ''), 'ECOTRACK') || ' (' || COALESCE(p_file_name, 'Excel') || ')',
            v_batch_id,
            p_payout_date,
            v_uid
        );
    END IF;

    RETURN (SELECT row_to_json(b)::jsonb FROM payout_batches b WHERE b.id = v_batch_id);
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- ج. إدارة الأسرار (Facebook Token & Gemini API Key) بدون إرجاعها للمتصفح
CREATE OR REPLACE FUNCTION get_secrets_status(p_session_token UUID)
RETURNS JSONB AS $$
DECLARE
    v_fb TEXT;
    v_gem TEXT;
BEGIN
    IF NOT is_valid_session(p_session_token) THEN
        RAISE EXCEPTION 'غير مصرح';
    END IF;

    SELECT secret_value INTO v_fb FROM app_secrets WHERE secret_key = 'fb_access_token';
    SELECT secret_value INTO v_gem FROM app_secrets WHERE secret_key = 'gemini_api_key';

    RETURN jsonb_build_object(
        'fb_configured', (v_fb IS NOT NULL AND length(trim(v_fb)) > 10),
        'fb_hint', CASE WHEN v_fb IS NOT NULL AND length(v_fb) > 8 THEN '••••' || right(v_fb, 6) ELSE NULL END,
        'gemini_configured', (v_gem IS NOT NULL AND length(trim(v_gem)) > 10),
        'gemini_hint', CASE WHEN v_gem IS NOT NULL AND length(v_gem) > 8 THEN '••••' || right(v_gem, 6) ELSE NULL END
    );
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

CREATE OR REPLACE FUNCTION update_secret_setting(
    p_session_token UUID,
    p_key TEXT,
    p_value TEXT
)
RETURNS BOOLEAN AS $$
DECLARE
    v_uid UUID;
BEGIN
    IF NOT is_admin_session(p_session_token) THEN
        RAISE EXCEPTION 'تعديل المفاتيح السرية مخصص للمدير فقط';
    END IF;

    IF p_key NOT IN ('fb_access_token', 'gemini_api_key') THEN
        RAISE EXCEPTION 'مفتاح غير مدعوم';
    END IF;

    v_uid := get_session_user_id(p_session_token);

    INSERT INTO app_secrets (secret_key, secret_value, updated_by, updated_at)
    VALUES (p_key, trim(p_value), v_uid, now())
    ON CONFLICT (secret_key) DO UPDATE
    SET secret_value = EXCLUDED.secret_value,
        updated_by = v_uid,
        updated_at = now();

    RETURN TRUE;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- د. إدارة المستخدمين (للمدير فقط)
CREATE OR REPLACE FUNCTION create_user_account(
    p_session_token UUID,
    p_username TEXT,
    p_full_name TEXT,
    p_password TEXT,
    p_role TEXT DEFAULT 'manager'
)
RETURNS UUID AS $$
DECLARE
    v_id UUID;
BEGIN
    IF NOT is_admin_session(p_session_token) THEN
        RAISE EXCEPTION 'إضافة المستخدمين مخصصة للمدير فقط';
    END IF;

    INSERT INTO users (username, full_name, password_hash, role)
    VALUES (
        lower(trim(p_username)),
        trim(p_full_name),
        crypt(p_password, gen_salt('bf')),
        p_role
    ) RETURNING id INTO v_id;

    RETURN v_id;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

CREATE OR REPLACE FUNCTION change_my_password(
    p_session_token UUID,
    p_old_password TEXT,
    p_new_password TEXT
)
RETURNS BOOLEAN AS $$
DECLARE
    v_uid UUID;
    v_ok BOOLEAN;
BEGIN
    v_uid := get_session_user_id(p_session_token);
    IF v_uid IS NULL THEN
        RAISE EXCEPTION 'جلسة غير صالحة';
    END IF;

    SELECT EXISTS (
        SELECT 1 FROM users
        WHERE id = v_uid AND password_hash = crypt(p_old_password, password_hash)
    ) INTO v_ok;

    IF NOT v_ok THEN
        RAISE EXCEPTION 'كلمة المرور الحالية غير صحيحة';
    END IF;

    UPDATE users SET password_hash = crypt(p_new_password, gen_salt('bf')) WHERE id = v_uid;
    RETURN TRUE;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- هـ. دالة حالة جرد الصندوق اليومي (صباحاً وليلاً)
CREATE OR REPLACE FUNCTION get_cashbox_audit_status(p_session_token UUID)
RETURNS JSONB AS $$
DECLARE
    v_settings system_settings%ROWTYPE;
    v_balance NUMERIC;
    v_now_dz TIMESTAMPTZ;
    v_today DATE;
    v_hour INTEGER;
    v_period TEXT;
    v_done_morning BOOLEAN;
    v_done_evening BOOLEAN;
    v_required_now BOOLEAN := FALSE;
BEGIN
    IF NOT is_valid_session(p_session_token) THEN
        RAISE EXCEPTION 'جلسة غير صالحة';
    END IF;

    SELECT * INTO v_settings FROM system_settings WHERE id = 1;
    SELECT current_balance_dzd INTO v_balance FROM cashbox_state WHERE id = 1;

    v_now_dz := now() AT TIME ZONE 'Africa/Algiers';
    v_today := v_now_dz::DATE;
    v_hour := EXTRACT(HOUR FROM v_now_dz)::INTEGER;

    SELECT EXISTS (SELECT 1 FROM cashbox_audit_logs WHERE audit_date = v_today AND period = 'morning') INTO v_done_morning;
    SELECT EXISTS (SELECT 1 FROM cashbox_audit_logs WHERE audit_date = v_today AND period = 'evening') INTO v_done_evening;

    IF v_hour >= COALESCE(v_settings.cashbox_evening_hour, 19) THEN
        v_period := 'evening';
        v_required_now := NOT v_done_evening;
    ELSIF v_hour >= COALESCE(v_settings.cashbox_morning_hour, 8) THEN
        v_period := 'morning';
        v_required_now := NOT v_done_morning;
    ELSE
        v_period := 'morning';
        v_required_now := FALSE;
    END IF;

    RETURN jsonb_build_object(
        'today', v_today,
        'algiers_hour', v_hour,
        'current_period', v_period,
        'done_morning', v_done_morning,
        'done_evening', v_done_evening,
        'required_now', v_required_now,
        'system_balance_dzd', COALESCE(v_balance, 0)
    );
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

CREATE OR REPLACE FUNCTION submit_cashbox_audit(
    p_session_token UUID,
    p_period TEXT,
    p_actual_counted_dzd NUMERIC,
    p_deficit_reason TEXT DEFAULT NULL,
    p_auto_adjust BOOLEAN DEFAULT TRUE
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
        audit_date, period, system_balance_dzd, actual_counted_dzd, difference_dzd, deficit_reason, auto_adjusted, created_by
    ) VALUES (
        v_today, p_period, v_sys_bal, p_actual_counted_dzd, v_diff, p_deficit_reason, p_auto_adjust, v_uid
    )
    ON CONFLICT (audit_date, period) DO UPDATE
    SET system_balance_dzd = EXCLUDED.system_balance_dzd,
        actual_counted_dzd = EXCLUDED.actual_counted_dzd,
        difference_dzd = EXCLUDED.difference_dzd,
        deficit_reason = EXCLUDED.deficit_reason,
        auto_adjusted = EXCLUDED.auto_adjusted,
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

-- و. مزامنة إعلانات فيسبوك من السيرفر عبر Facebook Marketing API
CREATE OR REPLACE FUNCTION sync_facebook_ads(
    p_session_token UUID,
    p_date_preset TEXT DEFAULT 'this_month'
)
RETURNS JSONB AS $$
DECLARE
    v_fb_token TEXT;
    v_api_ver TEXT;
    v_acc fb_ad_accounts%ROWTYPE;
    v_act_id TEXT;
    v_url TEXT;
    v_res RECORD;
    v_json JSONB;
    v_row JSONB;
    v_results INTEGER;
    v_act_obj JSONB;
    v_synced_count INTEGER := 0;
    v_accounts_count INTEGER := 0;
    v_errors TEXT[] := ARRAY[]::TEXT[];
    v_relinked INTEGER := 0;
    v_preset TEXT;
BEGIN
    IF NOT is_valid_session(p_session_token) THEN
        RAISE EXCEPTION 'جلسة غير صالحة';
    END IF;

    SELECT secret_value INTO v_fb_token FROM app_secrets WHERE secret_key = 'fb_access_token';
    IF v_fb_token IS NULL OR length(trim(v_fb_token)) < 10 THEN
        RETURN jsonb_build_object('ok', FALSE, 'error', 'لم يتم إدخال توكن Facebook API في الإعدادات بعد');
    END IF;

    SELECT fb_api_version INTO v_api_ver FROM system_settings WHERE id = 1;
    v_api_ver := COALESCE(NULLIF(v_api_ver, ''), 'v21.0');
    v_preset := CASE WHEN p_date_preset IN ('today', 'yesterday', 'this_month', 'last_30d', 'last_7d', 'last_90d', 'maximum')
                     THEN p_date_preset ELSE 'this_month' END;

    BEGIN
        PERFORM http_set_curlopt('CURLOPT_TIMEOUT_MS', '25000');
    EXCEPTION WHEN OTHERS THEN NULL;
    END;

    FOR v_acc IN SELECT * FROM fb_ad_accounts WHERE is_active = TRUE
    LOOP
        v_accounts_count := v_accounts_count + 1;
        v_act_id := CASE WHEN v_acc.ad_account_id LIKE 'act_%' THEN v_acc.ad_account_id ELSE 'act_' || v_acc.ad_account_id END;

        v_url := 'https://graph.facebook.com/' || v_api_ver || '/' || v_act_id
              || '/insights?level=ad'
              || '&fields=campaign_id,campaign_name,adset_id,adset_name,ad_id,ad_name,spend,impressions,clicks,ctr,cpc,actions'
              || '&time_increment=1'
              || '&date_preset=' || v_preset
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
                    v_results := 0;
                    IF v_row ? 'actions' THEN
                        FOR v_act_obj IN SELECT * FROM jsonb_array_elements(v_row->'actions')
                        LOOP
                            IF v_act_obj->>'action_type' IN ('purchase', 'omni_purchase', 'offsite_conversion.fb_pixel_purchase', 'lead', 'onsite_conversion.messaging_conversation_started_7d') THEN
                                v_results := v_results + COALESCE((v_act_obj->>'value')::NUMERIC, 0)::INTEGER;
                            END IF;
                        END LOOP;
                    END IF;

                    INSERT INTO fb_ads_insights (
                        ad_account_id, campaign_id, campaign_name, adset_id, adset_name,
                        ad_id, ad_name, insight_date, spend_usd, impressions, clicks, ctr, cpc, results, synced_at
                    ) VALUES (
                        v_act_id,
                        v_row->>'campaign_id',
                        v_row->>'campaign_name',
                        v_row->>'adset_id',
                        v_row->>'adset_name',
                        COALESCE(v_row->>'ad_id', v_row->>'campaign_id'),
                        COALESCE(v_row->>'ad_name', v_row->>'campaign_name'),
                        (v_row->>'date_start')::DATE,
                        COALESCE((v_row->>'spend')::NUMERIC, 0),
                        COALESCE((v_row->>'impressions')::BIGINT, 0),
                        COALESCE((v_row->>'clicks')::BIGINT, 0),
                        COALESCE((v_row->>'ctr')::NUMERIC, 0),
                        COALESCE((v_row->>'cpc')::NUMERIC, 0),
                        v_results,
                        now()
                    )
                    ON CONFLICT (ad_id, insight_date) DO UPDATE
                    SET campaign_name = EXCLUDED.campaign_name,
                        adset_name = EXCLUDED.adset_name,
                        ad_name = EXCLUDED.ad_name,
                        spend_usd = EXCLUDED.spend_usd,
                        impressions = EXCLUDED.impressions,
                        clicks = EXCLUDED.clicks,
                        ctr = EXCLUDED.ctr,
                        cpc = EXCLUDED.cpc,
                        results = EXCLUDED.results,
                        synced_at = now();

                    v_synced_count := v_synced_count + 1;
                END LOOP;

                UPDATE fb_ad_accounts SET last_synced_at = now() WHERE id = v_acc.id;
            END IF;
        EXCEPTION WHEN OTHERS THEN
            v_errors := array_append(v_errors, v_acc.account_name || ': ' || SQLERRM);
        END;
    END LOOP;

    IF v_accounts_count = 0 THEN
        RETURN jsonb_build_object('ok', FALSE, 'error', 'لا يوجد أي حساب إعلاني مفعّل في الإعدادات');
    END IF;

    SELECT relink_ads_to_products() INTO v_relinked;

    RETURN jsonb_build_object(
        'ok', (array_length(v_errors, 1) IS NULL OR v_synced_count > 0),
        'synced_rows', v_synced_count,
        'relinked_ads', v_relinked,
        'errors', to_jsonb(v_errors)
    );
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- ز. دالة اللقطة المالية الشاملة والتنبؤات (Real-Time Snapshot & Rules Engine)
CREATE OR REPLACE FUNCTION get_financial_forecast_snapshot(p_session_token UUID)
RETURNS JSONB AS $$
DECLARE
    v_settings system_settings%ROWTYPE;
    v_cashbox NUMERIC := 0;
    v_today DATE := (now() AT TIME ZONE 'Africa/Algiers')::DATE;
    v_month_start DATE := date_trunc('month', (now() AT TIME ZONE 'Africa/Algiers'))::DATE;
    v_last_payout_date DATE;
    v_days_since_payout INTEGER;
    v_owed_by_me NUMERIC := 0;
    v_owed_to_me NUMERIC := 0;
    v_stock_wh_qty INTEGER := 0;
    v_stock_wh_cost NUMERIC := 0;
    v_stock_out_qty INTEGER := 0;
    v_stock_out_cost NUMERIC := 0;
    v_stock_out_est_net NUMERIC := 0;
    v_m_net_recouvert NUMERIC := 0;
    v_m_packaging NUMERIC := 0;
    v_m_confirmation NUMERIC := 0;
    v_m_prod_cost NUMERIC := 0;
    v_m_fb_usd NUMERIC := 0;
    v_m_fb_dzd NUMERIC := 0;
    v_m_daily_exp NUMERIC := 0;
    v_m_net_profit NUMERIC := 0;
    v_today_fb_usd NUMERIC := 0;
    v_yesterday_fb_usd NUMERIC := 0;
    v_avg_daily_profit_30d NUMERIC := 0;
    v_30d_profit NUMERIC := 0;
    v_30d_fb_dzd NUMERIC := 0;
    v_30d_exp NUMERIC := 0;
    v_shortfall NUMERIC := 0;
    v_days_to_pay_debts NUMERIC := 0;
    v_product_perf JSONB;
    v_losing_ads JSONB;
    v_debts_priority JSONB;
    v_alerts JSONB := '[]'::JSONB;
BEGIN
    IF NOT is_valid_session(p_session_token) THEN
        RAISE EXCEPTION 'جلسة غير صالحة';
    END IF;

    SELECT * INTO v_settings FROM system_settings WHERE id = 1;
    SELECT current_balance_dzd INTO v_cashbox FROM cashbox_state WHERE id = 1;

    -- الديون (مع تحويل ديون USDT تلقائياً للدينار حسب سعر الصرف الحالي)
    SELECT COALESCE(SUM(CASE WHEN currency = 'USDT' THEN remaining_amount_dzd * v_settings.usdt_exchange_rate ELSE remaining_amount_dzd END), 0)
    INTO v_owed_by_me FROM debts WHERE direction = 'owed_by_me' AND status <> 'paid';

    SELECT COALESCE(SUM(CASE WHEN currency = 'USDT' THEN remaining_amount_dzd * v_settings.usdt_exchange_rate ELSE remaining_amount_dzd END), 0)
    INTO v_owed_to_me FROM debts WHERE direction = 'owed_to_me' AND status <> 'paid';

    -- المخزون والسلعة بالخارج
    SELECT
        COALESCE(SUM(stock_in_warehouse), 0),
        COALESCE(SUM(stock_in_warehouse * cost_price_dzd), 0),
        COALESCE(SUM(stock_out_with_delivery), 0),
        COALESCE(SUM(stock_out_with_delivery * cost_price_dzd), 0),
        COALESCE(SUM(stock_out_with_delivery * GREATEST(0, selling_price_dzd - packaging_fee_dzd - confirmation_fee_dzd)), 0)
    INTO v_stock_wh_qty, v_stock_wh_cost, v_stock_out_qty, v_stock_out_cost, v_stock_out_est_net
    FROM products WHERE is_active = TRUE;

    -- آخر تاريخ استخراج مال
    SELECT MAX(payout_date) INTO v_last_payout_date FROM payout_batches;
    v_days_since_payout := CASE WHEN v_last_payout_date IS NOT NULL THEN (v_today - v_last_payout_date) ELSE NULL END;

    -- إحصائيات هذا الشهر
    SELECT
        COALESCE(SUM(total_net_recouvert_dzd), 0),
        COALESCE(SUM(total_packaging_dzd), 0),
        COALESCE(SUM(total_confirmation_dzd), 0),
        COALESCE(SUM(total_product_cost_dzd), 0)
    INTO v_m_net_recouvert, v_m_packaging, v_m_confirmation, v_m_prod_cost
    FROM payout_batches
    WHERE payout_date >= v_month_start;

    SELECT COALESCE(SUM(spend_usd), 0) INTO v_m_fb_usd FROM fb_ads_insights WHERE insight_date >= v_month_start;
    SELECT COALESCE(SUM(spend_usd), 0) INTO v_today_fb_usd FROM fb_ads_insights WHERE insight_date = v_today;
    SELECT COALESCE(SUM(spend_usd), 0) INTO v_yesterday_fb_usd FROM fb_ads_insights WHERE insight_date = (v_today - 1);

    v_m_fb_dzd := v_m_fb_usd * v_settings.usdt_exchange_rate;

    SELECT COALESCE(SUM(amount_dzd), 0) INTO v_m_daily_exp
    FROM cashbox_transactions
    WHERE tx_type IN ('expense_daily', 'adjustment_deficit')
      AND tx_date >= v_month_start;

    v_m_net_profit := v_m_net_recouvert - v_m_packaging - v_m_confirmation - v_m_prod_cost - v_m_fb_dzd - v_m_daily_exp;

    -- متوسط الربح اليومي لآخر 30 يوم لحساب مدة الصبر لسداد الديون
    SELECT COALESCE(SUM(net_profit_dzd), 0) INTO v_30d_profit FROM payout_batches WHERE payout_date >= (v_today - 30);
    SELECT COALESCE(SUM(spend_usd), 0) * v_settings.usdt_exchange_rate INTO v_30d_fb_dzd FROM fb_ads_insights WHERE insight_date >= (v_today - 30);
    SELECT COALESCE(SUM(amount_dzd), 0) INTO v_30d_exp FROM cashbox_transactions WHERE tx_type IN ('expense_daily', 'adjustment_deficit') AND tx_date >= (v_today - 30);
    v_avg_daily_profit_30d := (v_30d_profit - v_30d_fb_dzd - v_30d_exp) / 30.0;

    v_shortfall := GREATEST(0, v_owed_by_me - v_cashbox);
    IF v_shortfall > 0 AND v_avg_daily_profit_30d > 0 THEN
        v_days_to_pay_debts := ROUND(v_shortfall / v_avg_daily_profit_30d, 1);
    ELSE
        v_days_to_pay_debts := NULL;
    END IF;

    -- أداء المنتجات (آخر 30 يوم)
    SELECT COALESCE(jsonb_agg(row_to_json(t)), '[]'::jsonb) INTO v_product_perf
    FROM (
        SELECT
            p.id, p.ugs, p.name, p.cost_price_dzd, p.selling_price_dzd, p.stock_in_warehouse, p.stock_out_with_delivery,
            COALESCE(ad.spend_usd, 0) AS spend_usd_30d,
            COALESCE(ad.spend_usd, 0) * v_settings.usdt_exchange_rate AS spend_dzd_30d,
            COALESCE(pay.orders_cnt, 0) AS orders_30d,
            COALESCE(pay.gross_profit, 0) AS payout_profit_30d,
            (COALESCE(pay.gross_profit, 0) - (COALESCE(ad.spend_usd, 0) * v_settings.usdt_exchange_rate)) AS true_net_profit_30d
        FROM products p
        LEFT JOIN (
            SELECT product_id, SUM(spend_usd) AS spend_usd
            FROM fb_ads_insights
            WHERE insight_date >= (v_today - 30) AND product_id IS NOT NULL
            GROUP BY product_id
        ) ad ON ad.product_id = p.id
        LEFT JOIN (
            SELECT pi.product_id, SUM(pi.quantity) AS orders_cnt, SUM(pi.item_net_profit_dzd) AS gross_profit
            FROM payout_items pi
            JOIN payout_batches pb ON pb.id = pi.batch_id
            WHERE pb.payout_date >= (v_today - 30) AND pi.product_id IS NOT NULL
            GROUP BY pi.product_id
        ) pay ON pay.product_id = p.id
        WHERE p.is_active = TRUE
        ORDER BY true_net_profit_30d ASC
    ) t;

    -- الإعلانات المستنزفة للميزانية (آخر 14 يوم)
    SELECT COALESCE(jsonb_agg(row_to_json(a)), '[]'::jsonb) INTO v_losing_ads
    FROM (
        SELECT
            ad_id, MAX(ad_name) AS ad_name, MAX(ugs_matched) AS ugs_matched,
            SUM(spend_usd) AS spend_usd,
            ROUND(SUM(spend_usd) * v_settings.usdt_exchange_rate, 2) AS spend_dzd,
            SUM(clicks) AS clicks, SUM(results) AS results
        FROM fb_ads_insights
        WHERE insight_date >= (v_today - 14)
        GROUP BY ad_id
        HAVING SUM(spend_usd) > 0
        ORDER BY SUM(spend_usd) DESC
        LIMIT 15
    ) a;

    -- الديون المرتبة حسب الأولوية
    SELECT COALESCE(jsonb_agg(row_to_json(d)), '[]'::jsonb) INTO v_debts_priority
    FROM (
        SELECT id, person_name, direction, currency, total_amount_dzd, paid_amount_dzd, remaining_amount_dzd,
               ROUND(CASE WHEN currency = 'USDT' THEN remaining_amount_dzd * v_settings.usdt_exchange_rate ELSE remaining_amount_dzd END, 2) AS remaining_equivalent_dzd,
               priority_order, due_date, status
        FROM debts
        WHERE status <> 'paid'
        ORDER BY direction ASC, priority_order ASC, due_date ASC NULLS LAST
    ) d;

    -- بناء التنبيهات الفورية
    IF v_days_since_payout IS NOT NULL AND v_days_since_payout >= v_settings.delivery_delay_alert_days AND v_stock_out_qty > 0 THEN
        v_alerts := v_alerts || jsonb_build_object(
            'level', 'warning',
            'title', 'تأخر استخراج المال من شركة التوصيل',
            'message', format('مر %s يوم على آخر استخراج مال ولديك %s قطعة ما زالت في الخارج.', v_days_since_payout, v_stock_out_qty)
        );
    ELSIF v_last_payout_date IS NULL AND v_stock_out_qty > 0 THEN
        v_alerts := v_alerts || jsonb_build_object(
            'level', 'warning',
            'title', 'سلعة في الخارج بدون استخراج مال مسجل',
            'message', format('لديك %s قطعة أُخرجت للتوصيل ولم يتم استيراد ملف إكسال استخراج مال بعد.', v_stock_out_qty)
        );
    END IF;

    IF v_m_fb_dzd > 0 AND v_m_net_profit < 0 THEN
        v_alerts := v_alerts || jsonb_build_object(
            'level', 'danger',
            'title', 'تنبيه خسارة شهرية',
            'message', format('صافي الفائدة هذا الشهر بالسالب (%s دج) رغم صرف %s دولار على الإعلانات. راجع أسعار البيع أو أوقف الإعلانات الخاسرة.', ROUND(v_m_net_profit, 0), ROUND(v_m_fb_usd, 2))
        );
    END IF;

    RETURN jsonb_build_object(
        'today', v_today,
        'usdt_exchange_rate', v_settings.usdt_exchange_rate,
        'cashbox_balance_dzd', v_cashbox,
        'owed_by_me_dzd', v_owed_by_me,
        'owed_to_me_dzd', v_owed_to_me,
        'can_pay_all_debts_now', (v_cashbox >= v_owed_by_me),
        'debt_shortfall_dzd', v_shortfall,
        'estimated_days_to_cover_debts', v_days_to_pay_debts,
        'avg_daily_profit_30d_dzd', ROUND(v_avg_daily_profit_30d, 2),
        'safe_buying_budget_dzd', GREATEST(0, v_cashbox - v_owed_by_me),
        'stock_in_warehouse_qty', v_stock_wh_qty,
        'stock_in_warehouse_cost_dzd', v_stock_wh_cost,
        'stock_out_qty', v_stock_out_qty,
        'stock_out_cost_dzd', v_stock_out_cost,
        'stock_out_est_net_dzd', v_stock_out_est_net,
        'last_payout_date', v_last_payout_date,
        'days_since_payout', v_days_since_payout,
        'today_fb_usd', v_today_fb_usd,
        'today_fb_dzd', ROUND(v_today_fb_usd * v_settings.usdt_exchange_rate, 2),
        'yesterday_fb_usd', v_yesterday_fb_usd,
        'month_fb_usd', v_m_fb_usd,
        'month_fb_dzd', ROUND(v_m_fb_dzd, 2),
        'month_net_recouvert_dzd', v_m_net_recouvert,
        'month_packaging_dzd', v_m_packaging,
        'month_confirmation_dzd', v_m_confirmation,
        'month_product_cost_dzd', v_m_prod_cost,
        'month_daily_expenses_dzd', v_m_daily_exp,
        'month_net_profit_dzd', ROUND(v_m_net_profit, 2),
        'product_performance_30d', v_product_perf,
        'top_ads_14d', v_losing_ads,
        'debts_priority', v_debts_priority,
        'alerts', v_alerts
    );
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- ح. دالة التحليل الذكي والتنبؤات عبر Gemini API من السيرفر (المفتاح لا يخرج أبداً للمتصفح)
CREATE OR REPLACE FUNCTION run_gemini_financial_analysis(
    p_session_token UUID,
    p_analysis_type TEXT DEFAULT 'forecast',
    p_user_question TEXT DEFAULT NULL
)
RETURNS JSONB AS $$
DECLARE
    v_uid UUID;
    v_gemini_key TEXT;
    v_model TEXT;
    v_snapshot JSONB;
    v_prompt TEXT;
    v_url TEXT;
    v_body TEXT;
    v_res RECORD;
    v_resp_json JSONB;
    v_ai_text TEXT;
BEGIN
    v_uid := get_session_user_id(p_session_token);
    IF v_uid IS NULL THEN
        RAISE EXCEPTION 'جلسة غير صالحة';
    END IF;

    v_snapshot := get_financial_forecast_snapshot(p_session_token);

    SELECT secret_value INTO v_gemini_key FROM app_secrets WHERE secret_key = 'gemini_api_key';
    IF v_gemini_key IS NULL OR length(trim(v_gemini_key)) < 10 THEN
        RETURN jsonb_build_object(
            'ok', FALSE,
            'error', 'لم يتم إدخال مفتاح Gemini API في صفحة الإعدادات بعد.',
            'snapshot', v_snapshot
        );
    END IF;

    SELECT gemini_model INTO v_model FROM system_settings WHERE id = 1;
    v_model := COALESCE(NULLIF(v_model, ''), 'gemini-2.5-flash');

    v_prompt := 'أنت المستشار المالي والتشغيلي الخبير لشركة تجارة إلكترونية بالدفع عند الاستلام (VeraLux) في الجزائر، العملة المحلية هي الدينار الجزائري (DZD) ومصاريف الإعلانات بالـ USDT.' || E'\n'
        || 'حلل البيانات المالية الحقيقية التالية بدقة وصراحة تامة وباللغة العربية المنظمة بنقاط واضحة:' || E'\n'
        || '1. تقييم الوضع المالي والصندوق والسيولة والديون: هل نستطيع إرجاع الديون لأصحابها الآن أم يجب الصبر وكم يوماً؟ وهل نحتاج لأخذ دين جديد وما قيمته؟' || E'\n'
        || '2. أين يضيع المال بالضبط؟ (هل من مصاريف يومية، تأخر تحصيل شركة التوصيل، أم إعلانات خاسرة؟)' || E'\n'
        || '3. تحليل المنتجات والإعلانات (حسب UGS): أي إعلان يأكل الفائدة بدون جدوى ويجب إيقافه فوراً، وأي منتج يحتاج رفع سعر البيع أو تعديل التسعيرة؟' || E'\n'
        || '4. خطة شراء البضاعة الجديدة: متى وبكم يمكن الشراء بأمان؟' || E'\n'
        || CASE WHEN p_user_question IS NOT NULL AND length(trim(p_user_question)) > 0
                THEN 'سؤال المستخدم الخاص: ' || p_user_question || E'\n' ELSE '' END
        || 'البيانات الحية بصيغة JSON:' || E'\n'
        || v_snapshot::TEXT;

    BEGIN
        PERFORM http_set_curlopt('CURLOPT_TIMEOUT_MS', '30000');
    EXCEPTION WHEN OTHERS THEN NULL;
    END;

    v_url := 'https://generativelanguage.googleapis.com/v1beta/models/' || v_model || ':generateContent?key=' || trim(v_gemini_key);
    v_body := jsonb_build_object(
        'contents', jsonb_build_array(
            jsonb_build_object(
                'parts', jsonb_build_array(jsonb_build_object('text', v_prompt))
            )
        ),
        'generationConfig', jsonb_build_object('temperature', 0.3)
    )::TEXT;

    SELECT * INTO v_res FROM http_post(v_url, v_body, 'application/json');
    v_resp_json := v_res.content::JSONB;

    IF v_resp_json ? 'error' THEN
        RETURN jsonb_build_object(
            'ok', FALSE,
            'error', 'خطأ من Gemini API: ' || COALESCE(v_resp_json->'error'->>'message', 'غير معروف'),
            'snapshot', v_snapshot
        );
    END IF;

    v_ai_text := v_resp_json->'candidates'->0->'content'->'parts'->0->>'text';
    IF v_ai_text IS NULL OR length(trim(v_ai_text)) = 0 THEN
        RETURN jsonb_build_object(
            'ok', FALSE,
            'error', 'لم يرجع Gemini أي تحليل نصي.',
            'snapshot', v_snapshot
        );
    END IF;

    INSERT INTO ai_insights_logs (analysis_type, user_question, snapshot_json, ai_response, created_by)
    VALUES (COALESCE(p_analysis_type, 'forecast'), p_user_question, v_snapshot, v_ai_text, v_uid);

    RETURN jsonb_build_object(
        'ok', TRUE,
        'ai_response', v_ai_text,
        'snapshot', v_snapshot,
        'created_at', now()
    );
EXCEPTION WHEN OTHERS THEN
    RETURN jsonb_build_object(
        'ok', FALSE,
        'error', 'تعذر الاتصال بخدمة Gemini: ' || SQLERRM,
        'snapshot', v_snapshot
    );
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- ============================================================================
-- 6. جدار حماية السيرفر Row Level Security (RLS) على جميع الجداول
-- ============================================================================

ALTER TABLE users ENABLE ROW LEVEL SECURITY;
ALTER TABLE system_settings ENABLE ROW LEVEL SECURITY;
ALTER TABLE usdt_rate_history ENABLE ROW LEVEL SECURITY;
ALTER TABLE app_secrets ENABLE ROW LEVEL SECURITY;
ALTER TABLE fb_ad_accounts ENABLE ROW LEVEL SECURITY;
ALTER TABLE products ENABLE ROW LEVEL SECURITY;
ALTER TABLE warehouse_movements ENABLE ROW LEVEL SECURITY;
ALTER TABLE fb_ads_insights ENABLE ROW LEVEL SECURITY;
ALTER TABLE payout_batches ENABLE ROW LEVEL SECURITY;
ALTER TABLE payout_items ENABLE ROW LEVEL SECURITY;
ALTER TABLE debts ENABLE ROW LEVEL SECURITY;
ALTER TABLE debt_payments ENABLE ROW LEVEL SECURITY;
ALTER TABLE cashbox_state ENABLE ROW LEVEL SECURITY;
ALTER TABLE cashbox_transactions ENABLE ROW LEVEL SECURITY;
ALTER TABLE cashbox_audit_logs ENABLE ROW LEVEL SECURITY;
ALTER TABLE ai_insights_logs ENABLE ROW LEVEL SECURITY;

-- جدول الأسرار: محظور نهائياً على أي قراءة أو كتابة مباشرة عبر REST API
DROP POLICY IF EXISTS "Deny direct access to secrets" ON app_secrets;
CREATE POLICY "Deny direct access to secrets" ON app_secrets FOR ALL USING (FALSE) WITH CHECK (FALSE);

-- جدول المستخدمين: محظور قراءته مباشرة من REST API لحماية password_hash و session_token (الوصول عبر RPCs فقط)
DROP POLICY IF EXISTS "Users session access" ON users;
DROP POLICY IF EXISTS "Users deny direct access" ON users;
CREATE POLICY "Users deny direct access" ON users FOR ALL USING (FALSE) WITH CHECK (FALSE);

-- الإعدادات: كل جلسة صالحة تقرأ، والمدير فقط يعدل
DROP POLICY IF EXISTS "Settings read" ON system_settings;
CREATE POLICY "Settings read" ON system_settings FOR SELECT USING (is_valid_session());
DROP POLICY IF EXISTS "Settings write" ON system_settings;
CREATE POLICY "Settings write" ON system_settings FOR UPDATE USING (is_admin_session()) WITH CHECK (is_admin_session());

-- بقية الجداول: تتطلب جلسة صالحة عبر x-session-token (ومسؤول المستودع صلاحياته تركز على المستودع عند التوسع)
DROP POLICY IF EXISTS "Session access usdt_rate_history" ON usdt_rate_history;
CREATE POLICY "Session access usdt_rate_history" ON usdt_rate_history FOR ALL USING (is_valid_session()) WITH CHECK (is_valid_session());

DROP POLICY IF EXISTS "Session access fb_ad_accounts" ON fb_ad_accounts;
CREATE POLICY "Session access fb_ad_accounts" ON fb_ad_accounts FOR ALL USING (is_valid_session()) WITH CHECK (is_admin_session());

DROP POLICY IF EXISTS "Session access products" ON products;
CREATE POLICY "Session access products" ON products FOR ALL USING (is_valid_session()) WITH CHECK (is_valid_session());

DROP POLICY IF EXISTS "Session access warehouse_movements" ON warehouse_movements;
CREATE POLICY "Session access warehouse_movements" ON warehouse_movements FOR ALL USING (is_valid_session()) WITH CHECK (is_valid_session());

DROP POLICY IF EXISTS "Session access fb_ads_insights" ON fb_ads_insights;
CREATE POLICY "Session access fb_ads_insights" ON fb_ads_insights FOR ALL USING (is_valid_session()) WITH CHECK (is_valid_session());

DROP POLICY IF EXISTS "Session access payout_batches" ON payout_batches;
CREATE POLICY "Session access payout_batches" ON payout_batches FOR ALL USING (is_valid_session()) WITH CHECK (is_valid_session());

DROP POLICY IF EXISTS "Session access payout_items" ON payout_items;
CREATE POLICY "Session access payout_items" ON payout_items FOR ALL USING (is_valid_session()) WITH CHECK (is_valid_session());

DROP POLICY IF EXISTS "Session access debts" ON debts;
CREATE POLICY "Session access debts" ON debts FOR ALL USING (is_valid_session()) WITH CHECK (is_valid_session());

DROP POLICY IF EXISTS "Session access debt_payments" ON debt_payments;
CREATE POLICY "Session access debt_payments" ON debt_payments FOR ALL USING (is_valid_session()) WITH CHECK (is_valid_session());

-- الصندوق: القراءة متاحة للجلسة الصالحة، والتعديل المباشر ممنوع (يتم حصراً عبر Triggers الحركات)
DROP POLICY IF EXISTS "Cashbox read only" ON cashbox_state;
CREATE POLICY "Cashbox read only" ON cashbox_state FOR SELECT USING (is_valid_session());

DROP POLICY IF EXISTS "Session access cashbox_transactions" ON cashbox_transactions;
CREATE POLICY "Session read cashbox_transactions" ON cashbox_transactions FOR SELECT USING (is_valid_session());
CREATE POLICY "Session insert cashbox_transactions" ON cashbox_transactions FOR INSERT WITH CHECK (is_valid_session());
CREATE POLICY "Session delete cashbox_transactions" ON cashbox_transactions FOR DELETE USING (is_admin_session());

DROP POLICY IF EXISTS "Session access cashbox_audit_logs" ON cashbox_audit_logs;
CREATE POLICY "Session access cashbox_audit_logs" ON cashbox_audit_logs FOR ALL USING (is_valid_session()) WITH CHECK (is_valid_session());

DROP POLICY IF EXISTS "Session access ai_insights_logs" ON ai_insights_logs;
CREATE POLICY "Session access ai_insights_logs" ON ai_insights_logs FOR ALL USING (is_valid_session()) WITH CHECK (is_valid_session());

-- منح صلاحيات الوصول على مستوى الجداول والدوال لدور anon و authenticated في Supabase
-- (جدار الحماية RLS هو الذي يتحكم فعلياً في السجلات المسموح بها عبر x-session-token)
GRANT USAGE ON SCHEMA public TO anon, authenticated;
GRANT SELECT, UPDATE ON system_settings TO anon, authenticated;
GRANT SELECT ON cashbox_state TO anon, authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON
    usdt_rate_history,
    fb_ad_accounts,
    products,
    warehouse_movements,
    fb_ads_insights,
    payout_batches,
    payout_items,
    debts,
    debt_payments,
    cashbox_transactions,
    cashbox_audit_logs,
    ai_insights_logs
TO anon, authenticated;
GRANT EXECUTE ON ALL FUNCTIONS IN SCHEMA public TO anon, authenticated;

-- ============================================================================
-- 7. البيانات الأولية (Seed Initial Row & Default Admin)
-- ============================================================================

INSERT INTO system_settings (id, company_name, usdt_exchange_rate, default_packaging_fee_dzd, default_confirmation_fee_dzd)
VALUES (1, 'VeraLux', 245.00, 50.00, 100.00)
ON CONFLICT (id) DO NOTHING;

INSERT INTO cashbox_state (id, current_balance_dzd)
VALUES (1, 0)
ON CONFLICT (id) DO NOTHING;

-- حساب المدير الافتراضي (يرجى تغيير كلمة المرور فور الدخول من الإعدادات!)
-- اسم المستخدم: admin  | كلمة المرور الافتراضية: VeraLux@2026
INSERT INTO users (username, full_name, password_hash, role)
VALUES ('admin', 'المدير العام - VeraLux', crypt('VeraLux@2026', gen_salt('bf')), 'admin')
ON CONFLICT (username) DO NOTHING;
