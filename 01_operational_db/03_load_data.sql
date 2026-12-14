-- 03_load_data.sql
-- Loads the 7 CSV files from data/ into wallet_db in one transaction. Safe to re-run.
-- Run from the project root: psql -U postgres -d wallet_db -f 01_operational_db/03_load_data.sql
-- Note: each \copy must stay on one line; HEADER true also skips the files' BOM.

\set ON_ERROR_STOP on
\timing on

BEGIN;

-- Empty all tables so rows are never duplicated
TRUNCATE purchase, cashout, transfers, transactions, cards, accounts, customers;

-- Load parents before children so foreign keys are satisfied
\echo 'Loading customers...'
\copy customers (customer_id, first_name, last_name, email, phone_number, date_of_birth, created_at, updated_at) FROM 'data/customers.csv' WITH (FORMAT csv, HEADER true, ENCODING 'UTF8')

\echo 'Loading accounts...'
\copy accounts (account_id, customer_id, account_number, account_type, currency_code, balance, status, opened_at, updated_at) FROM 'data/accounts.csv' WITH (FORMAT csv, HEADER true, ENCODING 'UTF8')

\echo 'Loading cards...'
\copy cards (card_id, account_id, card_number, card_type, expiry_month, expiry_year, cvv_hash, status, issued_at, updated_at) FROM 'data/cards.csv' WITH (FORMAT csv, HEADER true, ENCODING 'UTF8')

\echo 'Loading transactions...'
\copy transactions (transaction_id, account_id, card_id, reference_number, transaction_type, amount, currency_code, transaction_date, updated_at, status, description) FROM 'data/transactions.csv' WITH (FORMAT csv, HEADER true, ENCODING 'UTF8')

\echo 'Loading purchase...'
\copy purchase (purchase_id, card_id, merchant_name, merchant_category, merchant_country, auth_code, terminal_id) FROM 'data/purchase.csv' WITH (FORMAT csv, HEADER true, ENCODING 'UTF8')

\echo 'Loading cashout...'
\copy cashout (cashout_id, account_id, cashout_channel, fee_amount, fee_currency, cashout_amount, cashout_currency, cashout_date, location) FROM 'data/cashout.csv' WITH (FORMAT csv, HEADER true, ENCODING 'UTF8')

\echo 'Loading transfers...'
\copy transfers (transfer_id, source_account_id, destination_account_id, transfer_method, settled_at, note) FROM 'data/transfers.csv' WITH (FORMAT csv, HEADER true, ENCODING 'UTF8')

COMMIT;

-- Refresh table statistics after the bulk load
ANALYZE;
\echo 'Load complete.'
