CREATE TABLE public.atm_cash_inventory (
    compartment public.cash_compartment_enum NOT NULL,
    denomination INTEGER NOT NULL,
    bill_count INTEGER NOT NULL DEFAULT 0,
    updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),

    CONSTRAINT pk_atm_cash_inventory
        PRIMARY KEY (compartment, denomination),
    CONSTRAINT chk_atm_cash_inventory_denomination
        CHECK (denomination IN (100, 500, 1000)),
    CONSTRAINT chk_atm_cash_inventory_bill_count_non_negative
        CHECK (bill_count >= 0)
);

INSERT INTO public.atm_cash_inventory (compartment, denomination, bill_count)
VALUES
    ('dispenser', 1000, 0),
    ('dispenser', 500, 0),
    ('dispenser', 100, 0),
    ('deposit_bin', 1000, 0),
    ('deposit_bin', 500, 0),
    ('deposit_bin', 100, 0)
ON CONFLICT (compartment, denomination) DO NOTHING;