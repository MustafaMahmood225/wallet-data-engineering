-- 02_data_warehouse/01_create_warehouse.sql
-- Creates all warehouse objects in DuckDB. Safe to run on every ETL run (IF NOT EXISTS).

CREATE SCHEMA IF NOT EXISTS staging;   -- raw changed rows from PostgreSQL, replaced every run
CREATE SCHEMA IF NOT EXISTS dw;        -- the star schema

-- ================= STAGING =================
-- Same columns and types as the PostgreSQL tables. run_etl.py empties and refills them each run.
CREATE TABLE IF NOT EXISTS staging.customers (
    customer_id VARCHAR, first_name VARCHAR, last_name VARCHAR, email VARCHAR, phone_number VARCHAR,
    date_of_birth DATE, created_at TIMESTAMP, updated_at TIMESTAMP);
CREATE TABLE IF NOT EXISTS staging.accounts (
    account_id VARCHAR, customer_id VARCHAR, account_number VARCHAR, account_type VARCHAR,
    currency_code VARCHAR, balance DECIMAL(18,2), status VARCHAR, opened_at TIMESTAMP, updated_at TIMESTAMP);
CREATE TABLE IF NOT EXISTS staging.cards (
    card_id VARCHAR, account_id VARCHAR, card_number VARCHAR, card_type VARCHAR, expiry_month SMALLINT,
    expiry_year SMALLINT, cvv_hash VARCHAR, status VARCHAR, issued_at TIMESTAMP, updated_at TIMESTAMP);
CREATE TABLE IF NOT EXISTS staging.transactions (
    transaction_id VARCHAR, account_id VARCHAR, card_id VARCHAR, reference_number VARCHAR,
    transaction_type VARCHAR, amount DECIMAL(18,2), currency_code VARCHAR, transaction_date TIMESTAMP,
    updated_at TIMESTAMP, status VARCHAR, description VARCHAR);
CREATE TABLE IF NOT EXISTS staging.purchase (
    purchase_id VARCHAR, card_id VARCHAR, merchant_name VARCHAR, merchant_category VARCHAR,
    merchant_country VARCHAR, auth_code VARCHAR, terminal_id VARCHAR);
CREATE TABLE IF NOT EXISTS staging.cashout (
    cashout_id VARCHAR, account_id VARCHAR, cashout_channel VARCHAR, fee_amount DECIMAL(18,2),
    fee_currency VARCHAR, cashout_amount DECIMAL(18,2), cashout_currency VARCHAR,
    cashout_date TIMESTAMP, location VARCHAR);
CREATE TABLE IF NOT EXISTS staging.transfers (
    transfer_id VARCHAR, source_account_id VARCHAR, destination_account_id VARCHAR,
    transfer_method VARCHAR, settled_at TIMESTAMP, note VARCHAR);

-- ================= ETL CONTROL =================
-- One high-water mark per source table that has updated_at
CREATE TABLE IF NOT EXISTS dw.etl_watermark (
    table_name       VARCHAR PRIMARY KEY,
    last_updated_at  TIMESTAMP NOT NULL
);
INSERT OR IGNORE INTO dw.etl_watermark VALUES
    ('customers',    TIMESTAMP '1900-01-01'),
    ('accounts',     TIMESTAMP '1900-01-01'),
    ('cards',        TIMESTAMP '1900-01-01'),
    ('transactions', TIMESTAMP '1900-01-01');

CREATE SEQUENCE IF NOT EXISTS dw.seq_etl_run START 1;
CREATE TABLE IF NOT EXISTS dw.etl_run_log (
    run_id          BIGINT PRIMARY KEY DEFAULT nextval('dw.seq_etl_run'),
    started_at      TIMESTAMP,
    finished_at     TIMESTAMP,
    status          VARCHAR,
    rows_extracted  BIGINT,
    message         VARCHAR
);

-- ================= DIM_DATE =================
CREATE TABLE IF NOT EXISTS dw.dim_date (
    date_key      INTEGER PRIMARY KEY,   -- e.g. 20260131
    full_date     DATE NOT NULL,
    year          SMALLINT,
    quarter       SMALLINT,
    month         SMALLINT,
    month_name    VARCHAR,
    day_of_month  SMALLINT,
    day_name      VARCHAR,
    is_weekend    BOOLEAN                -- Iraq weekend = Friday + Saturday
);
INSERT OR IGNORE INTO dw.dim_date
SELECT CAST(strftime(d, '%Y%m%d') AS INTEGER),
       CAST(d AS DATE),
       year(d), quarter(d), month(d), monthname(d), day(d), dayname(d),
       dayofweek(d) IN (5, 6)            -- 0 = Sunday ... 5 = Friday, 6 = Saturday
FROM generate_series(TIMESTAMP '2020-01-01', TIMESTAMP '2030-12-31', INTERVAL 1 DAY) AS t(d);

-- ================= DIM_CUSTOMER (SCD2) =================
CREATE SEQUENCE IF NOT EXISTS dw.seq_customer_sk START 1;
CREATE TABLE IF NOT EXISTS dw.dim_customer (
    customer_sk          BIGINT PRIMARY KEY DEFAULT nextval('dw.seq_customer_sk'),
    customer_id          VARCHAR NOT NULL,
    first_name           VARCHAR,
    last_name            VARCHAR,
    full_name            VARCHAR,
    email                VARCHAR,
    phone_number         VARCHAR,
    date_of_birth        DATE,
    customer_created_at  TIMESTAMP,
    row_hash             VARCHAR NOT NULL,          -- fingerprint of tracked columns
    valid_from           TIMESTAMP NOT NULL,
    valid_to             TIMESTAMP NOT NULL DEFAULT TIMESTAMP '9999-12-31',
    is_current           BOOLEAN   NOT NULL DEFAULT TRUE
);
INSERT OR IGNORE INTO dw.dim_customer (customer_sk, customer_id, full_name, row_hash, valid_from)
VALUES (-1, 'UNKNOWN', 'Unknown', 'n/a', TIMESTAMP '1900-01-01');

-- ================= DIM_ACCOUNT (SCD2) =================
CREATE SEQUENCE IF NOT EXISTS dw.seq_account_sk START 1;
CREATE TABLE IF NOT EXISTS dw.dim_account (
    account_sk      BIGINT PRIMARY KEY DEFAULT nextval('dw.seq_account_sk'),
    account_id      VARCHAR NOT NULL,
    customer_id     VARCHAR,
    account_number  VARCHAR,
    account_type    VARCHAR,
    currency_code   VARCHAR,
    account_status  VARCHAR,
    opened_at       TIMESTAMP,
    row_hash        VARCHAR NOT NULL,
    valid_from      TIMESTAMP NOT NULL,
    valid_to        TIMESTAMP NOT NULL DEFAULT TIMESTAMP '9999-12-31',
    is_current      BOOLEAN   NOT NULL DEFAULT TRUE
);
INSERT OR IGNORE INTO dw.dim_account (account_sk, account_id, account_type, row_hash, valid_from)
VALUES (-1, 'UNKNOWN', 'Not applicable', 'n/a', TIMESTAMP '1900-01-01');

-- ================= DIM_CARD (SCD2) =================
CREATE SEQUENCE IF NOT EXISTS dw.seq_card_sk START 1;
CREATE TABLE IF NOT EXISTS dw.dim_card (
    card_sk             BIGINT PRIMARY KEY DEFAULT nextval('dw.seq_card_sk'),
    card_id             VARCHAR NOT NULL,
    account_id          VARCHAR,
    card_number_masked  VARCHAR,          -- '**** **** **** 1234' (full PAN never stored)
    card_type           VARCHAR,
    expiry_month        SMALLINT,
    expiry_year         SMALLINT,
    card_status         VARCHAR,
    issued_at           TIMESTAMP,
    row_hash            VARCHAR NOT NULL,
    valid_from          TIMESTAMP NOT NULL,
    valid_to            TIMESTAMP NOT NULL DEFAULT TIMESTAMP '9999-12-31',
    is_current          BOOLEAN   NOT NULL DEFAULT TRUE
);
INSERT OR IGNORE INTO dw.dim_card (card_sk, card_id, card_type, row_hash, valid_from)
VALUES (-1, 'UNKNOWN', 'Not applicable', 'n/a', TIMESTAMP '1900-01-01');

-- ================= DIM_MERCHANT =================
CREATE SEQUENCE IF NOT EXISTS dw.seq_merchant_sk START 1;
CREATE TABLE IF NOT EXISTS dw.dim_merchant (
    merchant_sk        BIGINT PRIMARY KEY DEFAULT nextval('dw.seq_merchant_sk'),
    merchant_name      VARCHAR NOT NULL,
    merchant_category  VARCHAR NOT NULL,
    merchant_country   VARCHAR NOT NULL
);
INSERT OR IGNORE INTO dw.dim_merchant VALUES (-1, 'Not applicable', 'Not applicable', 'Not applicable');

-- ================= FACT_TRANSACTION =================
-- Grain: one row per transaction. transaction_id uniqueness is guaranteed by the
-- ETL's delete-then-insert upsert and checked in 03_validate_warehouse.sql
-- (warehouses such as Snowflake/BigQuery also don't enforce PKs).
CREATE TABLE IF NOT EXISTS dw.fact_transaction (
    transaction_id           VARCHAR   NOT NULL,
    reference_number         VARCHAR   NOT NULL,
    transaction_type         VARCHAR   NOT NULL,
    transaction_status       VARCHAR   NOT NULL,
    date_key                 INTEGER   NOT NULL,
    transaction_ts           TIMESTAMP NOT NULL,
    customer_sk              BIGINT    NOT NULL,
    account_sk               BIGINT    NOT NULL,
    card_sk                  BIGINT    NOT NULL,
    merchant_sk              BIGINT    NOT NULL,
    counterparty_account_sk  BIGINT    NOT NULL,   -- transfer destination
    channel                  VARCHAR,              -- CARD / cash-out channel / transfer method
    amount                   DECIMAL(18,2) NOT NULL,
    fee_amount               DECIMAL(18,2) NOT NULL,
    currency_code            VARCHAR,
    auth_code                VARCHAR,
    terminal_id              VARCHAR,
    cashout_location         VARCHAR,
    transfer_note            VARCHAR,
    settled_at               TIMESTAMP,
    description              VARCHAR,
    source_updated_at        TIMESTAMP NOT NULL,
    etl_loaded_at            TIMESTAMP NOT NULL
);

-- ================= FACT_ACCOUNT_BALANCE =================
-- Grain: one row per account per observed balance (source updated_at)
CREATE TABLE IF NOT EXISTS dw.fact_account_balance (
    account_id  VARCHAR   NOT NULL,
    account_sk  BIGINT    NOT NULL,
    date_key    INTEGER   NOT NULL,
    as_of_ts    TIMESTAMP NOT NULL,
    balance     DECIMAL(18,2) NOT NULL
);