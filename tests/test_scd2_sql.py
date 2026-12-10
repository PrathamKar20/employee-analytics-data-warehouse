"""Static and live MySQL verification tests for SCD Type 2 Dim_Employee procedures."""

from __future__ import annotations

import os
from pathlib import Path

import mysql.connector
import pytest
from dotenv import load_dotenv

OLAP_DDL_SQL = Path("sql/03_ddl_olap.sql")
SCD2_PROC_SQL = Path("sql/06_sp_scd2_employee.sql")


def test_scd2_ddl_and_procedure_definitions() -> None:
    ddl_text = OLAP_DDL_SQL.read_text(encoding="utf-8")
    proc_text = SCD2_PROC_SQL.read_text(encoding="utf-8")
    proc_upper = proc_text.upper()

    assert "attrition       CHAR(1)          NULL DEFAULT NULL" in ddl_text
    assert "overtime        CHAR(1)          NULL DEFAULT NULL" in ddl_text
    assert "CHECK (attrition IS NULL OR attrition IN ('Y', 'N'))" in ddl_text
    assert "CHECK (overtime IS NULL OR overtime IN ('Y', 'N'))" in ddl_text

    assert "CREATE PROCEDURE EMPLOYEE_DWH.SP_SCD2_DIM_EMPLOYEE_SINGLE(IN P_EMPLOYEE_ID INT)" in proc_upper
    assert "CREATE PROCEDURE EMPLOYEE_DWH.SP_SCD2_DIM_EMPLOYEE()" in proc_upper
    assert "DECLARE EXIT HANDLER FOR SQLEXCEPTION" in proc_upper
    assert "<=>" in proc_text
    assert "DECLARE CURSOR" not in proc_upper
    assert "LEAST(RH.HIRE_DATE, RH.EFFECTIVE_DATE)" in proc_upper


@pytest.mark.skipif(not Path(".env").exists(), reason="Local .env required for live MySQL verification")
def test_live_scd2_invariants_and_review_coverage() -> None:
    load_dotenv(".env", override=True)
    conn = mysql.connector.connect(
        host=os.getenv("DB_HOST", "localhost"),
        port=int(os.getenv("DB_PORT", "3306")),
        user=os.getenv("DB_USER"),
        password=os.getenv("DB_PASSWORD"),
        database=os.getenv("DB_NAME_DWH", "employee_dwh"),
        connection_timeout=30,
    )
    cur = conn.cursor()
    try:
        cur.execute(
            """
            SELECT ROUTINE_NAME
            FROM INFORMATION_SCHEMA.ROUTINES
            WHERE ROUTINE_SCHEMA = 'employee_dwh'
              AND ROUTINE_NAME IN ('sp_scd2_dim_employee', 'sp_scd2_dim_employee_single')
            """
        )
        assert {r[0] for r in cur.fetchall()} == {
            "sp_scd2_dim_employee",
            "sp_scd2_dim_employee_single",
        }

        # 1. Exactly one current row per OLTP employee
        cur.execute(
            """
            SELECT COUNT(*)
            FROM employee_oltp.Employees e
            LEFT JOIN (
                SELECT employee_id, SUM(is_current = 1) AS curr_cnt
                FROM Dim_Employee
                GROUP BY employee_id
            ) d ON d.employee_id = e.employee_id
            WHERE COALESCE(d.curr_cnt, 0) <> 1
            """
        )
        assert cur.fetchone()[0] == 0

        # 2. Historical versions do not fabricate attrition or overtime
        cur.execute(
            """
            SELECT COUNT(*)
            FROM Dim_Employee
            WHERE is_current = 0
              AND (attrition IS NOT NULL OR overtime IS NOT NULL)
            """
        )
        assert cur.fetchone()[0] == 0

        # 3. No invalid ranges, overlaps, or timeline gaps
        cur.execute("SELECT COUNT(*) FROM Dim_Employee WHERE end_date < start_date")
        assert cur.fetchone()[0] == 0

        cur.execute(
            """
            WITH ordered_versions AS (
                SELECT
                    employee_id,
                    start_date,
                    end_date,
                    LEAD(start_date) OVER (PARTITION BY employee_id ORDER BY start_date, employee_key) AS next_start
                FROM Dim_Employee
            )
            SELECT
                SUM(CASE WHEN next_start IS NOT NULL AND end_date >= next_start THEN 1 ELSE 0 END),
                SUM(CASE WHEN next_start IS NOT NULL AND DATE_ADD(end_date, INTERVAL 1 DAY) <> next_start THEN 1 ELSE 0 END)
            FROM ordered_versions
            """
        )
        overlaps, gaps = cur.fetchone()
        assert (overlaps or 0) == 0 and (gaps or 0) == 0

        # 4. Every OLTP Review matches exactly one Dim_Employee version
        cur.execute(
            """
            SELECT
                SUM(CASE WHEN cnt = 0 THEN 1 ELSE 0 END),
                SUM(CASE WHEN cnt > 1 THEN 1 ELSE 0 END)
            FROM (
                SELECT r.review_id, COUNT(d.employee_key) AS cnt
                FROM employee_oltp.Reviews r
                LEFT JOIN Dim_Employee d
                  ON d.employee_id = r.employee_id
                 AND r.review_date BETWEEN d.start_date AND d.end_date
                GROUP BY r.review_id
            ) m
            """
        )
        zero_m, multi_m = cur.fetchone()
        assert (zero_m or 0) == 0 and (multi_m or 0) == 0

        # 5. Single-employee idempotency preserves surrogate keys
        cur.execute(
            "SELECT employee_key, start_date, end_date, is_current FROM Dim_Employee WHERE employee_id = 35 ORDER BY start_date"
        )
        before = cur.fetchall()
        cur.callproc("sp_scd2_dim_employee_single", (35,))
        cur.execute(
            "SELECT employee_key, start_date, end_date, is_current FROM Dim_Employee WHERE employee_id = 35 ORDER BY start_date"
        )
        after = cur.fetchall()
        assert before == after
    finally:
        cur.close()
        conn.close()
