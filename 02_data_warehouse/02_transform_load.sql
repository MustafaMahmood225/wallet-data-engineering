-- 02_data_warehouse/02_transform_load.sql
-- TRANSFORM + LOAD. run_etl.py runs this file inside ONE transaction.
-- Order matters: dimensions -> facts -> watermarks.

-- =====================================================================
-- 1. DIM_CUSTOMER  (SCD Type 2)
-- =====================================================================
-- 1a. Clean incoming rows and fingerprint the columns whose history we track
CREATE OR REPLACE TEMP TABLE tmp_customer AS
SELECT customer_id,
       trim(first_name)                            AS first_name,
       trim(last_name)                             AS last_name,
       trim(first_name) || ' ' || trim(last_name)  AS full_name,
       lower(trim(email))                          AS email,
       trim(phone_number)                          AS phone_number,
       date_of_birth,
       created_at                                  AS customer_created_at,
       updated_at,
       md5(concat_ws('|', trim(first_name), trim(last_name), lower(trim(email)),
                          trim(phone_number), CAST(date_of_birth AS VARCHAR))) AS row_hash
FROM staging.customers;

-- 1b. Close the current version when a tracked column changed
UPDATE dw.dim_customer
SET valid_to = s.updated_at, is_current = FALSE
FROM tmp_customer s
WHERE dim_customer.customer_id = s.customer_id
  AND dim_customer.is_current
  AND dim_customer.row_hash <> s.row_hash;

-- 1c. Insert a new current version for brand-new customers and for those closed in 1b.
--     A customer's FIRST version starts at 1900-01-01 so that every historical
--     transaction finds a matching version in the point-in-time join.
INSERT INTO dw.dim_customer (customer_id, first_name, last_name, full_name, email, phone_number,
                             date_of_birth, customer_created_at, row_hash, valid_from)
SELECT s.customer_id, s.first_name, s.last_name, s.full_name, s.email, s.phone_number,
       s.date_of_birth, s.customer_created_at, s.row_hash,
       CASE WHEN EXISTS (SELECT 1 FROM dw.dim_customer d WHERE d.customer_id = s.customer_id)
            THEN s.updated_at ELSE TIMESTAMP '1900-01-01' END
FROM tmp_customer s
WHERE NOT EXISTS (SELECT 1 FROM dw.dim_customer d
                  WHERE d.customer_id = s.customer_id AND d.is_current);

-- =====================================================================
-- 2. DIM_ACCOUNT  (SCD Type 2) - balance is NOT tracked here (see fact_account_balance)
-- =====================================================================
CREATE OR REPLACE TEMP TABLE tmp_account AS
SELECT account_id, customer_id, account_number,
       upper(trim(account_type))  AS account_type,
       upper(trim(currency_code)) AS currency_code,
       upper(trim(status))        AS account_status,
       opened_at, updated_at,
       md5(concat_ws('|', customer_id, account_number, upper(trim(account_type)),
                          upper(trim(currency_code)), upper(trim(status)))) AS row_hash
FROM staging.accounts;

UPDATE dw.dim_account
SET valid_to = s.updated_at, is_current = FALSE
FROM tmp_account s
WHERE dim_account.account_id = s.account_id
  AND dim_account.is_current
  AND dim_account.row_hash <> s.row_hash;

INSERT INTO dw.dim_account (account_id, customer_id, account_number, account_type, currency_code,
                            account_status, opened_at, row_hash, valid_from)
SELECT s.account_id, s.customer_id, s.account_number, s.account_type, s.currency_code,
       s.account_status, s.opened_at, s.row_hash,
       CASE WHEN EXISTS (SELECT 1 FROM dw.dim_account d WHERE d.account_id = s.account_id)
            THEN s.updated_at ELSE TIMESTAMP '1900-01-01' END
FROM tmp_account s
WHERE NOT EXISTS (SELECT 1 FROM dw.dim_account d
                  WHERE d.account_id = s.account_id AND d.is_current);

-- =====================================================================
-- 3. DIM_CARD  (SCD Type 2) - mask the card number, never copy cvv_hash
-- =====================================================================
CREATE OR REPLACE TEMP TABLE tmp_card AS
SELECT card_id, account_id,
       '**** **** **** ' || right(card_number, 4) AS card_number_masked,
       upper(trim(card_type)) AS card_type,
       expiry_month, expiry_year,
       upper(trim(status))    AS card_status,
       issued_at, updated_at,
       md5(concat_ws('|', account_id, right(card_number, 4), upper(trim(card_type)),
                          CAST(expiry_month AS VARCHAR), CAST(expiry_year AS VARCHAR),
                          upper(trim(status)))) AS row_hash
FROM staging.cards;

UPDATE dw.dim_card
SET valid_to = s.updated_at, is_current = FALSE
FROM tmp_card s
WHERE dim_card.card_id = s.card_id
  AND dim_card.is_current
  AND dim_card.row_hash <> s.row_hash;

INSERT INTO dw.dim_card (card_id, account_id, card_number_masked, card_type, expiry_month,
                         expiry_year, card_status, issued_at, row_hash, valid_from)
SELECT s.card_id, s.account_id, s.card_number_masked, s.card_type, s.expiry_month,
       s.expiry_year, s.card_status, s.issued_at, s.row_hash,
       CASE WHEN EXISTS (SELECT 1 FROM dw.dim_card d WHERE d.card_id = s.card_id)
            THEN s.updated_at ELSE TIMESTAMP '1900-01-01' END
FROM tmp_card s
WHERE NOT EXISTS (SELECT 1 FROM dw.dim_card d
                  WHERE d.card_id = s.card_id AND d.is_current);

-- =====================================================================
-- 4. DIM_MERCHANT  (insert merchants we have not seen before)
-- =====================================================================
INSERT INTO dw.dim_merchant (merchant_name, merchant_category, merchant_country)
SELECT DISTINCT trim(p.merchant_name), trim(p.merchant_category),
                coalesce(trim(p.merchant_country), 'Unknown')
FROM staging.purchase p
WHERE NOT EXISTS (
    SELECT 1 FROM dw.dim_merchant m
    WHERE m.merchant_name     = trim(p.merchant_name)
      AND m.merchant_category = trim(p.merchant_category)
      AND m.merchant_country  = coalesce(trim(p.merchant_country), 'Unknown'));

-- =====================================================================
-- 5. FACT_TRANSACTION  (upsert = delete matching ids, insert new versions)
-- =====================================================================
CREATE OR REPLACE TEMP TABLE tmp_fact AS
SELECT
    t.transaction_id,
    t.reference_number,
    upper(t.transaction_type)                                AS transaction_type,
    upper(t.status)                                          AS transaction_status,
    CAST(strftime(t.transaction_date, '%Y%m%d') AS INTEGER)  AS date_key,
    t.transaction_date                                       AS transaction_ts,
    coalesce(dc.customer_sk, -1)                             AS customer_sk,
    coalesce(da.account_sk,  -1)                             AS account_sk,
    coalesce(dk.card_sk,     -1)                             AS card_sk,
    coalesce(dm.merchant_sk, -1)                             AS merchant_sk,
    coalesce(dcp.account_sk, -1)                             AS counterparty_account_sk,
    CASE upper(t.transaction_type)
         WHEN 'PURCHASE' THEN 'CARD'
         WHEN 'CASHOUT'  THEN co.cashout_channel
         WHEN 'TRANSFER' THEN tr.transfer_method
    END                                                      AS channel,
    t.amount,
    coalesce(co.fee_amount, 0)                               AS fee_amount,
    t.currency_code,
    p.auth_code,
    p.terminal_id,
    co.location                                              AS cashout_location,
    tr.note                                                  AS transfer_note,
    tr.settled_at,
    t.description,
    t.updated_at                                             AS source_updated_at,
    CAST(now() AS TIMESTAMP)                                 AS etl_loaded_at
FROM staging.transactions t
LEFT JOIN staging.purchase  p  ON p.purchase_id  = t.reference_number
LEFT JOIN staging.cashout   co ON co.cashout_id  = t.reference_number
LEFT JOIN staging.transfers tr ON tr.transfer_id = t.reference_number
-- Point-in-time joins: pick the dimension version that was valid WHEN the transaction happened
LEFT JOIN dw.dim_account da
       ON da.account_id = t.account_id
      AND t.transaction_date >= da.valid_from AND t.transaction_date < da.valid_to
LEFT JOIN dw.dim_customer dc
       ON dc.customer_id = da.customer_id
      AND t.transaction_date >= dc.valid_from AND t.transaction_date < dc.valid_to
LEFT JOIN dw.dim_card dk
       ON dk.card_id = t.card_id
      AND t.transaction_date >= dk.valid_from AND t.transaction_date < dk.valid_to
LEFT JOIN dw.dim_account dcp
       ON dcp.account_id = tr.destination_account_id
      AND t.transaction_date >= dcp.valid_from AND t.transaction_date < dcp.valid_to
LEFT JOIN dw.dim_merchant dm
       ON dm.merchant_name     = trim(p.merchant_name)
      AND dm.merchant_category = trim(p.merchant_category)
      AND dm.merchant_country  = coalesce(trim(p.merchant_country), 'Unknown');

DELETE FROM dw.fact_transaction
WHERE transaction_id IN (SELECT transaction_id FROM tmp_fact);

INSERT INTO dw.fact_transaction BY NAME
SELECT * FROM tmp_fact;

-- =====================================================================
-- 6. FACT_ACCOUNT_BALANCE  (append each newly observed balance)
-- =====================================================================
INSERT INTO dw.fact_account_balance (account_id, account_sk, date_key, as_of_ts, balance)
SELECT a.account_id, da.account_sk,
       CAST(strftime(a.updated_at, '%Y%m%d') AS INTEGER), a.updated_at, a.balance
FROM staging.accounts a
JOIN dw.dim_account da ON da.account_id = a.account_id AND da.is_current
WHERE NOT EXISTS (SELECT 1 FROM dw.fact_account_balance f
                  WHERE f.account_id = a.account_id AND f.as_of_ts = a.updated_at);

-- =====================================================================
-- 7. MOVE THE WATERMARKS (same transaction: if anything above failed, they don't move)
-- =====================================================================
UPDATE dw.etl_watermark SET last_updated_at = coalesce((SELECT max(updated_at) FROM staging.customers), last_updated_at)
WHERE table_name = 'customers';
UPDATE dw.etl_watermark SET last_updated_at = coalesce((SELECT max(updated_at) FROM staging.accounts), last_updated_at)
WHERE table_name = 'accounts';
UPDATE dw.etl_watermark SET last_updated_at = coalesce((SELECT max(updated_at) FROM staging.cards), last_updated_at)
WHERE table_name = 'cards';
UPDATE dw.etl_watermark SET last_updated_at = coalesce((SELECT max(updated_at) FROM staging.transactions), last_updated_at)
WHERE table_name = 'transactions';