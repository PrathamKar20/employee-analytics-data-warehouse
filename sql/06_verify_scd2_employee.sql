-- =============================================================================
-- 06_verify_scd2_employee.sql
-- Purpose : Comprehensive SCD Type 2 verification queries for
--           employee_dwh.Dim_Employee after executing sp_scd2_dim_employee_single
--           and sp_scd2_dim_employee().
-- =============================================================================

USE employee_dwh;

-- 1. Verify stored procedures exist
SELECT ROUTINE_SCHEMA, ROUTINE_NAME, ROUTINE_TYPE
FROM INFORMATION_SCHEMA.ROUTINES
WHERE ROUTINE_SCHEMA = 'employee_dwh'
  AND ROUTINE_NAME IN ('sp_scd2_dim_employee', 'sp_scd2_dim_employee_single')
ORDER BY ROUTINE_NAME;

-- 2. Total, current, and historical version counts
SELECT
    COUNT(*) AS total_dim_employee_rows,
    SUM(CASE WHEN is_current = 1 THEN 1 ELSE 0 END) AS current_rows,
    SUM(CASE WHEN is_current = 0 THEN 1 ELSE 0 END) AS historical_rows,
    COUNT(DISTINCT employee_id) AS distinct_employees
FROM Dim_Employee;

-- 3. Employees with 1 version vs multiple versions vs no source history
SELECT
    version_count,
    COUNT(*) AS employee_count
FROM (
    SELECT employee_id, COUNT(*) AS version_count
    FROM Dim_Employee
    GROUP BY employee_id
) vc
GROUP BY version_count
ORDER BY version_count;

-- 4. Exactly one current row per OLTP employee (expect 0 violations)
SELECT COUNT(*) AS employees_without_exact_one_current_row
FROM employee_oltp.Employees e
LEFT JOIN (
    SELECT employee_id, SUM(is_current = 1) AS curr_cnt
    FROM Dim_Employee
    GROUP BY employee_id
) d
    ON d.employee_id = e.employee_id
WHERE COALESCE(d.curr_cnt, 0) <> 1;

-- 5. Current versions must have end_date = '9999-12-31' and match OLTP attributes
SELECT COUNT(*) AS invalid_current_end_date_count
FROM Dim_Employee
WHERE (is_current = 1 AND end_date <> DATE('9999-12-31'))
   OR (is_current = 0 AND end_date >= DATE('9999-12-31'));

SELECT COUNT(*) AS current_attribute_mismatches_vs_oltp
FROM Dim_Employee d
INNER JOIN employee_oltp.Employees e
    ON e.employee_id = d.employee_id
INNER JOIN Dim_Department dd
    ON dd.department_id = e.department_id
WHERE d.is_current = 1
  AND (
      NOT (d.full_name       <=> CONCAT(e.first_name, ' ', e.last_name))
      OR NOT (d.job_role     <=> e.job_role)
      OR NOT (d.job_level    <=> e.job_level)
      OR NOT (d.monthly_income <=> e.monthly_income)
      OR NOT (d.department_id <=> e.department_id)
      OR NOT (d.department_name <=> dd.department_name)
      OR NOT (d.attrition    <=> e.attrition)
      OR NOT (d.overtime     <=> e.overtime)
  );

-- 6. Historical versions must NOT fabricate attrition or overtime (must be NULL)
SELECT COUNT(*) AS historical_non_null_attrition_or_overtime
FROM Dim_Employee
WHERE is_current = 0
  AND (attrition IS NOT NULL OR overtime IS NOT NULL);

-- 7. Orphan department check against Dim_Department (expect 0)
SELECT COUNT(*) AS orphan_dim_department_refs
FROM Dim_Employee d
LEFT JOIN Dim_Department dd
    ON dd.department_id = d.department_id
   AND dd.department_name = d.department_name
WHERE dd.department_key IS NULL;

-- 8. Invalid date ranges (end_date < start_date) and overlapping/gap timelines
SELECT COUNT(*) AS invalid_date_ranges
FROM Dim_Employee
WHERE end_date < start_date;

WITH ordered_versions AS (
    SELECT
        employee_id,
        start_date,
        end_date,
        LEAD(start_date) OVER (PARTITION BY employee_id ORDER BY start_date, employee_key) AS next_start_date
    FROM Dim_Employee
)
SELECT
    SUM(CASE WHEN next_start_date IS NOT NULL AND end_date >= next_start_date THEN 1 ELSE 0 END) AS overlapping_ranges,
    SUM(CASE WHEN next_start_date IS NOT NULL AND DATE_ADD(end_date, INTERVAL 1 DAY) <> next_start_date THEN 1 ELSE 0 END) AS timeline_gaps
FROM ordered_versions;

-- 9. Every Employee_History record represented in Dim_Employee (expect 0 missing)
SELECT COUNT(*) AS unrepresented_history_rows
FROM employee_oltp.Employee_History eh
LEFT JOIN Dim_Employee d
    ON d.employee_id     = eh.employee_id
   AND d.department_id   = eh.department_id
   AND d.job_role        = eh.job_role
   AND d.job_level       = eh.job_level
   AND d.monthly_income  = eh.monthly_income
   AND d.is_current      = 0
WHERE d.employee_key IS NULL;

-- 10. All 100,000 Reviews (including the 6,112 early reviews) match exactly 1 Dim_Employee version
SELECT
    COUNT(*) AS total_reviews,
    SUM(CASE WHEN matched_cnt = 1 THEN 1 ELSE 0 END) AS reviews_matching_exact_one_version,
    SUM(CASE WHEN matched_cnt = 0 THEN 1 ELSE 0 END) AS reviews_with_zero_matches,
    SUM(CASE WHEN matched_cnt > 1 THEN 1 ELSE 0 END) AS reviews_with_multiple_matches
FROM (
    SELECT r.review_id, COUNT(d.employee_key) AS matched_cnt
    FROM employee_oltp.Reviews r
    LEFT JOIN Dim_Employee d
        ON d.employee_id = r.employee_id
       AND r.review_date BETWEEN d.start_date AND d.end_date
    GROUP BY r.review_id
) rev_match;

-- Count how many reviews hit historical (is_current=0) vs current (is_current=1) versions
SELECT
    d.is_current,
    COUNT(*) AS review_count
FROM employee_oltp.Reviews r
INNER JOIN Dim_Employee d
    ON d.employee_id = r.employee_id
   AND r.review_date BETWEEN d.start_date AND d.end_date
GROUP BY d.is_current
ORDER BY d.is_current;

-- 11. Confirm Fact_PerformanceReviews remains empty and OLTP counts unchanged
SELECT 'DWH_Dim_Department' AS tbl, COUNT(*) AS cnt FROM employee_dwh.Dim_Department
UNION ALL SELECT 'DWH_Dim_Project', COUNT(*) FROM employee_dwh.Dim_Project
UNION ALL SELECT 'DWH_Dim_Employee', COUNT(*) FROM employee_dwh.Dim_Employee
UNION ALL SELECT 'DWH_Fact_PerformanceReviews', COUNT(*) FROM employee_dwh.Fact_PerformanceReviews
UNION ALL SELECT 'OLTP_Employees', COUNT(*) FROM employee_oltp.Employees
UNION ALL SELECT 'OLTP_Employee_History', COUNT(*) FROM employee_oltp.Employee_History
UNION ALL SELECT 'OLTP_Reviews', COUNT(*) FROM employee_oltp.Reviews;
