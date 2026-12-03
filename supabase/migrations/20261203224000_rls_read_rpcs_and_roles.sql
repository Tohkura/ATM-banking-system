CREATE OR REPLACE FUNCTION public.get_user_transaction_history(
    p_user_id UUID,
    p_limit INTEGER DEFAULT 50
)
RETURNS TABLE (
    transaction_id UUID,
    reference_code TEXT,
    transaction_type public.transaction_type_enum,
    direction TEXT,
    amount NUMERIC(12, 2),
    my_balance_after NUMERIC(12, 2),
    counterparty_account_number TEXT,
    counterparty_name TEXT,
    bill_breakdown JSONB,
    created_at TIMESTAMPTZ
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $$
DECLARE
    v_safe_limit INTEGER := LEAST(GREATEST(COALESCE(p_limit, 50), 1), 200);
BEGIN
    RETURN QUERY
    SELECT
        t.transaction_id,
        t.reference_code,
        t.transaction_type,
        CASE
            WHEN t.transaction_type = 'deposit' THEN 'credit'
            WHEN t.transaction_type = 'transfer' AND t.recipient_id = p_user_id THEN 'credit'
            WHEN t.transaction_type = 'reversal' AND orig.transaction_type = 'withdraw' THEN 'credit'
            ELSE 'debit'
        END AS direction,
        t.amount,
        CASE
            WHEN t.recipient_id = p_user_id THEN t.recipient_balance_after
            ELSE t.balance_after
        END AS my_balance_after,
        CASE
            WHEN t.transaction_type = 'transfer' AND t.user_id = p_user_id THEN u_rec.account_number
            WHEN t.transaction_type = 'transfer' AND t.recipient_id = p_user_id THEN u_init.account_number
            ELSE NULL
        END AS counterparty_account_number,
        CASE
            WHEN t.transaction_type = 'transfer' AND t.user_id = p_user_id THEN u_rec.first_name || ' ' || u_rec.last_name
            WHEN t.transaction_type = 'transfer' AND t.recipient_id = p_user_id THEN u_init.first_name || ' ' || u_init.last_name
            ELSE NULL
        END AS counterparty_name,
        t.bill_breakdown,
        t.created_at
    FROM public.transactions AS t
    JOIN public.atm_users AS u_init ON u_init.user_id = t.user_id
    LEFT JOIN public.atm_users AS u_rec ON u_rec.user_id = t.recipient_id
    LEFT JOIN public.transactions AS orig ON orig.transaction_id = t.reference_transaction_id
    WHERE t.user_id = p_user_id OR t.recipient_id = p_user_id
    ORDER BY t.created_at DESC
    LIMIT v_safe_limit;
END;
$$;

CREATE OR REPLACE FUNCTION public.get_transaction_receipt(
    p_user_id UUID,
    p_transaction_id UUID
)
RETURNS TABLE (
    transaction_id UUID,
    reference_code TEXT,
    account_number TEXT,
    account_holder_name TEXT,
    transaction_type public.transaction_type_enum,
    direction TEXT,
    amount NUMERIC(12, 2),
    my_balance_after NUMERIC(12, 2),
    counterparty_account_number TEXT,
    counterparty_name TEXT,
    bill_breakdown JSONB,
    created_at TIMESTAMPTZ
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $$
BEGIN
    RETURN QUERY
    SELECT
        t.transaction_id,
        t.reference_code,
        CASE
            WHEN t.recipient_id = p_user_id THEN u_rec.account_number
            ELSE u_init.account_number
        END AS account_number,
        CASE
            WHEN t.recipient_id = p_user_id THEN u_rec.first_name || ' ' || u_rec.last_name
            ELSE u_init.first_name || ' ' || u_init.last_name
        END AS account_holder_name,
        t.transaction_type,
        CASE
            WHEN t.transaction_type = 'deposit' THEN 'credit'
            WHEN t.transaction_type = 'transfer' AND t.recipient_id = p_user_id THEN 'credit'
            WHEN t.transaction_type = 'reversal' AND orig.transaction_type = 'withdraw' THEN 'credit'
            ELSE 'debit'
        END AS direction,
        t.amount,
        CASE
            WHEN t.recipient_id = p_user_id THEN t.recipient_balance_after
            ELSE t.balance_after
        END AS my_balance_after,
        CASE
            WHEN t.transaction_type = 'transfer' AND t.user_id = p_user_id THEN u_rec.account_number
            WHEN t.transaction_type = 'transfer' AND t.recipient_id = p_user_id THEN u_init.account_number
            ELSE NULL
        END AS counterparty_account_number,
        CASE
            WHEN t.transaction_type = 'transfer' AND t.user_id = p_user_id THEN u_rec.first_name || ' ' || u_rec.last_name
            WHEN t.transaction_type = 'transfer' AND t.recipient_id = p_user_id THEN u_init.first_name || ' ' || u_init.last_name
            ELSE NULL
        END AS counterparty_name,
        t.bill_breakdown,
        t.created_at
    FROM public.transactions AS t
    JOIN public.atm_users AS u_init ON u_init.user_id = t.user_id
    LEFT JOIN public.atm_users AS u_rec ON u_rec.user_id = t.recipient_id
    LEFT JOIN public.transactions AS orig ON orig.transaction_id = t.reference_transaction_id
    WHERE t.transaction_id = p_transaction_id
      AND (t.user_id = p_user_id OR t.recipient_id = p_user_id);

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Transaction not found or access denied.';
    END IF;
END;
$$;

CREATE OR REPLACE FUNCTION public.admin_list_users(
    p_admin_id UUID,
    p_search TEXT DEFAULT NULL
)
RETURNS TABLE (
    user_id UUID,
    account_number TEXT,
    first_name TEXT,
    last_name TEXT,
    phone_number TEXT,
    balance NUMERIC(12, 2),
    account_status public.account_status_enum,
    created_at TIMESTAMPTZ
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $$
DECLARE
    v_pattern TEXT;
BEGIN
    PERFORM public.assert_active_admin(p_admin_id);

    IF p_search IS NOT NULL AND char_length(trim(p_search)) > 0 THEN
        v_pattern := '%' || trim(p_search) || '%';
    END IF;

    RETURN QUERY
    SELECT
        u.user_id,
        u.account_number,
        u.first_name,
        u.last_name,
        u.phone_number,
        u.balance,
        u.account_status,
        u.created_at
    FROM public.atm_users AS u
    WHERE v_pattern IS NULL
       OR u.account_number ILIKE v_pattern
       OR u.first_name ILIKE v_pattern
       OR u.last_name ILIKE v_pattern
       OR (u.first_name || ' ' || u.last_name) ILIKE v_pattern
       OR COALESCE(u.phone_number, '') ILIKE v_pattern
    ORDER BY u.created_at DESC;
END;
$$;

CREATE OR REPLACE FUNCTION public.admin_get_cash_inventory(p_admin_id UUID)
RETURNS TABLE (
    compartment public.cash_compartment_enum,
    denomination INTEGER,
    bill_count INTEGER,
    subtotal NUMERIC(12, 2),
    updated_at TIMESTAMPTZ
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $$
BEGIN
    PERFORM public.assert_active_admin(p_admin_id);

    RETURN QUERY
    SELECT
        i.compartment,
        i.denomination,
        i.bill_count,
        (i.denomination::BIGINT * i.bill_count)::NUMERIC(12, 2) AS subtotal,
        i.updated_at
    FROM public.atm_cash_inventory AS i
    ORDER BY i.compartment ASC, i.denomination DESC;
END;
$$;

CREATE OR REPLACE FUNCTION public.admin_list_transactions(
    p_admin_id UUID,
    p_limit INTEGER DEFAULT 100
)
RETURNS TABLE (
    transaction_id UUID,
    reference_code TEXT,
    transaction_type public.transaction_type_enum,
    initiator_account_number TEXT,
    initiator_name TEXT,
    recipient_account_number TEXT,
    recipient_name TEXT,
    amount NUMERIC(12, 2),
    balance_after NUMERIC(12, 2),
    recipient_balance_after NUMERIC(12, 2),
    bill_breakdown JSONB,
    reference_transaction_id UUID,
    created_at TIMESTAMPTZ
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $$
DECLARE
    v_safe_limit INTEGER := LEAST(GREATEST(COALESCE(p_limit, 100), 1), 500);
BEGIN
    PERFORM public.assert_active_admin(p_admin_id);

    RETURN QUERY
    SELECT
        t.transaction_id,
        t.reference_code,
        t.transaction_type,
        u_init.account_number AS initiator_account_number,
        u_init.first_name || ' ' || u_init.last_name AS initiator_name,
        u_rec.account_number AS recipient_account_number,
        CASE
            WHEN u_rec.user_id IS NOT NULL THEN u_rec.first_name || ' ' || u_rec.last_name
            ELSE NULL
        END AS recipient_name,
        t.amount,
        t.balance_after,
        t.recipient_balance_after,
        t.bill_breakdown,
        t.reference_transaction_id,
        t.created_at
    FROM public.transactions AS t
    JOIN public.atm_users AS u_init ON u_init.user_id = t.user_id
    LEFT JOIN public.atm_users AS u_rec ON u_rec.user_id = t.recipient_id
    ORDER BY t.created_at DESC
    LIMIT v_safe_limit;
END;
$$;

CREATE OR REPLACE FUNCTION public.admin_list_user_update_logs(
    p_admin_id UUID,
    p_target_user_id UUID DEFAULT NULL,
    p_limit INTEGER DEFAULT 100
)
RETURNS TABLE (
    log_id UUID,
    user_id UUID,
    account_number TEXT,
    customer_name TEXT,
    field_changed TEXT,
    old_value TEXT,
    new_value TEXT,
    changed_at TIMESTAMPTZ
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $$
DECLARE
    v_safe_limit INTEGER := LEAST(GREATEST(COALESCE(p_limit, 100), 1), 500);
BEGIN
    PERFORM public.assert_active_admin(p_admin_id);

    RETURN QUERY
    SELECT
        l.log_id,
        l.user_id,
        u.account_number,
        u.first_name || ' ' || u.last_name AS customer_name,
        l.field_changed,
        l.old_value,
        l.new_value,
        l.changed_at
    FROM public.user_update_logs AS l
    JOIN public.atm_users AS u ON u.user_id = l.user_id
    WHERE p_target_user_id IS NULL OR l.user_id = p_target_user_id
    ORDER BY l.changed_at DESC
    LIMIT v_safe_limit;
END;
$$;

CREATE OR REPLACE FUNCTION public.admin_list_admin_audit_logs(
    p_admin_id UUID,
    p_limit INTEGER DEFAULT 100
)
RETURNS TABLE (
    audit_id UUID,
    admin_id UUID,
    admin_username TEXT,
    admin_full_name TEXT,
    target_user_id UUID,
    target_account_number TEXT,
    target_transaction_id UUID,
    action_type public.admin_action_enum,
    details TEXT,
    created_at TIMESTAMPTZ
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $$
DECLARE
    v_safe_limit INTEGER := LEAST(GREATEST(COALESCE(p_limit, 100), 1), 500);
BEGIN
    PERFORM public.assert_active_admin(p_admin_id);

    RETURN QUERY
    SELECT
        al.audit_id,
        al.admin_id,
        a.username AS admin_username,
        a.full_name AS admin_full_name,
        al.target_user_id,
        u.account_number AS target_account_number,
        al.target_transaction_id,
        al.action_type,
        al.details,
        al.created_at
    FROM public.admin_audit_logs AS al
    JOIN public.admins AS a ON a.admin_id = al.admin_id
    JOIN public.atm_users AS u ON u.user_id = al.target_user_id
    ORDER BY al.created_at DESC
    LIMIT v_safe_limit;
END;
$$;

CREATE OR REPLACE FUNCTION public.admin_list_cash_vault_logs(
    p_admin_id UUID,
    p_limit INTEGER DEFAULT 100
)
RETURNS TABLE (
    vault_log_id UUID,
    admin_id UUID,
    admin_username TEXT,
    compartment public.cash_compartment_enum,
    denomination INTEGER,
    action_type public.vault_action_enum,
    bills_changed INTEGER,
    bill_count_after INTEGER,
    notes TEXT,
    created_at TIMESTAMPTZ
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $$
DECLARE
    v_safe_limit INTEGER := LEAST(GREATEST(COALESCE(p_limit, 100), 1), 500);
BEGIN
    PERFORM public.assert_active_admin(p_admin_id);

    RETURN QUERY
    SELECT
        vl.vault_log_id,
        vl.admin_id,
        a.username AS admin_username,
        vl.compartment,
        vl.denomination,
        vl.action_type,
        vl.bills_changed,
        vl.bill_count_after,
        vl.notes,
        vl.created_at
    FROM public.cash_vault_logs AS vl
    JOIN public.admins AS a ON a.admin_id = vl.admin_id
    ORDER BY vl.created_at DESC
    LIMIT v_safe_limit;
END;
$$;

ALTER TABLE public.atm_users ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.admins ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.atm_cash_inventory ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.transactions ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.user_update_logs ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.admin_audit_logs ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.cash_vault_logs ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON ALL TABLES IN SCHEMA public FROM PUBLIC, anon, authenticated;
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA public FROM PUBLIC, anon, authenticated;

ALTER DEFAULT PRIVILEGES IN SCHEMA public
    REVOKE ALL ON TABLES FROM PUBLIC, anon, authenticated;
ALTER DEFAULT PRIVILEGES IN SCHEMA public
    REVOKE ALL ON FUNCTIONS FROM PUBLIC, anon, authenticated;

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'atm_client_role') THEN
        CREATE ROLE atm_client_role NOLOGIN;
    END IF;

    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'atm_admin_role') THEN
        CREATE ROLE atm_admin_role NOLOGIN;
    END IF;
END;
$$;

-- Allow both roles to resolve objects in the public schema (still zero table access)
GRANT USAGE ON SCHEMA public TO atm_client_role, atm_admin_role;

-- Customer ATM App (7 RPCs only — cannot call admin RPCs or internal helpers)
GRANT EXECUTE ON FUNCTION public.verify_atm_user(TEXT, TEXT) TO atm_client_role;
GRANT EXECUTE ON FUNCTION public.withdraw_funds(UUID, NUMERIC) TO atm_client_role;
GRANT EXECUTE ON FUNCTION public.deposit_funds(UUID, INTEGER, INTEGER, INTEGER) TO atm_client_role;
GRANT EXECUTE ON FUNCTION public.transfer_funds(UUID, TEXT, NUMERIC) TO atm_client_role;
GRANT EXECUTE ON FUNCTION public.update_user_info(UUID, TEXT, TEXT, TEXT, TEXT) TO atm_client_role;
GRANT EXECUTE ON FUNCTION public.get_user_transaction_history(UUID, INTEGER) TO atm_client_role;
GRANT EXECUTE ON FUNCTION public.get_transaction_receipt(UUID, UUID) TO atm_client_role;

-- Admin Control Panel App (12 RPCs only — cannot call customer money-moving RPCs or internal helpers)
GRANT EXECUTE ON FUNCTION public.verify_admin(TEXT, TEXT) TO atm_admin_role;
GRANT EXECUTE ON FUNCTION public.admin_create_atm_account(UUID, TEXT, TEXT, TEXT, TEXT) TO atm_admin_role;
GRANT EXECUTE ON FUNCTION public.admin_set_account_status(UUID, UUID, public.account_status_enum, TEXT) TO atm_admin_role;
GRANT EXECUTE ON FUNCTION public.admin_reset_user_pin(UUID, UUID, TEXT, TEXT) TO atm_admin_role;
GRANT EXECUTE ON FUNCTION public.admin_reverse_transaction(UUID, UUID, TEXT) TO atm_admin_role;
GRANT EXECUTE ON FUNCTION public.admin_manage_cash_inventory(UUID, public.cash_compartment_enum, INTEGER, public.vault_action_enum, INTEGER, TEXT) TO atm_admin_role;
GRANT EXECUTE ON FUNCTION public.admin_list_users(UUID, TEXT) TO atm_admin_role;
GRANT EXECUTE ON FUNCTION public.admin_get_cash_inventory(UUID) TO atm_admin_role;
GRANT EXECUTE ON FUNCTION public.admin_list_transactions(UUID, INTEGER) TO atm_admin_role;
GRANT EXECUTE ON FUNCTION public.admin_list_user_update_logs(UUID, UUID, INTEGER) TO atm_admin_role;
GRANT EXECUTE ON FUNCTION public.admin_list_admin_audit_logs(UUID, INTEGER) TO atm_admin_role;
GRANT EXECUTE ON FUNCTION public.admin_list_cash_vault_logs(UUID, INTEGER) TO atm_admin_role;