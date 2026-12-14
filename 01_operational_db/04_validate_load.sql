-- 04_validate_load.sql
-- Checks the load is complete. Read-only; also works in pgAdmin.
-- Run: psql -U postgres -d wallet_db -f 01_operational_db/04_validate_load.sql

-- Check 1: row counts vs validation_summary.csv (expect all OK)
SELECT table_name, actual, expected,
       CASE WHEN actual = expected THEN 'OK' ELSE 'MISMATCH' END AS result
FROM (
              SELECT 'customers'    AS table_name, COUNT(*) AS actual, 10000  AS expected FROM customers
    UNION ALL SELECT 'accounts',     COUNT(*), 11000  FROM accounts
    UNION ALL SELECT 'cards',        COUNT(*), 16000  FROM cards
    UNION ALL SELECT 'transactions', COUNT(*), 225000 FROM transactions
    UNION ALL SELECT 'purchase',     COUNT(*), 75000  FROM purchase
    UNION ALL SELECT 'cashout',      COUNT(*), 75000  FROM cashout
    UNION ALL SELECT 'transfers',    COUNT(*), 75000  FROM transfers
) t;

-- Check 2: each transaction has exactly one matching subtype row (expect 75,000 per type)
SELECT t.transaction_type,
       COUNT(*)              AS transactions,
       COUNT(p.purchase_id)  AS matched_purchase,
       COUNT(c.cashout_id)   AS matched_cashout,
       COUNT(tr.transfer_id) AS matched_transfer
FROM transactions t
LEFT JOIN purchase  p  ON p.purchase_id  = t.reference_number
LEFT JOIN cashout   c  ON c.cashout_id   = t.reference_number
LEFT JOIN transfers tr ON tr.transfer_id = t.reference_number
GROUP BY t.transaction_type
ORDER BY 1;
