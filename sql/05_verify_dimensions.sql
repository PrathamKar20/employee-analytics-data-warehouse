-- =============================================================================
-- 05_verify_dimensions.sql
-- Purpose : Read-only verification queries for sp_load_dim_department() and
--           sp_load_dim_project() in employee_dwh.
-- =============================================================================

USE employee_dwh;

-- 1. Verify stored procedures exist in employee_dwh
SELECT ROUTINE_SCHEMA, ROUTINE_NAME, ROUTINE_TYPE
FROM INFORMATION_SCHEMA.ROUTINES
WHERE ROUTINE_SCHEMA = 'employee_dwh'
  AND ROUTINE_NAME IN ('sp_load_dim_department', 'sp_load_dim_project')
ORDER BY ROUTINE_NAME;

-- 2. Dim_Department count and business-key uniqueness
SELECT
    COUNT(*) AS dim_dept_count,
    COUNT(DISTINCT department_id) AS distinct_dept_ids,
    COUNT(DISTINCT department_key) AS distinct_dept_keys
FROM Dim_Department;

SELECT department_key, department_id, department_name
FROM Dim_Department
ORDER BY department_key;

-- Missing or mismatched OLTP departments (expect 0)
SELECT COUNT(*) AS missing_or_mismatched_departments
FROM employee_oltp.Departments src
LEFT JOIN employee_dwh.Dim_Department dim
    ON dim.department_id = src.department_id
WHERE dim.department_key IS NULL
   OR NOT (dim.department_name <=> src.department_name);

-- 3. Dim_Project count, No Project (-1) check, and business-key uniqueness
SELECT
    COUNT(*) AS total_dim_project_rows,
    SUM(CASE WHEN project_key = -1 THEN 1 ELSE 0 END) AS no_project_row_count,
    SUM(CASE WHEN project_key <> -1 THEN 1 ELSE 0 END) AS real_project_count,
    COUNT(DISTINCT CASE WHEN project_key <> -1 THEN project_id END) AS distinct_real_project_ids
FROM Dim_Project;

SELECT project_key, project_id, project_name, status, start_date, end_date
FROM Dim_Project
ORDER BY project_key;

-- Missing or mismatched OLTP projects (expect 0)
SELECT COUNT(*) AS missing_or_mismatched_projects
FROM employee_oltp.Projects src
LEFT JOIN employee_dwh.Dim_Project dim
    ON dim.project_id = src.project_id
WHERE dim.project_key IS NULL
   OR NOT (dim.project_name <=> src.project_name)
   OR NOT (dim.status       <=> src.status)
   OR NOT (dim.start_date   <=> src.start_date)
   OR NOT (dim.end_date     <=> src.end_date);

-- 4. Confirm SCD2 Dim_Employee, Fact_PerformanceReviews, and OLTP tables remain unchanged
SELECT 'DWH_Dim_Department' AS tbl, COUNT(*) AS cnt FROM employee_dwh.Dim_Department
UNION ALL SELECT 'DWH_Dim_Project', COUNT(*) FROM employee_dwh.Dim_Project
UNION ALL SELECT 'DWH_Dim_Employee', COUNT(*) FROM employee_dwh.Dim_Employee
UNION ALL SELECT 'DWH_Fact_PerformanceReviews', COUNT(*) FROM employee_dwh.Fact_PerformanceReviews
UNION ALL SELECT 'OLTP_Departments', COUNT(*) FROM employee_oltp.Departments
UNION ALL SELECT 'OLTP_Employees', COUNT(*) FROM employee_oltp.Employees
UNION ALL SELECT 'OLTP_Employee_History', COUNT(*) FROM employee_oltp.Employee_History
UNION ALL SELECT 'OLTP_Projects', COUNT(*) FROM employee_oltp.Projects
UNION ALL SELECT 'OLTP_Assignments', COUNT(*) FROM employee_oltp.Assignments
UNION ALL SELECT 'OLTP_Reviews', COUNT(*) FROM employee_oltp.Reviews;
