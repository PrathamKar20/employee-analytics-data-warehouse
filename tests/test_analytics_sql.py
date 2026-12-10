"""Static and live MySQL tests for analytical views and queries (08_analytics_queries.sql)."""

from __future__ import annotations

import os
from pathlib import Path

import mysql.connector
import pytest
from dotenv import load_dotenv

ANALYTICS_SQL = Path("sql/08_analytics_queries.sql")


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


def test_analytics_sql_structure_and_techniques() -> None:
    text = ANALYTICS_SQL.read_text(encoding="utf-8")
    upper = text.upper()

    for view_name in (
        "VW_KPI_SUMMARY",
        "VW_KPI_BY_DEPARTMENT",
        "VW_YOY_PERFORMANCE_TREND",
        "VW_TOP_PERFORMERS_BY_DEPARTMENT",
        "VW_ATTRITION_RISK_BY_DEPARTMENT",
        "VW_PROJECT_BOTTLENECKS",
        "VW_EMPLOYEE_SCD_HISTORY",
    ):
        assert f"CREATE OR REPLACE VIEW EMPLOYEE_DWH.{view_name}" in upper

    assert "WITH " in upper
    assert "DENSE_RANK() OVER" in upper
    assert "ROW_NUMBER() OVER" in upper
    assert "LAG(" in upper
    assert "HAVING " in upper
    assert "NULLIF(" in upper
    assert "IS_CURRENT = 1" in upper


@pytest.mark.skipif(not Path(".env").exists(), reason="Local .env required for live MySQL verification")
def test_live_analytics_views_reconcile_with_oltp_and_dwh() -> None:
    conn = _get_conn()
    cur = conn.cursor(dictionary=True)
    try:
        # 1. Global KPI summary
        cur.execute("SELECT * FROM vw_kpi_summary")
        kpi = cur.fetchone()
        assert kpi["total_employees"] == 100_000
        assert kpi["total_reviews"] == 100_000
        assert int(kpi["attrition_count"]) == 16_211
        assert float(kpi["attrition_rate"]) == pytest.approx(16.21, abs=0.01)
        assert kpi["active_projects"] == 10

        # 2. Department KPI totals reconcile to 100k employees & 100k reviews
        cur.execute(
            "SELECT SUM(headcount) AS h, SUM(review_count) AS r, SUM(attrition_count) AS a FROM vw_kpi_by_department"
        )
        dept_tot = cur.fetchone()
        assert int(dept_tot["h"]) == 100_000
        assert int(dept_tot["r"]) == 100_000
        assert int(dept_tot["a"]) == 16_211

        # 3. YoY trend reconciles and supports department filtering
        cur.execute("SELECT SUM(review_count) AS total_yoy FROM vw_yoy_performance_trend")
        assert int(cur.fetchone()["total_yoy"]) == 100_000

        cur.execute(
            "SELECT year, avg_rating, prev_year_avg_rating, yoy_rating_delta "
            "FROM vw_yoy_performance_trend WHERE department_name = 'Sales' ORDER BY year"
        )
        sales_yoy = cur.fetchall()
        assert len(sales_yoy) == 7
        assert sales_yoy[0]["prev_year_avg_rating"] is None
        for row in sales_yoy[1:]:
            expected = round(float(row["avg_rating"]) - float(row["prev_year_avg_rating"]), 4)
            assert float(row["yoy_rating_delta"]) == pytest.approx(expected, abs=1e-4)

        # 4. Top performers DENSE_RANK ties and no duplicate employees per department
        cur.execute(
            """
            SELECT COUNT(*) AS dupes FROM (
                SELECT department_name, employee_id, COUNT(*) AS c
                FROM vw_top_performers_by_department
                GROUP BY department_name, employee_id
                HAVING c > 1
            ) t
            """
        )
        assert cur.fetchone()["dupes"] == 0

        cur.execute(
            """
            SELECT department_name, rank_in_dept, MIN(avg_rating) AS mn, MAX(avg_rating) AS mx, COUNT(*) AS cnt
            FROM vw_top_performers_by_department
            WHERE rank_in_dept <= 3
            GROUP BY department_name, rank_in_dept
            """
        )
        top_ranks = cur.fetchall()
        assert len(top_ranks) > 0
        for row in top_ranks:
            assert 1 <= row["rank_in_dept"] <= 3
            assert row["mn"] == row["mx"]  # All tied performers at same rank share identical avg_rating

        # 5. Attrition risk reconciles with OLTP Employees
        cur.execute(
            """
            SELECT v.department_name, v.headcount, v.attrition_count,
                   o.oltp_hc, o.oltp_att
            FROM vw_attrition_risk_by_department v
            JOIN (
                SELECT d.department_name, COUNT(*) AS oltp_hc, SUM(e.attrition = 'Y') AS oltp_att
                FROM employee_oltp.Employees e
                JOIN employee_oltp.Departments d ON d.department_id = e.department_id
                GROUP BY d.department_name
            ) o ON o.department_name = v.department_name
            """
        )
        att_rows = cur.fetchall()
        assert len(att_rows) == 3
        for row in att_rows:
            assert int(row["headcount"]) == int(row["oltp_hc"])
            assert int(row["attrition_count"]) == int(row["oltp_att"])

        # 6. Project bottlenecks reconcile to Projects & assigned Fact reviews
        cur.execute(
            "SELECT COUNT(*) AS p_cnt, SUM(review_count) AS rev_sum FROM vw_project_bottlenecks"
        )
        proj = cur.fetchone()
        assert int(proj["p_cnt"]) == 18
        assert int(proj["rev_sum"]) == 74_971

        # 7. Employee SCD2 history chronological & complete for employee_id = 35
        cur.execute(
            "SELECT * FROM vw_employee_scd_history WHERE employee_id = 35 ORDER BY start_date ASC"
        )
        hist = cur.fetchall()
        assert len(hist) == 4
        assert [r["version_number"] for r in hist] == [1, 2, 3, 4]
        for r in hist[:-1]:
            assert r["is_current"] == 0
            assert r["attrition"] is None
            assert r["overtime"] is None
        assert hist[-1]["is_current"] == 1
        assert hist[-1]["attrition"] in ("Y", "N")
        assert hist[-1]["overtime"] in ("Y", "N")
    finally:
        cur.close()
        conn.close()
