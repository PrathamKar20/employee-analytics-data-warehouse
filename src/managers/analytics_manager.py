"""OLAP Star Schema Analytics manager querying employee_dwh views."""

from __future__ import annotations

from typing import Any

import pandas as pd

from src.managers.base_manager import BaseManager


class AnalyticsManager(BaseManager):
    """Read-only analytical query manager backed by verified SQL views in employee_dwh."""

    def kpi_summary(self) -> dict[str, Any]:
        """Return global workforce and review KPIs from vw_kpi_summary."""
        row = self.fetch_one(
            """
            SELECT total_employees, total_reviews, avg_rating,
                   attrition_count, attrition_rate, active_projects
            FROM vw_kpi_summary
            """,
            schema="dwh",
        )
        if not row:
            return {
                "total_employees": 0,
                "total_reviews": 0,
                "avg_rating": 0.0,
                "attrition_count": 0,
                "attrition_rate": 0.0,
                "active_projects": 0,
            }
        return {
            "total_employees": int(row["total_employees"] or 0),
            "total_reviews": int(row["total_reviews"] or 0),
            "avg_rating": float(row["avg_rating"] or 0.0),
            "attrition_count": int(row["attrition_count"] or 0),
            "attrition_rate": float(row["attrition_rate"] or 0.0),
            "active_projects": int(row["active_projects"] or 0),
        }

    def yoy_performance_trend(self, department: str | None = None) -> pd.DataFrame:
        """Return year-over-year performance ratings & counts from vw_yoy_performance_trend."""
        cols = (
            "year",
            "department_name",
            "review_count",
            "avg_rating",
            "prev_year_avg_rating",
            "yoy_rating_delta",
        )
        sql = """
        SELECT year, department_name, review_count, avg_rating,
               prev_year_avg_rating, yoy_rating_delta
        FROM vw_yoy_performance_trend
        """
        params: tuple[Any, ...] = ()
        if department is not None and str(department).strip():
            sql += " WHERE department_name = %s"
            params = (str(department).strip(),)
        sql += " ORDER BY year ASC, department_name ASC"
        return self.fetch_df(sql, params, schema="dwh", columns=cols)

    def top_performers_by_department(self, top_n: int = 3) -> pd.DataFrame:
        """Return top-ranked employees per department via DENSE_RANK().

        ``top_n`` filters on rank position (``rank_in_dept <= top_n``), so ties at
        a given rating rank are preserved and may yield more than ``top_n`` rows.
        """
        if int(top_n) <= 0:
            raise ValueError("top_n must be a positive integer.")

        cols = (
            "department_name",
            "employee_id",
            "full_name",
            "review_count",
            "avg_rating",
            "rank_in_dept",
        )
        sql = """
        SELECT department_name, employee_id, full_name,
               review_count, avg_rating, rank_in_dept
        FROM vw_top_performers_by_department
        WHERE rank_in_dept <= %s
        ORDER BY department_name ASC, rank_in_dept ASC,
                 review_count DESC, full_name ASC, employee_id ASC
        """
        return self.fetch_df(sql, (int(top_n),), schema="dwh", columns=cols)

    def attrition_risk_by_department(self) -> pd.DataFrame:
        """Return observed department attrition, overtime, and satisfaction metrics.

        Note: Metrics reflect observed snapshot attrition outcomes in the source
        dataset, NOT predictions of future attrition. Using this outcome as a
        predictive feature on historical reviews can introduce target leakage.
        """
        cols = (
            "department_name",
            "headcount",
            "attrition_count",
            "attrition_rate",
            "overtime_count",
            "overtime_pct",
            "avg_satisfaction",
            "avg_work_life_balance",
            "avg_environment_satisfaction",
        )
        sql = """
        SELECT department_name, headcount, attrition_count, attrition_rate,
               overtime_count, overtime_pct, avg_satisfaction,
               avg_work_life_balance, avg_environment_satisfaction
        FROM vw_attrition_risk_by_department
        ORDER BY attrition_rate DESC, department_name ASC
        """
        return self.fetch_df(sql, schema="dwh", columns=cols)

    def project_bottlenecks(self) -> pd.DataFrame:
        """Return project workload, allocation, and review-coverage metrics."""
        cols = (
            "project_id",
            "project_name",
            "status",
            "assigned_count",
            "avg_allocation_pct",
            "review_count",
            "avg_rating",
            "review_coverage_pct",
            "workload_rank",
            "bottleneck_indicator",
        )
        sql = """
        SELECT project_id, project_name, status, assigned_count,
               avg_allocation_pct, review_count, avg_rating,
               review_coverage_pct, workload_rank, bottleneck_indicator
        FROM vw_project_bottlenecks
        ORDER BY workload_rank ASC, project_id ASC
        """
        return self.fetch_df(sql, schema="dwh", columns=cols)

    def employee_scd_history(self, employee_id: int) -> pd.DataFrame:
        """Return all chronological SCD Type 2 versions for ``employee_id``."""
        cols = (
            "employee_key",
            "employee_id",
            "full_name",
            "version_number",
            "department_id",
            "department_name",
            "job_role",
            "job_level",
            "monthly_income",
            "attrition",
            "overtime",
            "start_date",
            "end_date",
            "is_current",
            "snapshot_source_note",
        )
        sql = """
        SELECT employee_key, employee_id, full_name, version_number,
               department_id, department_name, job_role, job_level,
               monthly_income, attrition, overtime, start_date, end_date,
               is_current, snapshot_source_note
        FROM vw_employee_scd_history
        WHERE employee_id = %s
        ORDER BY start_date ASC, employee_key ASC
        """
        return self.fetch_df(sql, (int(employee_id),), schema="dwh", columns=cols)
