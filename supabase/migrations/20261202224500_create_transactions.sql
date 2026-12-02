CREATE TABLE public.transactions (
    transaction_id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    reference_code TEXT NOT NULL UNIQUE,
    user_id UUID NOT NULL,
    recipient_id UUID,
    reference_transaction_id UUID UNIQUE,
    transaction_type public.transaction_type_enum NOT NULL,
    amount NUMERIC(12, 2) NOT NULL,
    balance_after NUMERIC(12, 2) NOT NULL,
    recipient_balance_after NUMERIC(12, 2),
    bill_breakdown JSONB,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),

    CONSTRAINT fk_transactions_user
        FOREIGN KEY (user_id)
        REFERENCES public.atm_users(user_id)
        ON DELETE RESTRICT,
    CONSTRAINT fk_transactions_recipient
        FOREIGN KEY (recipient_id)
        REFERENCES public.atm_users(user_id)
        ON DELETE RESTRICT,
    CONSTRAINT fk_transactions_reference_transaction
        FOREIGN KEY (reference_transaction_id)
        REFERENCES public.transactions(transaction_id)
        ON DELETE RESTRICT,

    CONSTRAINT chk_transactions_reference_code_format
        CHECK (reference_code ~ '^TXN-[0-9]{8}-[A-Z0-9]{6}$'),
    CONSTRAINT chk_transactions_amount_positive
        CHECK (amount > 0),
    CONSTRAINT chk_transactions_balance_after_non_negative
        CHECK (balance_after >= 0),
    CONSTRAINT chk_transactions_recipient_balance_non_negative
        CHECK (recipient_balance_after IS NULL OR recipient_balance_after >= 0),

    CONSTRAINT chk_transactions_transfer_fields
        CHECK (
            (
                transaction_type = 'transfer'
                AND recipient_id IS NOT NULL
                AND recipient_id <> user_id
                AND recipient_balance_after IS NOT NULL
            )
            OR (
                transaction_type <> 'transfer'
                AND recipient_id IS NULL
                AND recipient_balance_after IS NULL
            )
        ),
    CONSTRAINT chk_transactions_reversal_reference
        CHECK (
            (
                transaction_type = 'reversal'
                AND reference_transaction_id IS NOT NULL
                AND reference_transaction_id <> transaction_id
            )
            OR (
                transaction_type <> 'reversal'
                AND reference_transaction_id IS NULL
            )
        ),
    CONSTRAINT chk_transactions_bill_breakdown
        CHECK (
            (
                transaction_type IN ('withdraw', 'deposit')
                AND bill_breakdown IS NOT NULL
                AND jsonb_typeof(bill_breakdown) = 'object'
            )
            OR (
                transaction_type IN ('transfer', 'reversal')
                AND bill_breakdown IS NULL
            )
        )
);

CREATE INDEX idx_transactions_user_id_created_at
    ON public.transactions (user_id, created_at DESC);

CREATE INDEX idx_transactions_recipient_id_created_at
    ON public.transactions (recipient_id, created_at DESC)
    WHERE recipient_id IS NOT NULL;

CREATE INDEX idx_transactions_created_at
    ON public.transactions (created_at DESC);