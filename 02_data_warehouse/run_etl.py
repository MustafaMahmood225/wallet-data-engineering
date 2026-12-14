r"""
run_etl.py - incremental ETL from PostgreSQL (wallet_db) into DuckDB (warehouse.duckdb)

Run from the project root in PowerShell:
    $env:PGPASSWORD = "your_postgres_password"
    .\.venv\Scripts\python.exe 02_data_warehouse/run_etl.py

Steps:
  1. Create warehouse objects if missing      (01_create_warehouse.sql)
  2. EXTRACT changed rows from PostgreSQL to CSV files, then load them into staging
  3. TRANSFORM + LOAD the star schema in one transaction (02_transform_load.sql)

Safe to run any number of times: each run only processes rows whose updated_at
is newer than the watermark saved by the previous successful run.
"""
import os
import sys
from datetime import datetime
from pathlib import Path

import duckdb
import psycopg
from psycopg import sql

HERE = Path(__file__).resolve().parent
WAREHOUSE_FILE = HERE / "warehouse.duckdb"
EXTRACT_DIR = HERE / "extract"  # CSV files exported from PostgreSQL, overwritten every run
# libpq connection string; the password comes from the PGPASSWORD environment variable
PG_CONN = os.environ.get("PG_CONN", "host=localhost port=5432 dbname=wallet_db user=postgres")

# staging table -> (which watermark to use, PostgreSQL query). {wm} becomes the watermark.
# The subtype tables have no updated_at, so they follow their parent transaction.
EXTRACT_QUERIES = {
    "customers":    ("customers",    "SELECT * FROM customers WHERE updated_at > {wm}"),
    "accounts":     ("accounts",     "SELECT * FROM accounts WHERE updated_at > {wm}"),
    "cards":        ("cards",        "SELECT * FROM cards WHERE updated_at > {wm}"),
    "transactions": ("transactions", "SELECT * FROM transactions WHERE updated_at > {wm}"),
    "purchase":     ("transactions", "SELECT p.* FROM purchase p "
                                     "JOIN transactions t ON t.reference_number = p.purchase_id "
                                     "WHERE t.updated_at > {wm}"),
    "cashout":      ("transactions", "SELECT c.* FROM cashout c "
                                     "JOIN transactions t ON t.reference_number = c.cashout_id "
                                     "WHERE t.updated_at > {wm}"),
    "transfers":    ("transactions", "SELECT tr.* FROM transfers tr "
                                     "JOIN transactions t ON t.reference_number = tr.transfer_id "
                                     "WHERE t.updated_at > {wm}"),
}
DW_TABLES = ["dim_date", "dim_customer", "dim_account", "dim_card", "dim_merchant",
             "fact_transaction", "fact_account_balance"]


def run_sql_file(con, filename):
    print(f"   - running {filename}")
    con.execute((HERE / filename).read_text(encoding="utf-8"))


def count_rows(con, table):
    return con.execute(f"SELECT count(*) FROM {table}").fetchall()[0][0]


def export_to_csv(cur, query, watermark, csv_path):
    """Run one extract query in PostgreSQL and stream the result into a CSV file."""
    select = sql.SQL(query).format(wm=sql.Literal(watermark))
    copy_stmt = sql.SQL("COPY ({}) TO STDOUT WITH (FORMAT csv, HEADER true)").format(select)
    with open(csv_path, "wb") as f, cur.copy(copy_stmt) as copy:
        for chunk in copy:
            f.write(chunk)


def load_csv_into_staging(con, table, csv_path):
    """Replace the contents of staging.<table> with the rows in the CSV file."""
    con.execute(f"DELETE FROM staging.{table}")
    con.execute(
        f"INSERT INTO staging.{table} BY NAME "
        f"SELECT * FROM read_csv('{csv_path.as_posix()}', header = true, all_varchar = true)"
    )
    return count_rows(con, f"staging.{table}")


def extract(con):
    """EXTRACT: copy rows changed since the last run from PostgreSQL into DuckDB staging."""
    EXTRACT_DIR.mkdir(exist_ok=True)
    watermarks = dict(con.execute("SELECT table_name, last_updated_at FROM dw.etl_watermark").fetchall())
    total = 0
    with psycopg.connect(PG_CONN) as pg:
        # read-only, and one consistent snapshot of the source for all 7 queries
        pg.read_only = True
        pg.isolation_level = psycopg.IsolationLevel.REPEATABLE_READ
        with pg.cursor() as cur:
            for table, (watermark_name, query) in EXTRACT_QUERIES.items():
                csv_path = EXTRACT_DIR / f"{table}.csv"
                export_to_csv(cur, query, watermarks[watermark_name], csv_path)
                n = load_csv_into_staging(con, table, csv_path)
                total += n
                print(f"     staging.{table:<14}{n:>10,}")
    return total


def log_run(con, started, status, rows, message=""):
    con.execute(
        "INSERT INTO dw.etl_run_log (started_at, finished_at, status, rows_extracted, message) "
        "VALUES (?, ?, ?, ?, ?)",
        [started, datetime.now(), status, rows, message[:500]],
    )


def main():
    started = datetime.now()
    print(f"ETL started {started:%Y-%m-%d %H:%M:%S}")
    con = duckdb.connect(str(WAREHOUSE_FILE))

    print("1) Create warehouse objects (only if missing)")
    run_sql_file(con, "01_create_warehouse.sql")

    rows_extracted = 0
    try:
        print("2) EXTRACT changed rows from PostgreSQL into staging")
        rows_extracted = extract(con)

        print("3) TRANSFORM + LOAD (one transaction: all or nothing)")
        con.execute("BEGIN TRANSACTION")
        try:
            run_sql_file(con, "02_transform_load.sql")
            con.execute("COMMIT")
        except Exception:
            con.execute("ROLLBACK")
            raise
    except Exception as exc:
        log_run(con, started, "FAILED", rows_extracted, str(exc))
        print(f"ETL FAILED: {exc}")
        sys.exit(1)

    log_run(con, started, "SUCCESS", rows_extracted)
    print("4) Warehouse row counts")
    for t in DW_TABLES:
        print(f"     dw.{t:<22}{count_rows(con, 'dw.' + t):>10,}")
    print(f"ETL finished in {(datetime.now() - started).total_seconds():.1f}s")
    con.close()


if __name__ == "__main__":
    main()
