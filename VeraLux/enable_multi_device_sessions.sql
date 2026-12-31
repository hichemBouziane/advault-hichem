-- ============================================================================
-- ترقية VeraLux لدعم تسجيل الدخول من عدة أجهزة في نفس الوقت (كمبيوتر + هاتف APK)
-- دون أن يُخرج أحدهما الآخر، مع الحفاظ على أمان RLS و x-session-token
-- ============================================================================

CREATE TABLE IF NOT EXISTS user_sessions (
    session_token UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    user_id UUID NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    device_label TEXT DEFAULT 'web',
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    last_seen_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_user_sessions_user ON user_sessions(user_id);

ALTER TABLE user_sessions ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "Deny direct access to user_sessions" ON user_sessions;
CREATE POLICY "Deny direct access to user_sessions" ON user_sessions FOR ALL USING (FALSE) WITH CHECK (FALSE);

-- 1. تحديث دالة جلب المستخدم من التوكن لتفحص جدول الجلسات المتعددة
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

    SELECT us.user_id INTO v_uid
    FROM user_sessions us
    JOIN users u ON u.id = us.user_id
    WHERE us.session_token = v_tok AND u.is_active = TRUE;

    IF v_uid IS NOT NULL THEN
        RETURN v_uid;
    END IF;

    -- توافق عكسي مع الجلسات القديمة
    SELECT id INTO v_uid
    FROM users
    WHERE session_token = v_tok AND is_active = TRUE;
    RETURN v_uid;
END;
$$ LANGUAGE plpgsql STABLE SECURITY DEFINER;

-- 2. تحديث دالة التحقق من صلاحية الأدمن
CREATE OR REPLACE FUNCTION is_admin_session(p_token UUID DEFAULT NULL)
RETURNS BOOLEAN AS $$
DECLARE
    v_uid UUID;
BEGIN
    v_uid := get_session_user_id(p_token);
    IF v_uid IS NULL THEN
        RETURN FALSE;
    END IF;
    RETURN EXISTS (
        SELECT 1 FROM users
        WHERE id = v_uid AND is_active = TRUE AND role = 'admin'
    );
END;
$$ LANGUAGE plpgsql STABLE SECURITY DEFINER;

-- 3. تحديث تسجيل الدخول لتوليد جلسة مستقلة لكل جهاز بدون إلغاء الأجهزة الأخرى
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

    INSERT INTO user_sessions (session_token, user_id)
    VALUES (v_new_token, v_user.id);

    UPDATE users
    SET last_login_at = now()
    WHERE users.id = v_user.id;

    RETURN QUERY
    SELECT v_user.id, v_user.username, v_user.full_name, v_user.role, v_new_token;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- 4. تحديث التحقق الفوري من الجلسة والرتبة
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
    v_uid UUID;
    v_user users%ROWTYPE;
BEGIN
    v_uid := get_session_user_id(p_session_token);
    IF v_uid IS NULL THEN
        RETURN QUERY SELECT FALSE, NULL::UUID, NULL::TEXT, NULL::TEXT, NULL::TEXT;
        RETURN;
    END IF;

    SELECT * INTO v_user FROM users u WHERE u.id = v_uid AND u.is_active = TRUE;

    IF v_user.id IS NULL OR NOT (v_user.role = ANY(p_allowed_roles)) THEN
        RETURN QUERY SELECT FALSE, NULL::UUID, NULL::TEXT, NULL::TEXT, NULL::TEXT;
        RETURN;
    END IF;

    UPDATE user_sessions SET last_seen_at = now() WHERE session_token = p_session_token;

    RETURN QUERY SELECT TRUE, v_user.id, v_user.username, v_user.full_name, v_user.role;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- 5. تحديث تسجيل الخروج ليغلق الجهاز الحالي فقط دون التأثير على الأجهزة الأخرى
CREATE OR REPLACE FUNCTION logout_session(p_session_token UUID)
RETURNS BOOLEAN AS $$
BEGIN
    DELETE FROM user_sessions WHERE session_token = p_session_token;
    UPDATE users SET session_token = NULL WHERE session_token = p_session_token;
    RETURN TRUE;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- 6. تحديث تعطيل المستخدم ليحذف كل جلساته فوراً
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
    UPDATE users SET is_active = p_is_active WHERE id = p_target_user_id;
    IF NOT p_is_active THEN
        DELETE FROM user_sessions WHERE user_id = p_target_user_id;
        UPDATE users SET session_token = NULL WHERE id = p_target_user_id;
    END IF;
    RETURN TRUE;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;
