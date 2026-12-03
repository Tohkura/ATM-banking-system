CREATE OR REPLACE FUNCTION public.generate_account_number()
RETURNS TEXT
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $$
DECLARE
    v_bytes BYTEA;
    v_num BIGINT;
    v_account_number TEXT;
BEGIN
    LOOP
        v_bytes := extensions.gen_random_bytes(5);
        v_num := (get_byte(v_bytes, 0)::BIGINT << 32)
               | (get_byte(v_bytes, 1)::BIGINT << 24)
               | (get_byte(v_bytes, 2)::BIGINT << 16)
               | (get_byte(v_bytes, 3)::BIGINT << 8)
               | get_byte(v_bytes, 4)::BIGINT;

        v_account_number := lpad((v_num % 10000000000)::TEXT, 10, '0');

        EXIT WHEN NOT EXISTS (
            SELECT 1 FROM public.atm_users WHERE account_number = v_account_number
        );
    END LOOP;

    RETURN v_account_number;
END;
$$;

CREATE OR REPLACE FUNCTION public.assert_active_admin(p_admin_id UUID)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $$
DECLARE
    v_is_active BOOLEAN;
BEGIN
    IF p_admin_id IS NULL THEN
        RAISE EXCEPTION 'Unauthorized: admin ID is required.';
    END IF;

    SELECT is_active INTO v_is_active
    FROM public.admins
    WHERE admin_id = p_admin_id;

    IF NOT FOUND OR v_is_active IS NOT TRUE THEN
        RAISE EXCEPTION 'Unauthorized: admin account is invalid or inactive.';
    END IF;
END;
$$;

CREATE OR REPLACE FUNCTION public.verify_admin(
    p_username TEXT,
    p_password TEXT
)
RETURNS TABLE (
    admin_id UUID,
    username TEXT,
    full_name TEXT,
    is_active BOOLEAN
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $$
DECLARE
    v_admin public.admins%ROWTYPE;
BEGIN
    IF p_username IS NULL OR p_password IS NULL THEN
        RAISE EXCEPTION 'Invalid username or password.';
    END IF;

    SELECT a.* INTO v_admin
    FROM public.admins AS a
    WHERE a.username = lower(trim(p_username));

    IF NOT FOUND OR v_admin.password_hash <> extensions.crypt(p_password, v_admin.password_hash) THEN
        RAISE EXCEPTION 'Invalid username or password.';
    END IF;

    IF v_admin.is_active IS NOT TRUE THEN
        RAISE EXCEPTION 'Admin account is deactivated.';
    END IF;

    RETURN QUERY
    SELECT
        v_admin.admin_id,
        v_admin.username,
        v_admin.full_name,
        v_admin.is_active;
END;
$$;

CREATE OR REPLACE FUNCTION public.admin_create_atm_account(
    p_admin_id UUID,
    p_first_name TEXT,
    p_last_name TEXT,
    p_phone_number TEXT,
    p_initial_pin TEXT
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
    v_account_number TEXT;
    v_pin_hash TEXT;
    v_new_user public.atm_users%ROWTYPE;
BEGIN
    PERFORM public.assert_active_admin(p_admin_id);

    IF p_first_name IS NULL OR char_length(trim(p_first_name)) = 0 THEN
        RAISE EXCEPTION 'First name cannot be blank.';
    END IF;

    IF p_last_name IS NULL OR char_length(trim(p_last_name)) = 0 THEN
        RAISE EXCEPTION 'Last name cannot be blank.';
    END IF;

    IF p_initial_pin IS NULL OR p_initial_pin !~ '^[0-9]{6}$' THEN
        RAISE EXCEPTION 'Initial PIN must be strictly 6 numeric digits.';
    END IF;

    v_account_number := public.generate_account_number();
    v_pin_hash := extensions.crypt(p_initial_pin, extensions.gen_salt('bf'));

    INSERT INTO public.atm_users (
        account_number,
        pin_hash,
        balance,
        account_status,
        first_name,
        last_name,
        phone_number
    )
    VALUES (
        v_account_number,
        v_pin_hash,
        0.00,
        'active',
        trim(p_first_name),
        trim(p_last_name),
        NULLIF(trim(p_phone_number), '')
    )
    RETURNING * INTO v_new_user;

    INSERT INTO public.admin_audit_logs (
        admin_id,
        target_user_id,
        action_type,
        details
    )
    VALUES (
        p_admin_id,
        v_new_user.user_id,
        'create_account',
        'Created ATM account ' || v_new_user.account_number
            || ' for ' || v_new_user.first_name || ' ' || v_new_user.last_name
    );

    RETURN QUERY
    SELECT
        v_new_user.user_id,
        v_new_user.account_number,
        v_new_user.first_name,
        v_new_user.last_name,
        v_new_user.phone_number,
        v_new_user.balance,
        v_new_user.account_status,
        v_new_user.created_at;
END;
$$;

CREATE OR REPLACE FUNCTION public.admin_set_account_status(
    p_admin_id UUID,
    p_target_user_id UUID,
    p_new_status public.account_status_enum,
    p_reason TEXT
)
RETURNS TABLE (
    user_id UUID,
    account_number TEXT,
    first_name TEXT,
    last_name TEXT,
    account_status public.account_status_enum
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $$
DECLARE
    v_old_status public.account_status_enum;
    v_user public.atm_users%ROWTYPE;
BEGIN
    PERFORM public.assert_active_admin(p_admin_id);

    IF p_new_status IS NULL THEN
        RAISE EXCEPTION 'New account status is required.';
    END IF;

    IF p_reason IS NULL OR char_length(trim(p_reason)) = 0 THEN
        RAISE EXCEPTION 'A reason is required to change account status.';
    END IF;

    SELECT u.account_status INTO v_old_status
    FROM public.atm_users AS u
    WHERE u.user_id = p_target_user_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Target account not found.';
    END IF;

    IF v_old_status = p_new_status THEN
        RAISE EXCEPTION 'Account is already %.', p_new_status;
    END IF;

    UPDATE public.atm_users AS u
    SET account_status = p_new_status
    WHERE u.user_id = p_target_user_id
    RETURNING * INTO v_user;

    INSERT INTO public.admin_audit_logs (
        admin_id,
        target_user_id,
        action_type,
        details
    )
    VALUES (
        p_admin_id,
        p_target_user_id,
        'change_status',
        'Changed status from ' || v_old_status || ' to ' || p_new_status
            || '. Reason: ' || trim(p_reason)
    );

    RETURN QUERY
    SELECT
        v_user.user_id,
        v_user.account_number,
        v_user.first_name,
        v_user.last_name,
        v_user.account_status;
END;
$$;

CREATE OR REPLACE FUNCTION public.admin_reset_user_pin(
    p_admin_id UUID,
    p_target_user_id UUID,
    p_new_pin TEXT,
    p_reason TEXT
)
RETURNS BOOLEAN
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $$
DECLARE
    v_status public.account_status_enum;
BEGIN
    PERFORM public.assert_active_admin(p_admin_id);

    IF p_new_pin IS NULL OR p_new_pin !~ '^[0-9]{6}$' THEN
        RAISE EXCEPTION 'New PIN must be strictly 6 numeric digits.';
    END IF;

    IF p_reason IS NULL OR char_length(trim(p_reason)) = 0 THEN
        RAISE EXCEPTION 'A reason is required to reset a user PIN.';
    END IF;

    SELECT account_status INTO v_status
    FROM public.atm_users
    WHERE user_id = p_target_user_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Target account not found.';
    END IF;

    IF v_status = 'closed' THEN
        RAISE EXCEPTION 'Cannot reset PIN for a closed account.';
    END IF;

    -- Updating pin_hash automatically fires trg_log_atm_user_updates (redacted)
    UPDATE public.atm_users
    SET pin_hash = extensions.crypt(p_new_pin, extensions.gen_salt('bf'))
    WHERE user_id = p_target_user_id;

    INSERT INTO public.admin_audit_logs (
        admin_id,
        target_user_id,
        action_type,
        details
    )
    VALUES (
        p_admin_id,
        p_target_user_id,
        'reset_pin',
        'Admin PIN reset. Reason: ' || trim(p_reason)
    );

    RETURN TRUE;
END;
$$;

CREATE OR REPLACE FUNCTION public.admin_reverse_transaction(
    p_admin_id UUID,
    p_target_transaction_id UUID,
    p_reason TEXT
)
RETURNS public.transactions
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $$
DECLARE
    v_orig_tx public.transactions%ROWTYPE;
    v_balance NUMERIC(12, 2);
    v_status public.account_status_enum;
    v_new_balance NUMERIC(12, 2);
    v_rev_tx public.transactions;
BEGIN
    PERFORM public.assert_active_admin(p_admin_id);

    IF p_reason IS NULL OR char_length(trim(p_reason)) = 0 THEN
        RAISE EXCEPTION 'A reason is required to issue a reversal.';
    END IF;

    -- Lock the original transaction row to prevent race-condition double reversals
    SELECT * INTO v_orig_tx
    FROM public.transactions
    WHERE transaction_id = p_target_transaction_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Original transaction not found.';
    END IF;

    IF v_orig_tx.transaction_type NOT IN ('withdraw', 'deposit') THEN
        RAISE EXCEPTION 'Only withdraw and deposit transactions can be reversed.';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM public.transactions
        WHERE reference_transaction_id = p_target_transaction_id
    ) THEN
        RAISE EXCEPTION 'Transaction % has already been reversed.', v_orig_tx.reference_code;
    END IF;

    -- Lock customer account row
    SELECT balance, account_status INTO v_balance, v_status
    FROM public.atm_users
    WHERE user_id = v_orig_tx.user_id
    FOR UPDATE;

    IF v_status = 'closed' THEN
        RAISE EXCEPTION 'Cannot reverse a transaction on a closed account.';
    END IF;

    -- Move exact original amount in the opposite direction
    IF v_orig_tx.transaction_type = 'withdraw' THEN
        -- Refund jammed/failed withdrawal (does NOT auto-restock dispenser)
        UPDATE public.atm_users
        SET balance = balance + v_orig_tx.amount
        WHERE user_id = v_orig_tx.user_id
        RETURNING balance INTO v_new_balance;
    ELSE
        -- Reverse invalid/miscounted deposit (requires sufficient remaining balance)
        IF v_balance < v_orig_tx.amount THEN
            RAISE EXCEPTION 'Insufficient user balance to reverse deposit. Freeze the account for investigation.';
        END IF;

        UPDATE public.atm_users
        SET balance = balance - v_orig_tx.amount
        WHERE user_id = v_orig_tx.user_id
        RETURNING balance INTO v_new_balance;
    END IF;

    INSERT INTO public.transactions (
        reference_code,
        user_id,
        reference_transaction_id,
        transaction_type,
        amount,
        balance_after
    )
    VALUES (
        public.generate_reference_code(),
        v_orig_tx.user_id,
        p_target_transaction_id,
        'reversal',
        v_orig_tx.amount,
        v_new_balance
    )
    RETURNING * INTO v_rev_tx;

    INSERT INTO public.admin_audit_logs (
        admin_id,
        target_user_id,
        target_transaction_id,
        action_type,
        details
    )
    VALUES (
        p_admin_id,
        v_orig_tx.user_id,
        p_target_transaction_id,
        'issue_reversal',
        'Reversed ' || v_orig_tx.transaction_type || ' ' || v_orig_tx.reference_code
            || ' via ' || v_rev_tx.reference_code
            || '. Reason: ' || trim(p_reason)
    );

    RETURN v_rev_tx;
END;
$$;

CREATE OR REPLACE FUNCTION public.admin_manage_cash_inventory(
    p_admin_id UUID,
    p_compartment public.cash_compartment_enum,
    p_denomination INTEGER,
    p_action_type public.vault_action_enum,
    p_bill_count INTEGER,
    p_notes TEXT DEFAULT NULL
)
RETURNS public.cash_vault_logs
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $$
DECLARE
    v_current_count INTEGER;
    v_new_count INTEGER;
    v_log public.cash_vault_logs;
BEGIN
    PERFORM public.assert_active_admin(p_admin_id);

    IF p_compartment IS NULL OR p_action_type IS NULL THEN
        RAISE EXCEPTION 'Compartment and action type are required.';
    END IF;

    IF p_denomination IS NULL OR p_denomination NOT IN (100, 500, 1000) THEN
        RAISE EXCEPTION 'Denomination must be 100, 500, or 1000.';
    END IF;

    IF p_bill_count IS NULL OR p_bill_count <= 0 THEN
        RAISE EXCEPTION 'Bill count must be a positive integer.';
    END IF;

    IF p_compartment = 'deposit_bin' AND p_action_type = 'restock' THEN
        RAISE EXCEPTION 'Cannot restock the deposit bin; it only supports unloading for bank verification.';
    END IF;

    SELECT bill_count INTO v_current_count
    FROM public.atm_cash_inventory
    WHERE compartment = p_compartment AND denomination = p_denomination
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Cash inventory slot not found.';
    END IF;

    IF p_action_type = 'restock' THEN
        UPDATE public.atm_cash_inventory
        SET bill_count = bill_count + p_bill_count, updated_at = NOW()
        WHERE compartment = p_compartment AND denomination = p_denomination
        RETURNING bill_count INTO v_new_count;
    ELSE
        IF v_current_count < p_bill_count THEN
            RAISE EXCEPTION 'Cannot unload % bills; only % available in % (% denomination).',
                p_bill_count, v_current_count, p_compartment, p_denomination;
        END IF;

        UPDATE public.atm_cash_inventory
        SET bill_count = bill_count - p_bill_count, updated_at = NOW()
        WHERE compartment = p_compartment AND denomination = p_denomination
        RETURNING bill_count INTO v_new_count;
    END IF;

    INSERT INTO public.cash_vault_logs (
        admin_id,
        compartment,
        denomination,
        action_type,
        bills_changed,
        bill_count_after,
        notes
    )
    VALUES (
        p_admin_id,
        p_compartment,
        p_denomination,
        p_action_type,
        p_bill_count,
        v_new_count,
        NULLIF(trim(p_notes), '')
    )
    RETURNING * INTO v_log;

    RETURN v_log;
END;
$$;