-- 02_data_warehouse/03_validate_warehouse.sql
-- 1. Row counts (first run: fact = 225000, dims = source counts)
SELECT 'fact_transaction' AS table_name, count(*) AS row_count FROM dw.fact_transaction
UNION ALL SELECT 'dim_customer (current)', count(*) FROM dw.dim_customer WHERE is_current AND customer_sk <> -1
UNION ALL SELECT 'dim_account (current)',  count(*) FROM dw.dim_account  WHERE is_current AND account_sk  <> -1
UNION ALL SELECT 'dim_card (current)',     count(*) FROM dw.dim_card     WHERE is_current AND card_sk     <> -1
UNION ALL SELECT 'dim_merchant',           count(*) FROM dw.dim_merchant WHERE merchant_sk <> -1;

-- 2. No duplicate transactions (expect 0)
SELECT count(*) - count(DISTINCT transaction_id) AS duplicate_transactions FROM dw.fact_transaction;

-- 3. Every fact row found its dimensions (expect all 0)
SELECT count(*) FILTER (WHERE account_sk  = -1) AS missing_account,
       count(*) FILTER (WHERE customer_sk = -1) AS missing_customer,
       count(*) FILTER (WHERE transaction_type = 'PURCHASE' AND card_sk     = -1) AS purchase_missing_card,
       count(*) FILTER (WHERE transaction_type = 'PURCHASE' AND merchant_sk = -1) AS purchase_missing_merchant,
       count(*) FILTER (WHERE transaction_type = 'TRANSFER' AND counterparty_account_sk = -1) AS transfer_missing_destination
FROM dw.fact_transaction;

-- 4. Only one current version per business key (expect no rows)
SELECT customer_id, count(*) AS current_versions FROM dw.dim_customer
WHERE is_current GROUP BY customer_id HAVING count(*) > 1;

-- 5. Totals: compare with the same GROUP BY on transactions in PostgreSQL
SELECT transaction_type, transaction_status, count(*) AS n, sum(amount) AS total_amount
FROM dw.fact_transaction GROUP BY ALL ORDER BY ALL;

-- 6. Watermarks and recent runs
SELECT * FROM dw.etl_watermark;
SELECT * FROM dw.etl_run_log ORDER BY run_id DESC LIMIT 5;

-- 7. Example business question: settled purchase volume by month and category
SELECT d.year, d.month, m.merchant_category, count(*) AS purchases, sum(f.amount) AS volume
FROM dw.fact_transaction f
JOIN dw.dim_date d     ON d.date_key = f.date_key
JOIN dw.dim_merchant m ON m.merchant_sk = f.merchant_sk
WHERE f.transaction_type = 'PURCHASE' AND f.transaction_status = 'SETTLED'
GROUP BY ALL ORDER BY ALL LIMIT 20;