CREATE TABLE public.user_update_logs (
    log_id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    user_id UUID NOT NULL,
    field_changed TEXT NOT NULL,
    old_value TEXT,
    new_value TEXT,
    changed_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),

    CONSTRAINT fk_user_update_logs_user
        FOREIGN KEY (user_id)
        REFERENCES public.atm_users(user_id)
        ON DELETE RESTRICT,
    CONSTRAINT chk_user_update_logs_field_changed
        CHECK (field_changed IN ('first_name', 'last_name', 'phone_number', 'pin'))
);

CREATE INDEX idx_user_update_logs_user_id_changed_at
    ON public.user_update_logs (user_id, changed_at DESC);

CREATE TABLE public.admin_audit_logs (
    audit_id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    admin_id UUID NOT NULL,
    target_user_id UUID NOT NULL,
    target_transaction_id UUID,
    action_type public.admin_action_enum NOT NULL,
    details TEXT NOT NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),

    CONSTRAINT fk_admin_audit_logs_admin
        FOREIGN KEY (admin_id)
        REFERENCES public.admins(admin_id)
        ON DELETE RESTRICT,
    CONSTRAINT fk_admin_audit_logs_target_user
        FOREIGN KEY (target_user_id)
        REFERENCES public.atm_users(user_id)
        ON DELETE RESTRICT,
    CONSTRAINT fk_admin_audit_logs_target_transaction
        FOREIGN KEY (target_transaction_id)
        REFERENCES public.transactions(transaction_id)
        ON DELETE RESTRICT,
    CONSTRAINT chk_admin_audit_logs_details_not_blank
        CHECK (char_length(trim(details)) > 0),
    CONSTRAINT chk_admin_audit_logs_reversal_transaction
        CHECK (
            (action_type = 'issue_reversal' AND target_transaction_id IS NOT NULL)
            OR (action_type <> 'issue_reversal' AND target_transaction_id IS NULL)
        )
);

CREATE INDEX idx_admin_audit_logs_admin_id_created_at
    ON public.admin_audit_logs (admin_id, created_at DESC);

CREATE INDEX idx_admin_audit_logs_target_user_created_at
    ON public.admin_audit_logs (target_user_id, created_at DESC);

CREATE INDEX idx_admin_audit_logs_created_at
    ON public.admin_audit_logs (created_at DESC);

CREATE TABLE public.cash_vault_logs (
    vault_log_id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    admin_id UUID NOT NULL,
    compartment public.cash_compartment_enum NOT NULL,
    denomination INTEGER NOT NULL,
    action_type public.vault_action_enum NOT NULL,
    bills_changed INTEGER NOT NULL,
    bill_count_after INTEGER NOT NULL,
    notes TEXT,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),

    CONSTRAINT fk_cash_vault_logs_admin
        FOREIGN KEY (admin_id)
        REFERENCES public.admins(admin_id)
        ON DELETE RESTRICT,
    CONSTRAINT fk_cash_vault_logs_inventory
        FOREIGN KEY (compartment, denomination)
        REFERENCES public.atm_cash_inventory(compartment, denomination)
        ON DELETE RESTRICT,
    CONSTRAINT chk_cash_vault_logs_bills_changed_positive
        CHECK (bills_changed > 0),
    CONSTRAINT chk_cash_vault_logs_bill_count_after_non_negative
        CHECK (bill_count_after >= 0),
    CONSTRAINT chk_cash_vault_logs_no_deposit_bin_restock
        CHECK (NOT (compartment = 'deposit_bin' AND action_type = 'restock'))
);

CREATE INDEX idx_cash_vault_logs_created_at
    ON public.cash_vault_logs (created_at DESC);

CREATE INDEX idx_cash_vault_logs_compartment_created_at
    ON public.cash_vault_logs (compartment, denomination, created_at DESC);