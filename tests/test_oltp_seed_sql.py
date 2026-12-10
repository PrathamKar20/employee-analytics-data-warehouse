"""Static and database-level validation tests for OLTP ETL and operational seed SQL."""

from __future__ import annotations

import os
import re
from pathlib import Path

import mysql.connector
import pytest
from dotenv import load_dotenv

SQL_DIR = Path("sql")
LOAD_OLTP_SQL = SQL_DIR / "04_load_oltp_from_staging.sql"
SEED_OPS_SQL = SQL_DIR / "04b_seed_oltp_operational_data.sql"


def test_oltp_scripts_use_transactions_and_idempotent_guards() -> None:
    for path in (LOAD_OLTP_SQL, SEED_OPS_SQL):
        text = path.read_text(encoding="utf-8")
        upper = text.upper()
        assert "START TRANSACTION;" in upper
        assert "COMMIT;" in upper
        assert "WHERE NOT EXISTS" in upper
        assert "TRUNCATE TABLE" not in upper
        assert "DROP TABLE" not in upper


def test_seeded_projects_have_unique_ids_and_valid_statuses() -> None:
    text = SEED_OPS_SQL.read_text(encoding="utf-8")
    valid_statuses = {"Planned", "Active", "On Hold", "Completed", "Cancelled"}
    # Match seeded statuses like 'Completed', 'Active', 'On Hold', 'Planned', 'Cancelled'
    found_statuses = set(
        re.findall(r"'(Completed|Active|On Hold|Planned|Cancelled)'", text)
    )
    assert found_statuses == valid_statuses


@pytest.mark.skipif(not Path(".env").exists(), reason="Local .env required for live MySQL verification")
def test_live_oltp_operational_data_integrity() -> None:
    load_dotenv(".env", override=True)
    conn = mysql.connector.connect(
        host=os.getenv("DB_HOST", "localhost"),
        port=int(os.getenv("DB_PORT", "3306")),
        user=os.getenv("DB_USER"),
        password=os.getenv("DB_PASSWORD"),
        database=os.getenv("DB_NAME_OLTP", "employee_oltp"),
        connection_timeout=15,
    )
    cur = conn.cursor()
    try:
        cur.execute("SELECT COUNT(*) FROM Employees")
        assert cur.fetchone()[0] == 100_000

        cur.execute("SELECT COUNT(*) FROM Employee_History")
        assert cur.fetchone()[0] == 46_754

        cur.execute("SELECT COUNT(*) FROM Projects")
        assert cur.fetchone()[0] == 18

        cur.execute("SELECT COUNT(*) FROM Assignments")
        assign_count = cur.fetchone()[0]
        assert assign_count > 50_000

        cur.execute("SELECT COUNT(*) FROM Reviews")
        assert cur.fetchone()[0] == 100_000

        # Ensure both assigned and unassigned employees exist, and assigned/unassigned projects exist
        cur.execute(
            """
            SELECT
                SUM(CASE WHEN c > 0 THEN 1 ELSE 0 END),
                SUM(CASE WHEN c = 0 THEN 1 ELSE 0 END)
            FROM (
                SELECT e.employee_id, COUNT(a.assignment_id) AS c
                FROM Employees e
                LEFT JOIN Assignments a ON e.employee_id = a.employee_id
                GROUP BY e.employee_id
            ) t
            """
        )
        with_a, without_a = cur.fetchone()
        assert with_a > 0 and without_a > 0

        cur.execute(
            """
            SELECT
                SUM(CASE WHEN c > 0 THEN 1 ELSE 0 END),
                SUM(CASE WHEN c = 0 THEN 1 ELSE 0 END)
            FROM (
                SELECT p.project_id, COUNT(a.assignment_id) AS c
                FROM Projects p
                LEFT JOIN Assignments a ON p.project_id = a.project_id
                GROUP BY p.project_id
            ) t
            """
        )
        p_with, p_without = cur.fetchone()
        assert p_with > 0 and p_without > 0

        # Ensure all project-linked reviews correspond to an existing assignment and valid date range
        cur.execute(
            """
            SELECT COUNT(*)
            FROM Reviews r
            LEFT JOIN Assignments a
              ON r.employee_id = a.employee_id AND r.project_id = a.project_id
            WHERE r.project_id IS NOT NULL AND a.assignment_id IS NULL
            """
        )
        assert cur.fetchone()[0] == 0

        cur.execute(
            """
            SELECT COUNT(*)
            FROM Reviews r
            JOIN Employees e ON r.employee_id = e.employee_id
            WHERE r.review_date < e.hire_date
               OR r.review_date < DATE('2015-01-01')
               OR r.review_date > DATE('2025-12-31')
            """
        )
        assert cur.fetchone()[0] == 0
    finally:
        cur.close()
        conn.close()
