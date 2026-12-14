-- 02_create_tables.sql
-- Creates the 7 tables from erd_diagram.jpg, plus checks and indexes. Safe to re-run.
-- Run: psql -U postgres -d wallet_db -f 01_operational_db/02_create_tables.sql

\set ON_ERROR_STOP on

DROP TABLE IF EXISTS purchase, cashout, transfers, transactions, cards, accounts, customers CASCADE;

-- One row per customer
CREATE TABLE customers (
    customer_id    VARCHAR(200) PRIMARY KEY,
    first_name     VARCHAR(100) NOT NULL,
    last_name      VARCHAR(100) NOT NULL,
    email          VARCHAR(255) UNIQUE,
    phone_number   VARCHAR(30)  NOT NULL,
    date_of_birth  DATE         NOT NULL,
    created_at     TIMESTAMP    NOT NULL,
    updated_at     TIMESTAMP    NOT NULL
);

-- A customer owns one or more accounts
CREATE TABLE accounts (
    account_id     VARCHAR(200)   PRIMARY KEY,
    customer_id    VARCHAR(200)   NOT NULL REFERENCES customers (customer_id),
    account_number VARCHAR(34)    UNIQUE,            -- max IBAN length
    account_type   VARCHAR(50)    NOT NULL,
    currency_code  CHAR(3)        NOT NULL,
    balance        NUMERIC(18,2)  NOT NULL,          -- exact type for money
    status         VARCHAR(20)    NOT NULL,
    opened_at      TIMESTAMP      NOT NULL,
    updated_at     TIMESTAMP      NOT NULL
);

-- An account has zero or more cards
CREATE TABLE cards (
    card_id        VARCHAR(200) PRIMARY KEY,
    account_id     VARCHAR(200) NOT NULL REFERENCES accounts (account_id),
    card_number    VARCHAR(19)  UNIQUE,
    card_type      VARCHAR(20)  NOT NULL,
    expiry_month   SMALLINT     NOT NULL CHECK (expiry_month BETWEEN 1 AND 12),
    expiry_year    SMALLINT     NOT NULL,
    cvv_hash       VARCHAR(255) NOT NULL,
    status         VARCHAR(20)  NOT NULL,
    issued_at      TIMESTAMP    NOT NULL,
    updated_at     TIMESTAMP    NOT NULL
);

-- Parent table: common fields of every transaction ("transaction" is an SQL keyword)
CREATE TABLE transactions (
    transaction_id    VARCHAR(200)  PRIMARY KEY,
    account_id        VARCHAR(200)  NOT NULL REFERENCES accounts (account_id),
    card_id           VARCHAR(200)  NULL     REFERENCES cards (card_id),   -- NULL when no card is used
    reference_number  VARCHAR(200)  NOT NULL UNIQUE,                       -- links to the subtype row
    transaction_type  VARCHAR(30)   NOT NULL,
    amount            NUMERIC(18,2) NOT NULL CHECK (amount > 0),
    currency_code     CHAR(3)       NOT NULL,
    transaction_date  TIMESTAMP     NOT NULL,
    updated_at        TIMESTAMP     NOT NULL,
    status            VARCHAR(20)   NOT NULL,
    description       VARCHAR(255)  NULL
);

-- Subtypes: each PK is also an FK to transactions.reference_number (1-to-1)

-- Card purchase details
CREATE TABLE purchase (
    purchase_id        VARCHAR(200) PRIMARY KEY REFERENCES transactions (reference_number),
    card_id            VARCHAR(200) NOT NULL REFERENCES cards (card_id),
    merchant_name      VARCHAR(255) NOT NULL,
    merchant_category  VARCHAR(100) NOT NULL,
    merchant_country   VARCHAR(100) NULL,
    auth_code          VARCHAR(50)  NULL,
    terminal_id        VARCHAR(50)  NULL
);

-- Cash withdrawal details
CREATE TABLE cashout (
    cashout_id        VARCHAR(200)  PRIMARY KEY REFERENCES transactions (reference_number),
    account_id        VARCHAR(200)  NOT NULL REFERENCES accounts (account_id),
    cashout_channel   VARCHAR(30)   NOT NULL,
    fee_amount        NUMERIC(18,2) NOT NULL CHECK (fee_amount >= 0),
    fee_currency      CHAR(3)       NOT NULL,
    cashout_amount    NUMERIC(18,2) NOT NULL CHECK (cashout_amount > 0),
    cashout_currency  CHAR(3)       NOT NULL,
    cashout_date      TIMESTAMP     NOT NULL,
    location          VARCHAR(255)  NULL
);

-- Account-to-account transfer details
CREATE TABLE transfers (
    transfer_id             VARCHAR(200) PRIMARY KEY REFERENCES transactions (reference_number),
    source_account_id       VARCHAR(200) NOT NULL REFERENCES accounts (account_id),
    destination_account_id  VARCHAR(200) NOT NULL REFERENCES accounts (account_id),
    transfer_method         VARCHAR(30)  NOT NULL,
    settled_at              TIMESTAMP    NOT NULL,
    note                    VARCHAR(255) NULL,
    CHECK (source_account_id <> destination_account_id)   -- no transfers to self
);

-- Indexes on foreign keys (faster joins) and updated_at (faster incremental ETL)
CREATE INDEX ix_accounts_customer_id      ON accounts (customer_id);
CREATE INDEX ix_cards_account_id          ON cards (account_id);
CREATE INDEX ix_transactions_account_id   ON transactions (account_id);
CREATE INDEX ix_transactions_card_id      ON transactions (card_id);
CREATE INDEX ix_transactions_date         ON transactions (transaction_date);
CREATE INDEX ix_purchase_card_id          ON purchase (card_id);
CREATE INDEX ix_cashout_account_id        ON cashout (account_id);
CREATE INDEX ix_transfers_source          ON transfers (source_account_id);
CREATE INDEX ix_transfers_destination     ON transfers (destination_account_id);
CREATE INDEX ix_customers_updated_at      ON customers (updated_at);
CREATE INDEX ix_accounts_updated_at       ON accounts (updated_at);
CREATE INDEX ix_cards_updated_at          ON cards (updated_at);
CREATE INDEX ix_transactions_updated_at   ON transactions (updated_at);
