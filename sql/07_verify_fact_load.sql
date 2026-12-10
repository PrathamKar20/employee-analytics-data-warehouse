-- =============================================================================
-- 07_verify_fact_load.sql
-- Purpose : Comprehensive verification queries for Fact_PerformanceReviews and
--           sp_run_full_etl() in employee_dwh.
-- =============================================================================

USE employee_dwh;

-- 1. Verify procedures exist
SELECT ROUTINE_SCHEMA, ROUTINE_NAME, ROUTINE_TYPE
FROM INFORMATION_SCHEMA.ROUTINES
WHERE ROUTINE_SCHEMA = 'employee_dwh'
  AND ROUTINE_NAME IN ('sp_load_fact_reviews', 'sp_run_full_etl')
ORDER BY ROUTINE_NAME;

-- 2. Fact count, distinct review_id, distinct fact_id, and No Project (-1) count
SELECT
    COUNT(*) AS total_facts,
    COUNT(DISTINCT review_id) AS distinct_review_ids,
    COUNT(DISTINCT fact_id) AS distinct_fact_ids,
    SUM(CASE WHEN project_key = -1 THEN 1 ELSE 0 END) AS no_project_facts,
    SUM(CASE WHEN project_key <> -1 THEN 1 ELSE 0 END) AS assigned_project_facts
FROM Fact_PerformanceReviews;

-- 3. Confirm 1-to-1 mapping with employee_oltp.Reviews (0 missing, 0 extra)
SELECT COUNT(*) AS reviews_without_fact
FROM employee_oltp.Reviews r
LEFT JOIN Fact_PerformanceReviews f
    ON f.review_id = r.review_id
WHERE f.fact_id IS NULL;

SELECT COUNT(*) AS facts_without_review
FROM Fact_PerformanceReviews f
LEFT JOIN employee_oltp.Reviews r
    ON r.review_id = f.review_id
WHERE r.review_id IS NULL;

-- 4. Foreign-key integrity checks across all 4 dimensions (expect 0)
SELECT
    SUM(CASE WHEN de.employee_key IS NULL THEN 1 ELSE 0 END) AS missing_dim_employee,
    SUM(CASE WHEN dd.department_key IS NULL THEN 1 ELSE 0 END) AS missing_dim_department,
    SUM(CASE WHEN dp.project_key IS NULL THEN 1 ELSE 0 END) AS missing_dim_project,
    SUM(CASE WHEN dt.date_key IS NULL THEN 1 ELSE 0 END) AS missing_dim_date
FROM Fact_PerformanceReviews f
LEFT JOIN Dim_Employee de   ON de.employee_key = f.employee_key
LEFT JOIN Dim_Department dd ON dd.department_key = f.department_key
LEFT JOIN Dim_Project dp    ON dp.project_key = f.project_key
LEFT JOIN Dim_Date dt       ON dt.date_key = f.date_key;

-- 5. Historical department accuracy: Fact department_key must match matched SCD2 Dim_Employee version
SELECT COUNT(*) AS fact_dept_mismatch_vs_scd2_emp
FROM Fact_PerformanceReviews f
INNER JOIN Dim_Employee de   ON de.employee_key = f.employee_key
INNER JOIN Dim_Department dd ON dd.department_key = f.department_key
WHERE dd.department_id <> de.department_id;

-- Confirm how many facts reflect a historical department different from employee's current department
SELECT COUNT(*) AS facts_with_historical_dept_different_from_current
FROM Fact_PerformanceReviews f
INNER JOIN Dim_Employee de           ON de.employee_key = f.employee_key
INNER JOIN employee_oltp.Employees e ON e.employee_id = de.employee_id
WHERE de.department_id <> e.department_id;

-- 6. Verify all 4 measures match OLTP Reviews verbatim and attrition_flag matches Employees.attrition
SELECT COUNT(*) AS measure_or_attrition_mismatches
FROM Fact_PerformanceReviews f
INNER JOIN employee_oltp.Reviews r   ON r.review_id = f.review_id
INNER JOIN employee_oltp.Employees e ON e.employee_id = r.employee_id
WHERE f.performance_rating       <> r.performance_rating
   OR f.job_satisfaction         <> r.job_satisfaction
   OR f.work_life_balance        <> r.work_life_balance
   OR f.environment_satisfaction <> r.environment_satisfaction
   OR f.attrition_flag           <> (CASE WHEN e.attrition = 'Y' THEN 1 ELSE 0 END);

-- 7. Breakdown of facts linked to historical (is_current=0) vs current (is_current=1) employee versions
SELECT
    de.is_current,
    COUNT(*) AS fact_count,
    SUM(f.attrition_flag) AS attrition_flagged_count
FROM Fact_PerformanceReviews f
INNER JOIN Dim_Employee de ON de.employee_key = f.employee_key
GROUP BY de.is_current
ORDER BY de.is_current;

-- 8. Final row counts across all employee_dwh tables
SELECT 'Dim_Department' AS tbl, COUNT(*) AS row_count FROM Dim_Department
UNION ALL SELECT 'Dim_Project', COUNT(*) FROM Dim_Project
UNION ALL SELECT 'Dim_Date', COUNT(*) FROM Dim_Date
UNION ALL SELECT 'Dim_Employee', COUNT(*) FROM Dim_Employee
UNION ALL SELECT 'Fact_PerformanceReviews', COUNT(*) FROM Fact_PerformanceReviews;
