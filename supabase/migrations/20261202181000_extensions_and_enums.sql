CREATE EXTENSION IF NOT EXISTS pgcrypto WITH SCHEMA extensions;

CREATE TYPE public.account_status_enum AS ENUM (
    'active',
    'frozen',
    'closed'
);

CREATE TYPE public.transaction_type_enum AS ENUM (
    'withdraw',
    'deposit',
    'transfer',
    'reversal'
);

CREATE TYPE public.cash_compartment_enum AS ENUM (
    'dispenser',
    'deposit_bin'
);

CREATE TYPE public.vault_action_enum AS ENUM (
    'restock',
    'unload'
);

CREATE TYPE public.admin_action_enum AS ENUM (
    'create_account',
    'change_status',
    'reset_pin',
    'issue_reversal'
);