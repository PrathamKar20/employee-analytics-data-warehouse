-- =============================================================================
-- 08_analytics_queries.sql
-- Purpose : Define analytical Star Schema views and reference queries in
--           employee_dwh for KPI summaries, Year-over-Year trends, top
--           performers (DENSE_RANK), observed attrition breakdown, project
--           bottlenecks, and employee SCD Type 2 history.
--
-- Correctness & Semantic Guarantees:
--   1. Current headcount and current attrition counts filter Dim_Employee on
--      is_current = 1 so SCD Type 2 historical versions are never double-counted.
--   2. Review-based aggregations read Fact_PerformanceReviews joined to
--      Dim_Department (which reflects the employee's department at review_date)
--      and Dim_Date, never overriding historical review attribution with the
--      employee's current department.
--   3. Attrition metrics reflect observed source-snapshot outcomes, NOT a
--      predictive model of future attrition.
--   4. Historical Dim_Employee versions (is_current = 0) retain NULL for
--      attrition and overtime because Employee_History does not record them.
--   5. Division-by-zero is guarded via NULLIF(..., 0) across all ratios.
-- Target  : MySQL 8.0
-- =============================================================================

USE employee_dwh;

-- =============================================================================
-- A1. Global KPI Summary View (supports AnalyticsManager.kpi_summary)
-- =============================================================================
CREATE OR REPLACE VIEW employee_dwh.vw_kpi_summary AS
WITH emp_kpis AS (
    SELECT
        COUNT(*) AS total_employees,
        SUM(CASE WHEN attrition = 'Y' THEN 1 ELSE 0 END) AS attrition_count,
        ROUND(
            100.0 * SUM(CASE WHEN attrition = 'Y' THEN 1 ELSE 0 END) / NULLIF(COUNT(*), 0),
            2
        ) AS attrition_rate
    FROM employee_dwh.Dim_Employee
    WHERE is_current = 1
),
review_kpis AS (
    SELECT
        COUNT(*) AS total_reviews,
        ROUND(AVG(performance_rating), 4) AS avg_rating
    FROM employee_dwh.Fact_PerformanceReviews
),
project_kpis AS (
    SELECT
        COUNT(*) AS active_projects
    FROM employee_dwh.Dim_Project
    WHERE project_key <> -1
      AND status = 'Active'
)
SELECT
    e.total_employees,
    r.total_reviews,
    r.avg_rating,
    e.attrition_count,
    e.attrition_rate,
    p.active_projects
FROM emp_kpis e
CROSS JOIN review_kpis r
CROSS JOIN project_kpis p;

-- =============================================================================
-- A2. Department KPI Summary View
--     Reconciles current headcount (100,000) and point-in-time reviews (100,000)
-- =============================================================================
CREATE OR REPLACE VIEW employee_dwh.vw_kpi_by_department AS
WITH curr_dept_emp AS (
    SELECT
        department_id,
        COUNT(*) AS headcount,
        SUM(CASE WHEN attrition = 'Y' THEN 1 ELSE 0 END) AS attrition_count,
        ROUND(
            100.0 * SUM(CASE WHEN attrition = 'Y' THEN 1 ELSE 0 END) / NULLIF(COUNT(*), 0),
            2
        ) AS attrition_rate
    FROM employee_dwh.Dim_Employee
    WHERE is_current = 1
    GROUP BY department_id
),
dept_reviews AS (
    SELECT
        dd.department_id,
        COUNT(*) AS review_count,
        ROUND(AVG(f.performance_rating), 4) AS avg_rating
    FROM employee_dwh.Fact_PerformanceReviews f
    INNER JOIN employee_dwh.Dim_Department dd
        ON dd.department_key = f.department_key
    GROUP BY dd.department_id
)
SELECT
    dd.department_id,
    dd.department_name,
    COALESCE(ce.headcount, 0) AS headcount,
    COALESCE(ce.attrition_count, 0) AS attrition_count,
    COALESCE(ce.attrition_rate, 0.00) AS attrition_rate,
    COALESCE(dr.review_count, 0) AS review_count,
    dr.avg_rating
FROM employee_dwh.Dim_Department dd
LEFT JOIN curr_dept_emp ce
    ON ce.department_id = dd.department_id
LEFT JOIN dept_reviews dr
    ON dr.department_id = dd.department_id
ORDER BY dd.department_name;

-- =============================================================================
-- B. Year-over-Year Performance Trend View (with LAG() YoY delta)
--    Uses Dim_Date and historical Dim_Department attribution at review_date.
--    Supports AnalyticsManager.yoy_performance_trend(department=None).
-- =============================================================================
CREATE OR REPLACE VIEW employee_dwh.vw_yoy_performance_trend AS
WITH yearly_dept AS (
    SELECT
        dt.year,
        dd.department_name,
        COUNT(*) AS review_count,
        ROUND(AVG(f.performance_rating), 4) AS avg_rating
    FROM employee_dwh.Fact_PerformanceReviews f
    INNER JOIN employee_dwh.Dim_Date dt
        ON dt.date_key = f.date_key
    INNER JOIN employee_dwh.Dim_Department dd
        ON dd.department_key = f.department_key
    GROUP BY dt.year, dd.department_name
)
SELECT
    year,
    department_name,
    review_count,
    avg_rating,
    LAG(avg_rating) OVER (
        PARTITION BY department_name
        ORDER BY year ASC
    ) AS prev_year_avg_rating,
    ROUND(
        avg_rating - LAG(avg_rating) OVER (
            PARTITION BY department_name
            ORDER BY year ASC
        ),
        4
    ) AS yoy_rating_delta
FROM yearly_dept
ORDER BY year ASC, department_name ASC;

-- =============================================================================
-- C. Top Performers by Department View (DENSE_RANK + ROW_NUMBER tie-breaker)
--    Aggregates Fact_PerformanceReviews by unique business employee_id within
--    each review-time department so multiple SCD2 versions never appear as
--    duplicate employees. Uses DENSE_RANK() so ties share the same rank.
--    Supports AnalyticsManager.top_performers_by_department(top_n=3).
-- =============================================================================
CREATE OR REPLACE VIEW employee_dwh.vw_top_performers_by_department AS
WITH emp_dept_perf AS (
    SELECT
        dd.department_name,
        de.employee_id,
        MAX(de.full_name) AS full_name,
        COUNT(*) AS review_count,
        ROUND(AVG(f.performance_rating), 4) AS avg_rating
    FROM employee_dwh.Fact_PerformanceReviews f
    INNER JOIN employee_dwh.Dim_Employee de
        ON de.employee_key = f.employee_key
    INNER JOIN employee_dwh.Dim_Department dd
        ON dd.department_key = f.department_key
    GROUP BY dd.department_name, de.employee_id
    HAVING COUNT(*) >= 1
)
SELECT
    department_name,
    employee_id,
    full_name,
    review_count,
    avg_rating,
    DENSE_RANK() OVER (
        PARTITION BY department_name
        ORDER BY avg_rating DESC
    ) AS rank_in_dept,
    ROW_NUMBER() OVER (
        PARTITION BY department_name
        ORDER BY avg_rating DESC, review_count DESC, full_name ASC, employee_id ASC
    ) AS tie_breaker_seq
FROM emp_dept_perf;

-- =============================================================================
-- D. Observed Attrition Breakdown by Department View
--    Uses is_current = 1 Dim_Employee rows for current headcount, attrition,
--    and overtime percentages, paired with review-level satisfaction metrics.
--    Note: Reports observed snapshot outcomes, NOT future attrition predictions.
--    Supports AnalyticsManager.attrition_risk_by_department().
-- =============================================================================
CREATE OR REPLACE VIEW employee_dwh.vw_attrition_risk_by_department AS
WITH curr_emp_metrics AS (
    SELECT
        department_id,
        department_name,
        COUNT(*) AS headcount,
        SUM(CASE WHEN attrition = 'Y' THEN 1 ELSE 0 END) AS attrition_count,
        ROUND(
            100.0 * SUM(CASE WHEN attrition = 'Y' THEN 1 ELSE 0 END) / NULLIF(COUNT(*), 0),
            2
        ) AS attrition_rate,
        SUM(CASE WHEN overtime = 'Y' THEN 1 ELSE 0 END) AS overtime_count,
        ROUND(
            100.0 * SUM(CASE WHEN overtime = 'Y' THEN 1 ELSE 0 END) / NULLIF(COUNT(*), 0),
            2
        ) AS overtime_pct
    FROM employee_dwh.Dim_Employee
    WHERE is_current = 1
    GROUP BY department_id, department_name
),
dept_sat AS (
    SELECT
        dd.department_id,
        ROUND(AVG(f.job_satisfaction), 4) AS avg_satisfaction,
        ROUND(AVG(f.work_life_balance), 4) AS avg_work_life_balance,
        ROUND(AVG(f.environment_satisfaction), 4) AS avg_environment_satisfaction
    FROM employee_dwh.Fact_PerformanceReviews f
    INNER JOIN employee_dwh.Dim_Department dd
        ON dd.department_key = f.department_key
    GROUP BY dd.department_id
)
SELECT
    c.department_name,
    c.headcount,
    c.attrition_count,
    c.attrition_rate,
    c.overtime_count,
    c.overtime_pct,
    s.avg_satisfaction,
    s.avg_work_life_balance,
    s.avg_environment_satisfaction
FROM curr_emp_metrics c
LEFT JOIN dept_sat s
    ON s.department_id = c.department_id
ORDER BY c.attrition_rate DESC, c.department_name ASC;

-- =============================================================================
-- E. Project Bottlenecks View
--    Reconciles Dim_Project with employee_oltp.Assignments (assigned_count,
--    avg_allocation_pct) and Fact_PerformanceReviews (review_count, avg_rating).
--    Transparent workload & review-coverage indicators without fabricated metrics.
--    Supports AnalyticsManager.project_bottlenecks().
-- =============================================================================
CREATE OR REPLACE VIEW employee_dwh.vw_project_bottlenecks AS
WITH assignment_stats AS (
    SELECT
        a.project_id,
        COUNT(DISTINCT a.employee_id) AS assigned_count,
        ROUND(AVG(a.allocation_pct), 2) AS avg_allocation_pct
    FROM employee_oltp.Assignments a
    GROUP BY a.project_id
),
review_stats AS (
    SELECT
        dp.project_id,
        COUNT(*) AS review_count,
        ROUND(AVG(f.performance_rating), 4) AS avg_rating
    FROM employee_dwh.Fact_PerformanceReviews f
    INNER JOIN employee_dwh.Dim_Project dp
        ON dp.project_key = f.project_key
    WHERE dp.project_key <> -1
    GROUP BY dp.project_id
)
SELECT
    dp.project_id,
    dp.project_name,
    dp.status,
    COALESCE(ast.assigned_count, 0) AS assigned_count,
    ast.avg_allocation_pct,
    COALESCE(rst.review_count, 0) AS review_count,
    rst.avg_rating,
    ROUND(
        100.0 * COALESCE(rst.review_count, 0) / NULLIF(COALESCE(ast.assigned_count, 0), 0),
        2
    ) AS review_coverage_pct,
    DENSE_RANK() OVER (
        ORDER BY COALESCE(ast.avg_allocation_pct, 0) DESC, COALESCE(ast.assigned_count, 0) DESC
    ) AS workload_rank,
    CASE
        WHEN COALESCE(ast.assigned_count, 0) = 0 THEN 'Unstaffed'
        WHEN COALESCE(rst.review_count, 0) = 0 THEN 'Unreviewed Staffed Project'
        WHEN ast.avg_allocation_pct >= 64.00 THEN 'High Avg Allocation (>=64%)'
        WHEN (100.0 * rst.review_count / NULLIF(ast.assigned_count, 0)) < 75.00 THEN 'Low Review Coverage (<75%)'
        ELSE 'Normal'
    END AS bottleneck_indicator
FROM employee_dwh.Dim_Project dp
LEFT JOIN assignment_stats ast
    ON ast.project_id = dp.project_id
LEFT JOIN review_stats rst
    ON rst.project_id = dp.project_id
WHERE dp.project_key <> -1
ORDER BY COALESCE(ast.avg_allocation_pct, 0) DESC, COALESCE(ast.assigned_count, 0) DESC, dp.project_id ASC;

-- =============================================================================
-- F. Employee SCD Type 2 History View
--    Shows all chronological SCD2 versions for an employee. Historical versions
--    (is_current = 0) retain NULL for attrition and overtime because
--    Employee_History does not record them.
--    Supports AnalyticsManager.employee_scd_history(employee_id).
-- =============================================================================
CREATE OR REPLACE VIEW employee_dwh.vw_employee_scd_history AS
SELECT
    de.employee_key,
    de.employee_id,
    de.full_name,
    ROW_NUMBER() OVER (
        PARTITION BY de.employee_id
        ORDER BY de.start_date ASC, de.employee_key ASC
    ) AS version_number,
    de.department_id,
    de.department_name,
    de.job_role,
    de.job_level,
    de.monthly_income,
    de.attrition,
    de.overtime,
    de.start_date,
    de.end_date,
    de.is_current,
    CASE
        WHEN de.is_current = 0 THEN 'Historical attrition & overtime unavailable in source (NULL)'
        ELSE 'Current active snapshot from employee_oltp.Employees'
    END AS snapshot_source_note
FROM employee_dwh.Dim_Employee de;

-- =============================================================================
-- Representative Analytical SELECT Queries (A through F)
-- =============================================================================

-- Query A1: Global KPI Summary
SELECT * FROM employee_dwh.vw_kpi_summary;

-- Query A2: Department KPI Summary
SELECT * FROM employee_dwh.vw_kpi_by_department;

-- Query B: Year-over-Year Performance Trend (all departments; filter WHERE department_name = 'Sales' for single dept)
SELECT year, department_name, review_count, avg_rating, prev_year_avg_rating, yoy_rating_delta
FROM employee_dwh.vw_yoy_performance_trend
ORDER BY year ASC, department_name ASC;

-- Query C: Top 3 Performers per Department (DENSE_RANK with tie handling)
SELECT department_name, employee_id, full_name, review_count, avg_rating, rank_in_dept
FROM employee_dwh.vw_top_performers_by_department
WHERE rank_in_dept <= 3
ORDER BY department_name ASC, rank_in_dept ASC, review_count DESC, full_name ASC
LIMIT 30;

-- Query D: Observed Attrition Risk Breakdown by Department
SELECT * FROM employee_dwh.vw_attrition_risk_by_department;

-- Query E: Project Bottlenecks (using GROUP BY + HAVING to isolate staffed projects with high workload or low review coverage)
SELECT
    project_id,
    project_name,
    status,
    assigned_count,
    avg_allocation_pct,
    review_count,
    avg_rating,
    review_coverage_pct,
    bottleneck_indicator
FROM employee_dwh.vw_project_bottlenecks
GROUP BY
    project_id, project_name, status, assigned_count, avg_allocation_pct,
    review_count, avg_rating, review_coverage_pct, bottleneck_indicator
HAVING assigned_count > 0
   AND (avg_allocation_pct >= 64.00 OR review_coverage_pct < 75.00)
ORDER BY avg_allocation_pct DESC, review_coverage_pct ASC;

-- Query F: SCD Type 2 Chronological History for a Sample Multi-Version Employee (employee_id = 35)
SELECT
    employee_key,
    employee_id,
    full_name,
    version_number,
    department_name,
    job_role,
    job_level,
    monthly_income,
    attrition,
    overtime,
    start_date,
    end_date,
    is_current,
    snapshot_source_note
FROM employee_dwh.vw_employee_scd_history
WHERE employee_id = 35
ORDER BY start_date ASC, employee_key ASC;
