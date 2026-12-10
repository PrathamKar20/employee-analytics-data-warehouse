"""Batch loader for synthesized HR employee & history CSVs into MySQL staging.

Reads ``employees_synthesized.csv`` and ``employee_history_synthesized.csv``,
validates data integrity before writing, connects to ``employee_staging`` via
``.env`` credentials, and inserts rows using ``executemany()`` in configurable
batches (default 5,000 rows) with explicit transaction control.
"""

from __future__ import annotations

import argparse
import logging
import os
import time
from pathlib import Path
from typing import Iterable, Sequence

import mysql.connector
import pandas as pd
from dotenv import load_dotenv

from synthesizer.synthesize import (
    DEFAULT_EMPLOYEES_OUT,
    DEFAULT_HISTORY_OUT,
    DEFAULT_RAW_CSV,
    EXTRA_OLTP_COLUMNS,
    HISTORY_COLUMNS,
    IBM_COLUMNS,
    validate_synthesized_data,
)

logging.basicConfig(
    level=logging.INFO,
    format="%(asctime)s [%(levelname)s] %(message)s",
)
logger = logging.getLogger(__name__)

STAGING_EMPLOYEE_COLUMNS: tuple[str, ...] = IBM_COLUMNS + EXTRA_OLTP_COLUMNS

STG_EMPLOYEES_INSERT_SQL = f"""
INSERT INTO stg_ibm_employees ({", ".join(STAGING_EMPLOYEE_COLUMNS)})
VALUES ({", ".join(["%s"] * len(STAGING_EMPLOYEE_COLUMNS))})
"""

STG_HISTORY_INSERT_SQL = """
INSERT INTO stg_employee_history (
    employee_id, department, job_role, job_level, monthly_income, effective_date
) VALUES (%s, %s, %s, %s, %s, %s)
"""


def _iter_batches(rows: Sequence[tuple], batch_size: int) -> Iterable[Sequence[tuple]]:
    """Yield fixed-size slices of rows for batched executemany()."""
    for start in range(0, len(rows), batch_size):
        yield rows[start : start + batch_size]


def _get_staging_connection() -> mysql.connector.MySQLConnection:
    """Create a MySQL connection to the staging schema using .env variables."""
    load_dotenv(".env", override=True)
    host = os.getenv("DB_HOST", "localhost")
    port = int(os.getenv("DB_PORT", "3306"))
    user = os.getenv("DB_USER")
    password = os.getenv("DB_PASSWORD")
    database = os.getenv("DB_NAME_STAGING", "employee_staging")

    if not user or password is None:
        raise RuntimeError("Missing DB_USER or DB_PASSWORD in .env configuration.")

    logger.info("Connecting to MySQL %s:%d schema '%s' as '%s'", host, port, database, user)
    conn = mysql.connector.connect(
        host=host,
        port=port,
        user=user,
        password=password,
        database=database,
        connection_timeout=30,
        autocommit=False,
    )
    return conn


def _prepare_employee_tuples(df: pd.DataFrame) -> list[tuple]:
    """Convert employee DataFrame columns (35 IBM + FirstName/LastName) to native Python tuples."""
    missing = [c for c in STAGING_EMPLOYEE_COLUMNS if c not in df.columns]
    if missing:
        raise ValueError(f"Employees DataFrame missing required staging columns: {missing}")

    sub = df[list(STAGING_EMPLOYEE_COLUMNS)]
    # Ensure native Python int/str types rather than NumPy scalars
    records: list[tuple] = []
    for row in sub.itertuples(index=False, name=None):
        records.append(tuple(int(v) if hasattr(v, "item") and not isinstance(v, str) else v for v in row))
    return records


def _prepare_history_tuples(df: pd.DataFrame) -> list[tuple]:
    """Convert history DataFrame columns to native Python tuples for stg_employee_history."""
    sub = df[list(HISTORY_COLUMNS)]
    records: list[tuple] = []
    for emp_id, dept, role, lvl, income, eff_date in sub.itertuples(index=False, name=None):
        records.append((int(emp_id), str(dept), str(role), int(lvl), float(income), str(eff_date)))
    return records


def load_staging(
    employees_csv: Path = DEFAULT_EMPLOYEES_OUT,
    history_csv: Path = DEFAULT_HISTORY_OUT,
    raw_csv: Path = DEFAULT_RAW_CSV,
    batch_size: int = 5000,
    truncate: bool = False,
) -> dict[str, int | float]:
    """Validate synthesized CSVs and batch-load them into employee_staging."""
    if batch_size <= 0:
        raise ValueError("batch_size must be positive.")
    if not employees_csv.exists():
        raise FileNotFoundError(f"Employees CSV not found: {employees_csv}")
    if not history_csv.exists():
        raise FileNotFoundError(f"History CSV not found: {history_csv}")

    logger.info("Reading synthesized CSVs (%s, %s)...", employees_csv, history_csv)
    employees_df = pd.read_csv(employees_csv)
    history_df = pd.read_csv(history_csv)

    if raw_csv.exists():
        raw_df = pd.read_csv(raw_csv)
        validate_synthesized_data(raw_df, employees_df, history_df)
        logger.info("Pre-load validation passed against raw IBM dataset and schema rules.")

    emp_rows = _prepare_employee_tuples(employees_df)
    hist_rows = _prepare_history_tuples(history_df)

    conn = _get_staging_connection()
    cur = conn.cursor()
    t0 = time.perf_counter()

    try:
        cur.execute("SELECT COUNT(*) FROM stg_ibm_employees")
        existing_emp = int(cur.fetchone()[0])
        cur.execute("SELECT COUNT(*) FROM stg_employee_history")
        existing_hist = int(cur.fetchone()[0])

        if (existing_emp > 0 or existing_hist > 0) and not truncate:
            raise RuntimeError(
                f"Staging tables already contain data (stg_ibm_employees={existing_emp}, "
                f"stg_employee_history={existing_hist}). Re-run with --truncate to perform a clean reload."
            )

        if truncate and (existing_emp > 0 or existing_hist > 0):
            logger.info(
                "Truncating staging tables per --truncate flag (employees=%d, history=%d)...",
                existing_emp,
                existing_hist,
            )
            cur.execute("TRUNCATE TABLE stg_employee_history")
            cur.execute("TRUNCATE TABLE stg_ibm_employees")

        logger.info("Inserting %d employee rows in batches of %d...", len(emp_rows), batch_size)
        emp_inserted = 0
        for batch in _iter_batches(emp_rows, batch_size):
            try:
                cur.executemany(STG_EMPLOYEES_INSERT_SQL, batch)
                conn.commit()
                emp_inserted += len(batch)
            except mysql.connector.Error:
                conn.rollback()
                logger.exception("Failed employee batch around row %d; transaction rolled back.", emp_inserted)
                raise

        logger.info("Inserting %d history rows in batches of %d...", len(hist_rows), batch_size)
        hist_inserted = 0
        for batch in _iter_batches(hist_rows, batch_size):
            try:
                cur.executemany(STG_HISTORY_INSERT_SQL, batch)
                conn.commit()
                hist_inserted += len(batch)
            except mysql.connector.Error:
                conn.rollback()
                logger.exception("Failed history batch around row %d; transaction rolled back.", hist_inserted)
                raise

        elapsed = time.perf_counter() - t0

        # Post-load verification queries
        cur.execute("SELECT COUNT(*), COUNT(DISTINCT EmployeeNumber) FROM stg_ibm_employees")
        db_emp_count, db_unique_emp = cur.fetchone()
        cur.execute("SELECT COUNT(*) FROM stg_employee_history")
        db_hist_count = cur.fetchone()[0]

        if int(db_emp_count) != len(employees_df) or int(db_hist_count) != len(history_df):
            raise RuntimeError(
                f"Row count mismatch after load! DB=({db_emp_count}, {db_hist_count}) "
                f"vs CSV=({len(employees_df)}, {len(history_df)})"
            )

        logger.info(
            "Staging load verified in %.2fs | stg_ibm_employees=%d (unique=%d) | stg_employee_history=%d",
            elapsed,
            db_emp_count,
            db_unique_emp,
            db_hist_count,
        )
        return {
            "employees_loaded": int(db_emp_count),
            "unique_employees": int(db_unique_emp),
            "history_loaded": int(db_hist_count),
            "elapsed_seconds": round(elapsed, 2),
        }
    finally:
        cur.close()
        conn.close()
        logger.info("MySQL connection closed cleanly.")


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description="Load synthesized HR CSVs into MySQL employee_staging.")
    parser.add_argument("--employees-csv", type=Path, default=DEFAULT_EMPLOYEES_OUT)
    parser.add_argument("--history-csv", type=Path, default=DEFAULT_HISTORY_OUT)
    parser.add_argument("--raw-csv", type=Path, default=DEFAULT_RAW_CSV)
    parser.add_argument("--batch-size", type=int, default=5000)
    parser.add_argument(
        "--truncate",
        action="store_true",
        help="Explicitly truncate staging tables before loading.",
    )
    return parser.parse_args()


def main() -> None:
    args = parse_args()
    load_staging(
        employees_csv=args.employees_csv,
        history_csv=args.history_csv,
        raw_csv=args.raw_csv,
        batch_size=args.batch_size,
        truncate=args.truncate,
    )


if __name__ == "__main__":
    main()
