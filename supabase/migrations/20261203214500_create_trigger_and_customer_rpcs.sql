CREATE OR REPLACE FUNCTION public.log_atm_user_updates()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $$
BEGIN
    IF OLD.first_name IS DISTINCT FROM NEW.first_name THEN
        INSERT INTO public.user_update_logs (user_id, field_changed, old_value, new_value)
        VALUES (NEW.user_id, 'first_name', OLD.first_name, NEW.first_name);
    END IF;

    IF OLD.last_name IS DISTINCT FROM NEW.last_name THEN
        INSERT INTO public.user_update_logs (user_id, field_changed, old_value, new_value)
        VALUES (NEW.user_id, 'last_name', OLD.last_name, NEW.last_name);
    END IF;

    IF OLD.phone_number IS DISTINCT FROM NEW.phone_number THEN
        INSERT INTO public.user_update_logs (user_id, field_changed, old_value, new_value)
        VALUES (NEW.user_id, 'phone_number', OLD.phone_number, NEW.phone_number);
    END IF;

    IF OLD.pin_hash IS DISTINCT FROM NEW.pin_hash THEN
        INSERT INTO public.user_update_logs (user_id, field_changed, old_value, new_value)
        VALUES (NEW.user_id, 'pin', '[REDACTED]', '[REDACTED]');
    END IF;

    RETURN NEW;
END;
$$;

CREATE TRIGGER trg_log_atm_user_updates
AFTER UPDATE ON public.atm_users
FOR EACH ROW
EXECUTE FUNCTION public.log_atm_user_updates();

CREATE OR REPLACE FUNCTION public.generate_reference_code()
RETURNS TEXT
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $$
DECLARE
    v_code TEXT;
BEGIN
    LOOP
        v_code := 'TXN-'
            || to_char(NOW() AT TIME ZONE 'UTC', 'YYYYMMDD')
            || '-'
            || upper(substring(encode(extensions.gen_random_bytes(4), 'hex') FROM 1 FOR 6));

        EXIT WHEN NOT EXISTS (
            SELECT 1 FROM public.transactions WHERE reference_code = v_code
        );
    END LOOP;

    RETURN v_code;
END;
$$;

CREATE OR REPLACE FUNCTION public.verify_atm_user(
    p_account_number TEXT,
    p_pin TEXT
)
RETURNS TABLE (
    user_id UUID,
    account_number TEXT,
    first_name TEXT,
    last_name TEXT,
    phone_number TEXT,
    balance NUMERIC(12, 2),
    account_status public.account_status_enum
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $$
DECLARE
    v_user public.atm_users%ROWTYPE;
BEGIN
    IF p_account_number IS NULL OR p_pin IS NULL OR p_pin !~ '^[0-9]{6}$' THEN
        RAISE EXCEPTION 'Invalid account number or PIN.';
    END IF;

    SELECT u.* INTO v_user
    FROM public.atm_users AS u
    WHERE u.account_number = p_account_number;

    IF NOT FOUND OR v_user.pin_hash <> extensions.crypt(p_pin, v_user.pin_hash) THEN
        RAISE EXCEPTION 'Invalid account number or PIN.';
    END IF;

    IF v_user.account_status <> 'active' THEN
        RAISE EXCEPTION 'Account is currently %. Please contact an administrator.', v_user.account_status;
    END IF;

    RETURN QUERY
    SELECT
        v_user.user_id,
        v_user.account_number,
        v_user.first_name,
        v_user.last_name,
        v_user.phone_number,
        v_user.balance,
        v_user.account_status;
END;
$$;

CREATE OR REPLACE FUNCTION public.withdraw_funds(
    p_user_id UUID,
    p_amount NUMERIC(12, 2)
)
RETURNS public.transactions
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $$
DECLARE
    v_balance NUMERIC(12, 2);
    v_status public.account_status_enum;
    v_new_balance NUMERIC(12, 2);
    v_avail_1000 INTEGER;
    v_avail_500 INTEGER;
    v_avail_100 INTEGER;
    v_use_1000 INTEGER;
    v_use_500 INTEGER;
    v_use_100 INTEGER;
    v_remaining BIGINT;
    v_breakdown JSONB;
    v_tx public.transactions;
BEGIN
    IF p_amount IS NULL OR p_amount <= 0 OR p_amount <> trunc(p_amount) OR (p_amount::BIGINT % 100) <> 0 THEN
        RAISE EXCEPTION 'Withdrawal amount must be a positive multiple of 100.';
    END IF;

    -- Lock customer account row
    SELECT balance, account_status INTO v_balance, v_status
    FROM public.atm_users
    WHERE user_id = p_user_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Account not found.';
    END IF;

    IF v_status <> 'active' THEN
        RAISE EXCEPTION 'Account is currently % and cannot withdraw funds.', v_status;
    END IF;

    IF v_balance < p_amount THEN
        RAISE EXCEPTION 'Insufficient funds.';
    END IF;

    -- Lock dispenser cassettes in deterministic order to prevent deadlocks
    PERFORM 1
    FROM public.atm_cash_inventory
    WHERE compartment = 'dispenser'
    ORDER BY denomination DESC
    FOR UPDATE;

    SELECT bill_count INTO v_avail_1000
    FROM public.atm_cash_inventory
    WHERE compartment = 'dispenser' AND denomination = 1000;

    SELECT bill_count INTO v_avail_500
    FROM public.atm_cash_inventory
    WHERE compartment = 'dispenser' AND denomination = 500;

    SELECT bill_count INTO v_avail_100
    FROM public.atm_cash_inventory
    WHERE compartment = 'dispenser' AND denomination = 100;

    -- Greedy bill calculation (1000 -> 500 -> 100)
    v_remaining := p_amount::BIGINT;

    v_use_1000 := LEAST(v_remaining / 1000, v_avail_1000::BIGINT)::INTEGER;
    v_remaining := v_remaining - (v_use_1000::BIGINT * 1000);

    v_use_500 := LEAST(v_remaining / 500, v_avail_500::BIGINT)::INTEGER;
    v_remaining := v_remaining - (v_use_500::BIGINT * 500);

    v_use_100 := LEAST(v_remaining / 100, v_avail_100::BIGINT)::INTEGER;
    v_remaining := v_remaining - (v_use_100::BIGINT * 100);

    IF v_remaining > 0 THEN
        RAISE EXCEPTION 'ATM dispenser cannot fulfill this amount with available bill denominations.';
    END IF;

    -- Deduct dispensed bills from the dispenser compartment
    IF v_use_1000 > 0 THEN
        UPDATE public.atm_cash_inventory
        SET bill_count = bill_count - v_use_1000, updated_at = NOW()
        WHERE compartment = 'dispenser' AND denomination = 1000;
    END IF;

    IF v_use_500 > 0 THEN
        UPDATE public.atm_cash_inventory
        SET bill_count = bill_count - v_use_500, updated_at = NOW()
        WHERE compartment = 'dispenser' AND denomination = 500;
    END IF;

    IF v_use_100 > 0 THEN
        UPDATE public.atm_cash_inventory
        SET bill_count = bill_count - v_use_100, updated_at = NOW()
        WHERE compartment = 'dispenser' AND denomination = 100;
    END IF;

    -- Debit customer balance
    UPDATE public.atm_users
    SET balance = balance - p_amount
    WHERE user_id = p_user_id
    RETURNING balance INTO v_new_balance;

    v_breakdown := jsonb_build_object(
        '1000', v_use_1000,
        '500', v_use_500,
        '100', v_use_100
    );

    -- Record permanent transaction and return it for receipt printing
    INSERT INTO public.transactions (
        reference_code,
        user_id,
        transaction_type,
        amount,
        balance_after,
        bill_breakdown
    )
    VALUES (
        public.generate_reference_code(),
        p_user_id,
        'withdraw',
        p_amount,
        v_new_balance,
        v_breakdown
    )
    RETURNING * INTO v_tx;

    RETURN v_tx;
END;
$$;

CREATE OR REPLACE FUNCTION public.deposit_funds(
    p_user_id UUID,
    p_bills_1000 INTEGER DEFAULT 0,
    p_bills_500 INTEGER DEFAULT 0,
    p_bills_100 INTEGER DEFAULT 0
)
RETURNS public.transactions
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $$
DECLARE
    v_status public.account_status_enum;
    v_amount NUMERIC(12, 2);
    v_new_balance NUMERIC(12, 2);
    v_breakdown JSONB;
    v_tx public.transactions;
BEGIN
    IF p_bills_1000 IS NULL OR p_bills_500 IS NULL OR p_bills_100 IS NULL
       OR p_bills_1000 < 0 OR p_bills_500 < 0 OR p_bills_100 < 0 THEN
        RAISE EXCEPTION 'Bill counts must be non-negative integers.';
    END IF;

    v_amount := (
        p_bills_1000::BIGINT * 1000
        + p_bills_500::BIGINT * 500
        + p_bills_100::BIGINT * 100
    )::NUMERIC(12, 2);

    IF v_amount <= 0 THEN
        RAISE EXCEPTION 'Deposit must include at least one bill.';
    END IF;

    -- Lock customer account row
    SELECT account_status INTO v_status
    FROM public.atm_users
    WHERE user_id = p_user_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Account not found.';
    END IF;

    IF v_status <> 'active' THEN
        RAISE EXCEPTION 'Account is currently % and cannot accept deposits.', v_status;
    END IF;

    -- Lock deposit_bin rows in deterministic order
    PERFORM 1
    FROM public.atm_cash_inventory
    WHERE compartment = 'deposit_bin'
    ORDER BY denomination DESC
    FOR UPDATE;

    -- Add deposited bills strictly to the separate deposit_bin
    IF p_bills_1000 > 0 THEN
        UPDATE public.atm_cash_inventory
        SET bill_count = bill_count + p_bills_1000, updated_at = NOW()
        WHERE compartment = 'deposit_bin' AND denomination = 1000;
    END IF;

    IF p_bills_500 > 0 THEN
        UPDATE public.atm_cash_inventory
        SET bill_count = bill_count + p_bills_500, updated_at = NOW()
        WHERE compartment = 'deposit_bin' AND denomination = 500;
    END IF;

    IF p_bills_100 > 0 THEN
        UPDATE public.atm_cash_inventory
        SET bill_count = bill_count + p_bills_100, updated_at = NOW()
        WHERE compartment = 'deposit_bin' AND denomination = 100;
    END IF;

    -- Credit customer balance
    UPDATE public.atm_users
    SET balance = balance + v_amount
    WHERE user_id = p_user_id
    RETURNING balance INTO v_new_balance;

    v_breakdown := jsonb_build_object(
        '1000', p_bills_1000,
        '500', p_bills_500,
        '100', p_bills_100
    );

    INSERT INTO public.transactions (
        reference_code,
        user_id,
        transaction_type,
        amount,
        balance_after,
        bill_breakdown
    )
    VALUES (
        public.generate_reference_code(),
        p_user_id,
        'deposit',
        v_amount,
        v_new_balance,
        v_breakdown
    )
    RETURNING * INTO v_tx;

    RETURN v_tx;
END;
$$;

CREATE OR REPLACE FUNCTION public.transfer_funds(
    p_sender_id UUID,
    p_recipient_account_number TEXT,
    p_amount NUMERIC(12, 2)
)
RETURNS public.transactions
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $$
DECLARE
    v_recipient_id UUID;
    v_sender_balance NUMERIC(12, 2);
    v_sender_status public.account_status_enum;
    v_recipient_status public.account_status_enum;
    v_sender_balance_after NUMERIC(12, 2);
    v_recipient_balance_after NUMERIC(12, 2);
    v_tx public.transactions;
BEGIN
    IF p_amount IS NULL OR p_amount <= 0 THEN
        RAISE EXCEPTION 'Transfer amount must be greater than zero.';
    END IF;

    IF p_recipient_account_number IS NULL OR p_recipient_account_number !~ '^[0-9]{10}$' THEN
        RAISE EXCEPTION 'Recipient account number must be 10 digits.';
    END IF;

    SELECT user_id INTO v_recipient_id
    FROM public.atm_users
    WHERE account_number = p_recipient_account_number;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Recipient account not found.';
    END IF;

    IF v_recipient_id = p_sender_id THEN
        RAISE EXCEPTION 'Cannot transfer funds to the same account.';
    END IF;

    -- Lock both accounts in deterministic UUID order to prevent deadlocks
    PERFORM 1
    FROM public.atm_users
    WHERE user_id IN (p_sender_id, v_recipient_id)
    ORDER BY user_id ASC
    FOR UPDATE;

    SELECT balance, account_status INTO v_sender_balance, v_sender_status
    FROM public.atm_users
    WHERE user_id = p_sender_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Sender account not found.';
    END IF;

    IF v_sender_status <> 'active' THEN
        RAISE EXCEPTION 'Your account is currently % and cannot send transfers.', v_sender_status;
    END IF;

    SELECT account_status INTO v_recipient_status
    FROM public.atm_users
    WHERE user_id = v_recipient_id;

    IF v_recipient_status <> 'active' THEN
        RAISE EXCEPTION 'Recipient account is not active.';
    END IF;

    IF v_sender_balance < p_amount THEN
        RAISE EXCEPTION 'Insufficient funds.';
    END IF;

    UPDATE public.atm_users
    SET balance = balance - p_amount
    WHERE user_id = p_sender_id
    RETURNING balance INTO v_sender_balance_after;

    UPDATE public.atm_users
    SET balance = balance + p_amount
    WHERE user_id = v_recipient_id
    RETURNING balance INTO v_recipient_balance_after;

    INSERT INTO public.transactions (
        reference_code,
        user_id,
        recipient_id,
        transaction_type,
        amount,
        balance_after,
        recipient_balance_after
    )
    VALUES (
        public.generate_reference_code(),
        p_sender_id,
        v_recipient_id,
        'transfer',
        p_amount,
        v_sender_balance_after,
        v_recipient_balance_after
    )
    RETURNING * INTO v_tx;

    RETURN v_tx;
END;
$$;

CREATE OR REPLACE FUNCTION public.update_user_info(
    p_user_id UUID,
    p_first_name TEXT DEFAULT NULL,
    p_last_name TEXT DEFAULT NULL,
    p_phone_number TEXT DEFAULT NULL,
    p_new_pin TEXT DEFAULT NULL
)
RETURNS TABLE (
    user_id UUID,
    account_number TEXT,
    first_name TEXT,
    last_name TEXT,
    phone_number TEXT,
    balance NUMERIC(12, 2),
    account_status public.account_status_enum
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $$
DECLARE
    v_status public.account_status_enum;
    v_new_pin_hash TEXT := NULL;
BEGIN
    SELECT u.account_status INTO v_status
    FROM public.atm_users AS u
    WHERE u.user_id = p_user_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Account not found.';
    END IF;

    IF v_status <> 'active' THEN
        RAISE EXCEPTION 'Account is currently % and cannot be updated.', v_status;
    END IF;

    IF p_new_pin IS NOT NULL THEN
        IF p_new_pin !~ '^[0-9]{6}$' THEN
            RAISE EXCEPTION 'PIN must be strictly 6 numeric digits.';
        END IF;
        v_new_pin_hash := extensions.crypt(p_new_pin, extensions.gen_salt('bf'));
    END IF;

    RETURN QUERY
    UPDATE public.atm_users AS u
    SET
        first_name   = COALESCE(trim(p_first_name), u.first_name),
        last_name    = COALESCE(trim(p_last_name), u.last_name),
        phone_number = COALESCE(p_phone_number, u.phone_number),
        pin_hash     = COALESCE(v_new_pin_hash, u.pin_hash)
    WHERE u.user_id = p_user_id
    RETURNING
        u.user_id,
        u.account_number,
        u.first_name,
        u.last_name,
        u.phone_number,
        u.balance,
        u.account_status;
END;
$$;