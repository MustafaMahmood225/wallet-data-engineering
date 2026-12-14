-- 01_create_database.sql
-- Creates the empty wallet_db database. Safe to re-run.
-- Run: psql -U postgres -d postgres -f 01_operational_db/01_create_database.sql

-- FORCE disconnects open sessions (e.g. pgAdmin) so the drop works
DROP DATABASE IF EXISTS wallet_db WITH (FORCE);

CREATE DATABASE wallet_db
    WITH ENCODING = 'UTF8'
         TEMPLATE = template0;
