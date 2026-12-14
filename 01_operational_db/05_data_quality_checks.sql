-- 05_data_quality_checks.sql
-- Data-quality and business-rule checks on wallet_db. Read-only.
-- Numbers match the "Data observations" table in README.md.
-- Run: psql -U postgres -d wallet_db -f 01_operational_db/05_data_quality_checks.sql

-- #1 merchant_category contradicts the category inside merchant_name
SELECT COUNT(*) AS purchases,
       COUNT(*) FILTER (WHERE initcap(split_part(merchant_name, '_', 2)) <> merchant_category) AS category_mismatch
FROM purchase;

-- #1b merchants listed under more than one category
SELECT COUNT(*) AS merchants_with_many_categories
FROM (SELECT merchant_name FROM purchase GROUP BY merchant_name
      HAVING COUNT(DISTINCT merchant_category) > 1) x;

-- #2 transaction before the account was opened
SELECT COUNT(*) AS txn_before_account_opened
FROM transactions t JOIN accounts a ON a.account_id = t.account_id
WHERE t.transaction_date < a.opened_at;

-- #3 card transaction before the card was issued
SELECT COUNT(*) AS txn_before_card_issued
FROM transactions t JOIN cards c ON c.card_id = t.card_id
WHERE t.transaction_date < c.issued_at;

-- #4 card transaction after the card expired (valid until end of expiry month)
SELECT COUNT(*) AS txn_after_card_expiry
FROM transactions t JOIN cards c ON c.card_id = t.card_id
WHERE t.transaction_date >= make_date(c.expiry_year, c.expiry_month, 1) + INTERVAL '1 month';

-- #5 card status vs expiry date, as of the data's latest timestamp (2026-06-27)
SELECT COUNT(*) FILTER (WHERE status = 'ACTIVE'  AND make_date(expiry_year, expiry_month, 1) <  DATE '2026-06-01') AS active_but_expired,
       COUNT(*) FILTER (WHERE status = 'EXPIRED' AND make_date(expiry_year, expiry_month, 1) >= DATE '2026-06-01') AS expired_but_valid
FROM cards;

-- #6 active cards on non-active accounts
SELECT a.status AS account_status, COUNT(*) AS active_cards
FROM cards c JOIN accounts a ON a.account_id = c.account_id
WHERE c.status = 'ACTIVE'
GROUP BY a.status ORDER BY 1;

-- #7 card numbers that fail the Luhn checksum
SELECT COUNT(*) FILTER (WHERE luhn_sum % 10 <> 0) AS luhn_failures, COUNT(*) AS cards
FROM (
    SELECT c.card_id,
           SUM(CASE WHEN u.pos % 2 = 0
                    THEN CASE WHEN u.d * 2 > 9 THEN u.d * 2 - 9 ELSE u.d * 2 END
                    ELSE u.d END) AS luhn_sum
    FROM cards c,
         LATERAL (SELECT ord AS pos, digit::int AS d
                  FROM unnest(string_to_array(reverse(c.card_number), NULL)) WITH ORDINALITY AS x(digit, ord)) u
    GROUP BY c.card_id
) s;

-- #8 settled_at is filled even for transfers that did not settle
SELECT t.status, COUNT(*) AS transfers, COUNT(tr.settled_at) AS with_settled_at
FROM transfers tr JOIN transactions t ON t.reference_number = tr.transfer_id
GROUP BY t.status ORDER BY 1;

-- #9 destination account opened after the transfer
SELECT COUNT(*) AS dest_opened_after_transfer
FROM transfers tr JOIN accounts a ON a.account_id = tr.destination_account_id
WHERE a.opened_at > tr.settled_at;

-- #11 cash-out fees: fee >= amount, and fee range as % of amount
SELECT COUNT(*) FILTER (WHERE fee_amount >= cashout_amount) AS fee_ge_amount,
       ROUND(MIN(fee_amount / cashout_amount) * 100, 3)     AS min_fee_pct,
       ROUND(MAX(fee_amount / cashout_amount) * 100, 1)     AS max_fee_pct
FROM cashout;

-- #12 cash-out location city differs from the city in the description
SELECT COUNT(*) AS location_description_mismatch
FROM cashout c JOIN transactions t ON t.reference_number = c.cashout_id
WHERE position(split_part(c.location, ',', 1) IN t.description) = 0;

-- #13 card presence by cash-out channel
SELECT c.cashout_channel, (t.card_id IS NOT NULL) AS has_card, COUNT(*)
FROM cashout c JOIN transactions t ON t.reference_number = c.cashout_id
GROUP BY 1, 2 ORDER BY 1, 2;

-- #14 phone number shared by more than one customer
SELECT phone_number, string_agg(customer_id, ', ') AS customers
FROM customers GROUP BY phone_number HAVING COUNT(*) > 1;

-- #15 customers under 18 at sign-up / at account opening
SELECT COUNT(*) AS customers_under_18_at_signup
FROM customers WHERE age(created_at, date_of_birth::timestamp) < INTERVAL '18 years';

SELECT COUNT(*) AS accounts_opened_under_18
FROM accounts a JOIN customers c ON c.customer_id = a.customer_id
WHERE age(a.opened_at, c.date_of_birth::timestamp) < INTERVAL '18 years';

-- #16 duplicate auth codes / terminal ids
SELECT 'auth_code' AS col, COUNT(*) AS duplicated_values
FROM (SELECT auth_code FROM purchase GROUP BY auth_code HAVING COUNT(*) > 1) x
UNION ALL
SELECT 'terminal_id', COUNT(*)
FROM (SELECT terminal_id FROM purchase GROUP BY terminal_id HAVING COUNT(*) > 1) y;

-- Context: settled transactions by the card's CURRENT status (not necessarily an error)
SELECT c.status AS current_card_status, COUNT(*) AS settled_txns
FROM transactions t JOIN cards c ON c.card_id = t.card_id
WHERE t.status = 'SETTLED'
GROUP BY 1 ORDER BY 1;
