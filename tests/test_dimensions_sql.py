"""Static and live MySQL tests for Dim_Department and Dim_Project procedures."""

from __future__ import annotations

import os
from pathlib import Path

import mysql.connector
import pytest
from dotenv import load_dotenv

DIM_PROC_SQL = Path("sql/05_sp_dimensions.sql")


def test_dimension_procedure_definitions_and_syntax() -> None:
    text = DIM_PROC_SQL.read_text(encoding="utf-8")
    upper = text.upper()

    assert "CREATE PROCEDURE EMPLOYEE_DWH.SP_LOAD_DIM_DEPARTMENT()" in upper
    assert "CREATE PROCEDURE EMPLOYEE_DWH.SP_LOAD_DIM_PROJECT()" in upper
    assert "DELIMITER //" in upper
    assert "DELIMITER ;" in upper
    assert "DECLARE EXIT HANDLER FOR SQLEXCEPTION" in upper
    assert "PROJECT_KEY <> -1" in upper
    assert "WHERE NOT EXISTS" in upper
    assert "ON DUPLICATE KEY UPDATE" not in upper


@pytest.mark.skipif(not Path(".env").exists(), reason="Local .env required for live MySQL verification")
def test_live_dimension_procedures_and_idempotency() -> None:
    load_dotenv(".env", override=True)
    conn = mysql.connector.connect(
        host=os.getenv("DB_HOST", "localhost"),
        port=int(os.getenv("DB_PORT", "3306")),
        user=os.getenv("DB_USER"),
        password=os.getenv("DB_PASSWORD"),
        database=os.getenv("DB_NAME_DWH", "employee_dwh"),
        connection_timeout=15,
    )
    cur = conn.cursor()
    try:
        cur.execute(
            """
            SELECT ROUTINE_NAME
            FROM INFORMATION_SCHEMA.ROUTINES
            WHERE ROUTINE_SCHEMA = 'employee_dwh'
              AND ROUTINE_NAME IN ('sp_load_dim_department', 'sp_load_dim_project')
            """
        )
        routines = {r[0] for r in cur.fetchall()}
        assert routines == {"sp_load_dim_department", "sp_load_dim_project"}

        cur.execute("SELECT department_id, department_key FROM Dim_Department ORDER BY department_id")
        dept_before = cur.fetchall()
        cur.execute("SELECT project_id, project_key FROM Dim_Project ORDER BY project_key")
        proj_before = cur.fetchall()

        cur.callproc("sp_load_dim_department")
        cur.callproc("sp_load_dim_project")

        cur.execute("SELECT department_id, department_key FROM Dim_Department ORDER BY department_id")
        dept_after = cur.fetchall()
        cur.execute("SELECT project_id, project_key FROM Dim_Project ORDER BY project_key")
        proj_after = cur.fetchall()

        assert dept_before == dept_after
        assert proj_before == proj_after

        # Verify No Project (-1) special row intact
        cur.execute(
            "SELECT project_key, project_id, project_name, status FROM Dim_Project WHERE project_key = -1"
        )
        assert cur.fetchall() == [(-1, -1, "No Project", "N/A")]

        # Verify zero missing or mismatched departments/projects vs OLTP
        cur.execute(
            """
            SELECT COUNT(*)
            FROM employee_oltp.Departments s
            LEFT JOIN employee_dwh.Dim_Department d ON d.department_id = s.department_id
            WHERE d.department_key IS NULL OR NOT (d.department_name <=> s.department_name)
            """
        )
        assert cur.fetchone()[0] == 0

        cur.execute(
            """
            SELECT COUNT(*)
            FROM employee_oltp.Projects s
            LEFT JOIN employee_dwh.Dim_Project d ON d.project_id = s.project_id
            WHERE d.project_key IS NULL
               OR NOT (d.project_name <=> s.project_name)
               OR NOT (d.status <=> s.status)
               OR NOT (d.start_date <=> s.start_date)
               OR NOT (d.end_date <=> s.end_date)
            """
        )
        assert cur.fetchone()[0] == 0
    finally:
        cur.close()
        conn.close()
