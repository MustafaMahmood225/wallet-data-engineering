-- 02_data_warehouse/test_incremental_update.sql
-- Simulates business activity in PostgreSQL. Run ONCE, then run run_etl.py again.
--   psql -U postgres -d wallet_db -f 02_data_warehouse/test_incremental_update.sql
BEGIN;

-- 1. Customer changes phone number          -> new SCD2 version in dim_customer
UPDATE customers SET phone_number = '+9647700000001', updated_at = now()
WHERE customer_id = 'CUS000001';

-- 2. Card gets blocked                       -> new SCD2 version in dim_card
UPDATE cards SET status = 'BLOCKED', updated_at = now()
WHERE card_id = 'CRD000002';

-- 3. A pending transaction settles           -> existing fact row is updated
UPDATE transactions SET status = 'SETTLED', updated_at = now()
WHERE transaction_id = (SELECT transaction_id FROM transactions
                        WHERE status = 'PENDING' ORDER BY transaction_id LIMIT 1);

-- 4. A brand-new purchase                    -> new fact row is inserted
INSERT INTO transactions (transaction_id, account_id, card_id, reference_number, transaction_type,
                          amount, currency_code, transaction_date, updated_at, status, description)
SELECT 'TXN900001', account_id, card_id, 'PUR900001', 'PURCHASE',
       150000.00, 'IQD', now(), now(), 'SETTLED', 'Purchase transaction in Baghdad'
FROM cards WHERE status = 'ACTIVE' AND card_id <> 'CRD000002'
ORDER BY card_id LIMIT 1;

INSERT INTO purchase (purchase_id, card_id, merchant_name, merchant_category, merchant_country, auth_code, terminal_id)
SELECT 'PUR900001', card_id, 'GENERIC_GROCERY_MERCHANT_00001', 'Grocery', 'Iraq', 'TEST01', 'TERM00000001'
FROM transactions WHERE transaction_id = 'TXN900001';

-- 5. The account balance changes             -> new row in fact_account_balance (no new dim version)
UPDATE accounts SET balance = balance - 150000.00, updated_at = now()
WHERE account_id = (SELECT account_id FROM transactions WHERE transaction_id = 'TXN900001');

COMMIT;