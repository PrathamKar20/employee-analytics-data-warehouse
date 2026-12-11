-- =============================================================================
-- 08_verify_analytics.sql
-- Purpose : Reconciliation and correctness checks for all analytical views in
--           08_analytics_queries.sql against OLTP & DWH base tables.
-- =============================================================================

USE employee_dwh;

-- 1. Verify all 7 analytical views exist in employee_dwh
SELECT TABLE_SCHEMA, TABLE_NAME, TABLE_TYPE
FROM INFORMATION_SCHEMA.TABLES
WHERE TABLE_SCHEMA = 'employee_dwh'
  AND TABLE_TYPE = 'VIEW'
ORDER BY TABLE_NAME;

-- 2. Reconcile Global KPI Summary vs OLTP base counts (expect all 0 diffs)
SELECT
    (v.total_employees - (SELECT COUNT(*) FROM employee_oltp.Employees)) AS diff_total_employees,
    (v.total_reviews   - (SELECT COUNT(*) FROM employee_oltp.Reviews))   AS diff_total_reviews,
    (v.attrition_count - (SELECT SUM(attrition = 'Y') FROM employee_oltp.Employees)) AS diff_attrition_count,
    (v.active_projects - (SELECT COUNT(*) FROM employee_oltp.Projects WHERE status = 'Active')) AS diff_active_projects
FROM vw_kpi_summary v;

-- 3. Reconcile Department KPI totals to 100,000 employees and 100,000 reviews
SELECT
    SUM(headcount) AS sum_dept_headcount,
    SUM(attrition_count) AS sum_dept_attrition,
    SUM(review_count) AS sum_dept_reviews
FROM vw_kpi_by_department;

-- 4. Reconcile YoY Performance Trend totals to Fact_PerformanceReviews (100,000)
SELECT
    MIN(year) AS min_year,
    MAX(year) AS max_year,
    SUM(review_count) AS total_yoy_reviews
FROM vw_yoy_performance_trend;

-- 5. Verify DENSE_RANK tie handling and Top-N filtering in vw_top_performers_by_department
SELECT
    department_name,
    rank_in_dept,
    COUNT(*) AS tied_employees,
    MIN(avg_rating) AS min_rating_at_rank,
    MAX(avg_rating) AS max_rating_at_rank
FROM vw_top_performers_by_department
WHERE rank_in_dept <= 3
GROUP BY department_name, rank_in_dept
ORDER BY department_name, rank_in_dept;

-- Verify no employee appears twice within the same department in vw_top_performers_by_department
SELECT COUNT(*) AS duplicate_emp_in_same_dept
FROM (
    SELECT department_name, employee_id, COUNT(*) AS cnt
    FROM vw_top_performers_by_department
    GROUP BY department_name, employee_id
    HAVING cnt > 1
) d;

-- 6. Reconcile Attrition Risk by Department vs OLTP Employees
SELECT
    v.department_name,
    v.headcount,
    v.attrition_count,
    v.attrition_rate,
    oltp.oltp_headcount,
    oltp.oltp_attrition_count,
    ROUND(100.0 * oltp.oltp_attrition_count / NULLIF(oltp.oltp_headcount, 0), 2) AS oltp_attrition_rate
FROM vw_attrition_risk_by_department v
INNER JOIN (
    SELECT
        d.department_name,
        COUNT(*) AS oltp_headcount,
        SUM(e.attrition = 'Y') AS oltp_attrition_count
    FROM employee_oltp.Employees e
    INNER JOIN employee_oltp.Departments d ON d.department_id = e.department_id
    GROUP BY d.department_name
) oltp
    ON oltp.department_name = v.department_name
ORDER BY v.department_name;

-- 7. Reconcile Project Bottlenecks against Assignments and Fact_PerformanceReviews
SELECT
    (SELECT COUNT(*) FROM vw_project_bottlenecks) AS view_project_count,
    (SELECT COUNT(*) FROM employee_oltp.Projects) AS oltp_project_count,
    (SELECT SUM(review_count) FROM vw_project_bottlenecks) AS view_project_reviews,
    (SELECT COUNT(*) FROM Fact_PerformanceReviews WHERE project_key <> -1) AS fact_assigned_reviews,
    (SELECT COUNT(*) FROM Fact_PerformanceReviews WHERE project_key = -1) AS fact_no_project_reviews;

-- 8. Verify Employee SCD2 History view completeness and chronological order
SELECT COUNT(*) AS non_monotonic_scd_versions
FROM (
    SELECT
        employee_id,
        start_date,
        LAG(end_date) OVER (PARTITION BY employee_id ORDER BY version_number) AS prev_end_date
    FROM vw_employee_scd_history
) t
WHERE prev_end_date IS NOT NULL
  AND DATE_ADD(prev_end_date, INTERVAL 1 DAY) <> start_date;
