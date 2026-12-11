"""Static and live MySQL tests for Fact_PerformanceReviews and sp_run_full_etl."""

from __future__ import annotations

import os
from pathlib import Path

import mysql.connector
import pytest
from dotenv import load_dotenv

FACT_PROC_SQL = Path("sql/07_sp_facts_and_orchestrator.sql")


def _get_conn() -> mysql.connector.MySQLConnection:
    load_dotenv(".env", override=True)
    return mysql.connector.connect(
        host=os.getenv("DB_HOST", "localhost"),
        port=int(os.getenv("DB_PORT", "3306")),
        user=os.getenv("DB_USER"),
        password=os.getenv("DB_PASSWORD"),
        database=os.getenv("DB_NAME_DWH", "employee_dwh"),
        connection_timeout=60,
    )


def test_fact_and_orchestrator_definitions() -> None:
    text = FACT_PROC_SQL.read_text(encoding="utf-8")
    upper = text.upper()

    assert "CREATE PROCEDURE EMPLOYEE_DWH.SP_LOAD_FACT_REVIEWS()" in upper
    assert "CREATE PROCEDURE EMPLOYEE_DWH.SP_RUN_FULL_ETL()" in upper
    assert "SIGNAL SQLSTATE '45000'" in upper
    assert "COALESCE(R.PROJECT_ID, -1)" in upper
    assert "R.REVIEW_DATE BETWEEN DE.START_DATE AND DE.END_DATE" in upper
    assert "CASE WHEN E.ATTRITION = 'Y' THEN 1 ELSE 0 END" in upper
    assert "<=>" in text

    # Ensure sp_run_full_etl calls procedures in exact dependency order and has no outer START TRANSACTION
    orch_section = upper.split("CREATE PROCEDURE EMPLOYEE_DWH.SP_RUN_FULL_ETL()")[1]
    assert "START TRANSACTION" not in orch_section
    calls = [
        "CALL EMPLOYEE_DWH.SP_LOAD_DIM_DEPARTMENT()",
        "CALL EMPLOYEE_DWH.SP_LOAD_DIM_PROJECT()",
        "CALL EMPLOYEE_DWH.SP_SCD2_DIM_EMPLOYEE()",
        "CALL EMPLOYEE_DWH.SP_LOAD_FACT_REVIEWS()",
    ]
    positions = [orch_section.index(c) for c in calls]
    assert positions == sorted(positions)


@pytest.mark.skipif(not Path(".env").exists(), reason="Local .env required for live MySQL verification")
def test_live_fact_integrity_and_mappings() -> None:
    conn = _get_conn()
    cur = conn.cursor()
    try:
        cur.execute(
            """
            SELECT
                COUNT(*),
                COUNT(DISTINCT review_id),
                SUM(CASE WHEN project_key = -1 THEN 1 ELSE 0 END),
                SUM(CASE WHEN project_key <> -1 THEN 1 ELSE 0 END)
            FROM Fact_PerformanceReviews
            """
        )
        total, distinct_rev, no_proj, with_proj = cur.fetchone()
        assert total == 100_000
        assert distinct_rev == 100_000
        assert no_proj == 25_029
        assert with_proj == 74_971

        # Historical department accuracy vs SCD2 Dim_Employee
        cur.execute(
            """
            SELECT COUNT(*)
            FROM Fact_PerformanceReviews f
            INNER JOIN Dim_Employee de ON de.employee_key = f.employee_key
            INNER JOIN Dim_Department dd ON dd.department_key = f.department_key
            WHERE dd.department_id <> de.department_id
            """
        )
        assert cur.fetchone()[0] == 0

        # Measures and attrition_flag match OLTP source verbatim
        cur.execute(
            """
            SELECT COUNT(*)
            FROM Fact_PerformanceReviews f
            INNER JOIN employee_oltp.Reviews r ON r.review_id = f.review_id
            INNER JOIN employee_oltp.Employees e ON e.employee_id = r.employee_id
            WHERE f.performance_rating <> r.performance_rating
               OR f.job_satisfaction <> r.job_satisfaction
               OR f.work_life_balance <> r.work_life_balance
               OR f.environment_satisfaction <> r.environment_satisfaction
               OR f.attrition_flag <> (CASE WHEN e.attrition = 'Y' THEN 1 ELSE 0 END)
            """
        )
        assert cur.fetchone()[0] == 0
    finally:
        cur.close()
        conn.close()


@pytest.mark.skipif(not Path(".env").exists(), reason="Local .env required for live MySQL verification")
def test_corrected_review_updates_fact_preserving_fact_id() -> None:
    conn = _get_conn()
    cur = conn.cursor()
    cur.execute("SELECT performance_rating FROM employee_oltp.Reviews WHERE review_id = 1")
    orig_rating = int(cur.fetchone()[0])
    new_rating = 5 if orig_rating != 5 else 2

    cur.execute("SELECT fact_id, performance_rating FROM Fact_PerformanceReviews WHERE review_id = 1")
    orig_fact_id, fact_rating = cur.fetchone()
    assert fact_rating == orig_rating

    try:
        cur.execute(
            "UPDATE employee_oltp.Reviews SET performance_rating = %s WHERE review_id = 1",
            (new_rating,),
        )
        conn.commit()

        cur.callproc("sp_load_fact_reviews")

        cur.execute("SELECT fact_id, performance_rating FROM Fact_PerformanceReviews WHERE review_id = 1")
        updated_fact_id, updated_rating = cur.fetchone()
        assert updated_fact_id == orig_fact_id
        assert updated_rating == new_rating

        cur.execute("SELECT COUNT(*) FROM Fact_PerformanceReviews")
        assert cur.fetchone()[0] == 100_000
    finally:
        cur.execute(
            "UPDATE employee_oltp.Reviews SET performance_rating = %s WHERE review_id = 1",
            (orig_rating,),
        )
        conn.commit()
        cur.callproc("sp_load_fact_reviews")
        cur.close()
        conn.close()


@pytest.mark.skipif(not Path(".env").exists(), reason="Local .env required for live MySQL verification")
def test_invalid_review_date_aborts_and_rolls_back_fact_load() -> None:
    conn = _get_conn()
    cur = conn.cursor()
    cur.execute("SELECT COUNT(*), MAX(fact_id) FROM Fact_PerformanceReviews")
    count_before, max_id_before = cur.fetchone()

    temp_review_id = None
    try:
        cur.execute(
            """
            INSERT INTO employee_oltp.Reviews (
                employee_id, project_id, review_date,
                performance_rating, job_satisfaction, work_life_balance,
                environment_satisfaction, reviewer_comments
            ) VALUES (1, NULL, '2099-01-01', 3, 3, 3, 3, 'Temp invalid date test')
            """
        )
        temp_review_id = cur.lastrowid
        conn.commit()

        with pytest.raises(mysql.connector.Error) as exc_info:
            cur.callproc("sp_load_fact_reviews")
        assert exc_info.value.sqlstate == "45000"
        assert "Dim_Date" in str(exc_info.value)

        cur.execute("SELECT COUNT(*), MAX(fact_id) FROM Fact_PerformanceReviews")
        count_after, max_id_after = cur.fetchone()
        assert count_after == count_before
        assert max_id_after == max_id_before
    finally:
        if temp_review_id is not None:
            cur.execute("DELETE FROM employee_oltp.Reviews WHERE review_id = %s", (temp_review_id,))
            conn.commit()
        cur.close()
        conn.close()


@pytest.mark.skipif(not Path(".env").exists(), reason="Local .env required for live MySQL verification")
def test_full_etl_orchestrator_idempotency() -> None:
    conn = _get_conn()
    cur = conn.cursor()
    try:
        cur.execute("SELECT COUNT(*), MIN(fact_id), MAX(fact_id) FROM Fact_PerformanceReviews")
        fact_before = cur.fetchone()
        cur.execute("SELECT COUNT(*), MIN(employee_key), MAX(employee_key) FROM Dim_Employee")
        emp_before = cur.fetchone()

        cur.callproc("sp_run_full_etl")

        cur.execute("SELECT COUNT(*), MIN(fact_id), MAX(fact_id) FROM Fact_PerformanceReviews")
        fact_after = cur.fetchone()
        cur.execute("SELECT COUNT(*), MIN(employee_key), MAX(employee_key) FROM Dim_Employee")
        emp_after = cur.fetchone()

        assert fact_before == fact_after
        assert emp_before == emp_after
    finally:
        cur.close()
        conn.close()
