-- =============================================================================
-- 04_verify_oltp_load.sql
-- Purpose : Read-only verification checks after executing
--           04_load_oltp_from_staging.sql.
-- =============================================================================

USE employee_oltp;

-- 1. Department count and names
SELECT COUNT(*) AS department_count FROM Departments;
SELECT department_id, department_name FROM Departments ORDER BY department_id;

-- 2. Employee count, distinct employee_id, missing names, missing department FKs
SELECT
    COUNT(*) AS total_employees,
    COUNT(DISTINCT employee_id) AS distinct_employee_ids,
    SUM(CASE WHEN first_name IS NULL OR TRIM(first_name) = '' OR last_name IS NULL OR TRIM(last_name) = '' THEN 1 ELSE 0 END) AS missing_names,
    SUM(CASE WHEN department_id IS NULL THEN 1 ELSE 0 END) AS null_department_ids
FROM Employees;

-- Staging vs OLTP department mapping check (expect 0 unmapped)
SELECT COUNT(*) AS unmapped_staging_departments
FROM employee_staging.stg_ibm_employees s
LEFT JOIN employee_oltp.Departments d
    ON d.department_name = s.Department
WHERE d.department_id IS NULL;

-- 3. Manager references & unresolved manager IDs
SELECT
    COUNT(*) AS total_employees,
    SUM(CASE WHEN manager_id IS NOT NULL THEN 1 ELSE 0 END) AS employees_with_manager,
    SUM(CASE WHEN manager_id IS NULL THEN 1 ELSE 0 END) AS employees_without_manager
FROM Employees;

SELECT COUNT(*) AS unresolved_manager_ids
FROM Employees e
LEFT JOIN Employees m
    ON e.manager_id = m.employee_id
WHERE e.manager_id IS NOT NULL
  AND m.employee_id IS NULL;

-- 4. Employee_History count, orphan checks, and duplicate checks
SELECT
    COUNT(*) AS total_history_rows,
    COUNT(DISTINCT employee_id) AS distinct_history_employees
FROM Employee_History;

SELECT COUNT(*) AS orphan_history_employees
FROM Employee_History eh
LEFT JOIN Employees e
    ON eh.employee_id = e.employee_id
WHERE e.employee_id IS NULL;

SELECT COUNT(*) AS orphan_history_departments
FROM Employee_History eh
LEFT JOIN Departments d
    ON eh.department_id = d.department_id
WHERE d.department_id IS NULL;

SELECT COUNT(*) AS duplicate_history_groups
FROM (
    SELECT employee_id, department_id, job_role, job_level, monthly_income, effective_date, COUNT(*) AS cnt
    FROM Employee_History
    GROUP BY employee_id, department_id, job_role, job_level, monthly_income, effective_date
    HAVING cnt > 1
) AS dupes;

-- 5. Hire date consistency vs earliest Employee_History.effective_date
SELECT COUNT(*) AS hire_dates_after_earliest_history
FROM Employees e
INNER JOIN (
    SELECT employee_id, MIN(effective_date) AS earliest_effective_date
    FROM Employee_History
    GROUP BY employee_id
) AS mh
    ON e.employee_id = mh.employee_id
WHERE e.hire_date > mh.earliest_effective_date;

-- 6. Final counts across all six OLTP tables
SELECT 'Departments' AS table_name, COUNT(*) AS row_count FROM Departments
UNION ALL
SELECT 'Employees', COUNT(*) FROM Employees
UNION ALL
SELECT 'Employee_History', COUNT(*) FROM Employee_History
UNION ALL
SELECT 'Projects', COUNT(*) FROM Projects
UNION ALL
SELECT 'Assignments', COUNT(*) FROM Assignments
UNION ALL
SELECT 'Reviews', COUNT(*) FROM Reviews;
