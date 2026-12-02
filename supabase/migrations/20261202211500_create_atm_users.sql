CREATE TABLE public.atm_users (
    user_id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    account_number TEXT NOT NULL UNIQUE,
    pin_hash TEXT NOT NULL,
    balance NUMERIC(12, 2) NOT NULL DEFAULT 0.00,
    account_status public.account_status_enum NOT NULL DEFAULT 'active',
    first_name TEXT NOT NULL,
    last_name TEXT NOT NULL,
    phone_number TEXT,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),

    CONSTRAINT chk_atm_users_account_number_format
        CHECK (account_number ~ '^[0-9]{10}$'),
    CONSTRAINT chk_atm_users_balance_non_negative
        CHECK (balance >= 0),
    CONSTRAINT chk_atm_users_first_name_not_blank
        CHECK (char_length(trim(first_name)) > 0),
    CONSTRAINT chk_atm_users_last_name_not_blank
        CHECK (char_length(trim(last_name)) > 0)
);