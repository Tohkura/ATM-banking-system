# ATM Banking System & Admin Control Panel

A simulated ATM banking system paired with a separate Admin Control Panel, backed by a security-hardened **Supabase (PostgreSQL)** database and built for a **C# (.NET / Visual Studio)** desktop front end.

Designed with real-world banking constraints in mind—including an append-only financial ledger, isolated physical cash compartments, deadlock-safe row locking, automatic audit triggers, and strict least-privilege Role-Based Access Control (RBAC).

---

## Architecture Overview

The system is separated into three distinct layers to enforce security and separation of concerns:

1. **Database Backend (`Supabase / PostgreSQL`)** — Houses all business logic inside atomic `SECURITY DEFINER` stored functions (RPCs), backed by strict `CHECK` constraints, `ENUM` types, foreign keys (`ON DELETE RESTRICT`), and default-deny Row Level Security (RLS).
2. **Customer ATM Client (`ATM.Client`)** — Connects via `Npgsql` using a dedicated least-privilege role (`atm_client_role`) restricted strictly to 7 customer RPCs.
3. **Admin Control Panel (`ATM.Admin`)** — Connects via `Npgsql` using a separate role (`atm_admin_role`) restricted to 12 administrative and monitoring RPCs, with zero permission to execute customer money-moving operations.

---

## Key Features & Engineering Highlights

### Financial Integrity & Immutability
* **Exact Decimal Math:** All monetary values use `NUMERIC(12, 2)` to eliminate floating-point rounding errors.
* **Append-Only Ledger:** Every withdrawal, deposit, transfer, and reversal writes one permanent row to `transactions` with a formatted receipt code (`TXN-YYYYMMDD-XXXXXX`) and frozen `balance_after` snapshots.
* **Compensating Reversals:** Admins cannot manually edit user balances. Corrections are handled strictly through `admin_reverse_transaction`, scoped to withdrawals and deposits, and protected against double-refunds by a `UNIQUE` self-referencing foreign key (`reference_transaction_id`).
* **Deadlock-Safe Concurrency:** Transfers lock both customer rows in deterministic `ORDER BY user_id ASC FOR UPDATE` order to prevent deadlocks during simultaneous transactions.

### Physical ATM Cash Simulation
* **Isolated Compartments:** Physical cash in `atm_cash_inventory` is split into `'dispenser'` (withdrawable cassettes) and `'deposit_bin'` (unverified customer deposits) across `1000`, `500`, and `100` PHP denominations.
* **Greedy Bill Dispensing:** `withdraw_funds` calculates optimal bill combinations (`1000` -> `500` -> `100`) under row-level locks (`FOR UPDATE`) and records the exact breakdown in `JSONB`.
* **Vault Controls:** Database constraints and RPC guards permit `'restock'` and `'unload'` on `'dispenser'`, while strictly blocking `'restock'` on `'deposit_bin'`.

### Security & Access Control
* **Default-Deny RLS:** Row Level Security is enabled on all 7 tables with zero permissive policies, sealing off direct table reads and writes from external roles.
* **Least-Privilege RBAC:** Direct access is revoked from `PUBLIC`, `anon`, and `authenticated`. Application permissions are isolated between `atm_client_role` (7 RPCs) and `atm_admin_role` (12 RPCs).
* **Credential Protection:** 6-digit customer PINs and admin passwords are salted and hashed with bcrypt (`pgcrypto`). Internal keys use random 128-bit `UUID`s (`gen_random_uuid()`) to prevent enumeration, and hashes are never returned by any RPC.
* **Dual-Layer Auditing:** An `AFTER UPDATE` trigger (`trg_log_atm_user_updates`) automatically logs customer profile changes to `user_update_logs` (redacting PIN hashes as `'[REDACTED]'`), while all privileged staff actions require a non-blank reason logged to `admin_audit_logs` or `cash_vault_logs`.

---

## Database Schema (7 Tables & 5 ENUMs)

> **Tip:** Replace the placeholder below with your screenshot from Supabase **Database -> Schema Visualizer** (`docs/erd.png`).

<!-- ![Database ERD](docs/erd.png) -->

| Table | Purpose |
| :--- | :--- |
| `atm_users` | Customer accounts, 10-digit `account_number`, bcrypt `pin_hash`, `balance`, and status (`active`, `frozen`, `closed`). |
| `admins` | Staff credentials and `is_active` soft-revoke flag, isolated from customer banking records. |
| `atm_cash_inventory` | Physical bill counts keyed by composite PK `(compartment, denomination)` across 6 seeded slots. |
| `transactions` | Append-only financial ledger with self-referencing reversals, `JSONB` bill breakdowns, and composite/partial indexes. |
| `user_update_logs` | Trigger-populated history of customer profile and redacted PIN updates. |
| `admin_audit_logs` | Mandatory-reason accountability log for account creation, status changes, PIN resets, and reversals. |
| `cash_vault_logs` | Physical cash restock and unload audit trail linked via composite FK to `atm_cash_inventory`. |

---

## Repository Structure

```text
ATM-banking-system/
├── supabase/
│   └── migrations/
│       ├── 20261202181000_extensions_and_enums.sql
│       ├── 20261202211500_create_atm_users.sql
│       ├── 20261202214000_create_admins.sql
│       ├── 20261202220500_create_atm_cash_inventory.sql
│       ├── 20261202224500_create_transactions.sql
│       ├── 20261202230500_create_audit_and_log_tables.sql
│       ├── 20261203214500_create_trigger_and_customer_rpcs.sql
│       ├── 20261203215500_create_admin_rpcs.sql
│       └── 20261203224000_rls_read_rpcs_and_roles.sql
├── src/                        # Visual Studio C# Solution (Planned)
│   ├── ATM.Core/               # Shared Npgsql models & RPC services
│   ├── ATM.Client/             # Customer ATM Desktop App
│   └── ATM.Admin/              # Admin Control Panel Desktop App
└── README.md
```

---

## Tech Stack

* **Database:** PostgreSQL (via Supabase), PL/pgSQL, `pgcrypto`
* **CI/CD:** GitHub-to-Supabase Automated Production Migrations
* **Application Layer (In Progress):** C#, .NET, Visual Studio, `Npgsql`

---

## Project Roadmap

- [x] **Phase 1: Database Architecture & Migrations** — 5 ENUMs, 7 normalized tables, composite/partial indexes, and 6-slot cash inventory seed.
- [x] **Phase 2: Business Logic & Triggers** — Automatic profile/PIN audit trigger and 23 `SECURITY DEFINER` RPCs (Customer, Admin, and Monitoring).
- [x] **Phase 3: Security Hardening** — Default-deny RLS on all tables, `PUBLIC` revocation, and least-privilege `atm_client_role` / `atm_admin_role` isolation.
- [ ] **Phase 4: C# Core Library (`ATM.Core`)** — `Npgsql` connection pooling, DTOs, and typed RPC service wrappers.
- [ ] **Phase 5: Desktop Front Ends (`ATM.Client` & `ATM.Admin`)** — Customer ATM interface and Admin Control Panel UI.

---

## Setup & Deployment Notes

1. **Automated Migrations:** Pushing any new timestamped `.sql` file to `supabase/migrations/` on `main` automatically deploys the migration to Supabase.
2. **Secrets Management:** Database login roles (`atm_client_login`, `atm_admin_login`) and initial admin credentials are provisioned directly in the Supabase SQL Editor and are **never** committed to version control.