r"""
query.py - run a .sql file or a quoted query against warehouse.duckdb and print the results.
    .\.venv\Scripts\python.exe 02_data_warehouse/query.py 03_validate_warehouse.sql
    .\.venv\Scripts\python.exe 02_data_warehouse/query.py "SELECT * FROM dw.etl_watermark"
"""
import sys
from pathlib import Path

import duckdb

HERE = Path(__file__).resolve().parent

arg = sys.argv[1]
if arg.lower().endswith(".sql"):
    path = Path(arg) if Path(arg).exists() else HERE / arg
    text = path.read_text(encoding="utf-8")
else:
    text = arg

# drop comment lines, then run each statement separately
text = "\n".join(line for line in text.splitlines() if not line.strip().startswith("--"))
con = duckdb.connect(str(HERE / "warehouse.duckdb"), read_only=True)
for statement in [s.strip() for s in text.split(";") if s.strip()]:
    print("\n>>> " + statement.splitlines()[0])
    result = con.sql(statement)
    if result is not None:
        result.show()
con.close()