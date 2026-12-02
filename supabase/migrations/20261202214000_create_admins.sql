CREATE TABLE public.admins (
    admin_id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    username TEXT NOT NULL UNIQUE,
    password_hash TEXT NOT NULL,
    full_name TEXT NOT NULL,
    is_active BOOLEAN NOT NULL DEFAULT TRUE,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),

    CONSTRAINT chk_admins_username_format
        CHECK (username ~ '^[a-z0-9_]{4,32}$'),
    CONSTRAINT chk_admins_full_name_not_blank
        CHECK (char_length(trim(full_name)) > 0)
);