-- =============================================================================
-- 04_load_oltp_from_staging.sql
-- Purpose : Idempotently populate normalized OLTP tables in employee_oltp
--           (Departments, Employees, Employee_History) from employee_staging.
-- Safety  : Uses explicit transaction boundaries and NOT EXISTS guards so
--           reruns do not duplicate rows or overwrite manually entered OLTP
--           records. No DDL statements are inside the transaction.
-- Notes   :
--   - Snapshot date for deriving hire_date from YearsAtCompany is 2025-12-31.
--   - For employees with historical records, hire_date is clamped to be no
--     later than their earliest Employee_History.effective_date.
--   - IBM HR source data does not provide supervisor IDs, so manager_id is set
--     to NULL (supported by nullable self-referencing FK) rather than
--     fabricating reporting lines.
--   - Projects, Assignments, and Reviews are intentionally left untouched here.
-- =============================================================================

USE employee_oltp;

START TRANSACTION;

-- -----------------------------------------------------------------------------
-- 1. Load Departments (distinct department names across employees & history)
-- -----------------------------------------------------------------------------
INSERT INTO employee_oltp.Departments (department_name)
SELECT src.department_name
FROM (
    SELECT DISTINCT Department AS department_name
    FROM employee_staging.stg_ibm_employees
    UNION
    SELECT DISTINCT department AS department_name
    FROM employee_staging.stg_employee_history
) AS src
WHERE NOT EXISTS (
    SELECT 1
    FROM employee_oltp.Departments d
    WHERE d.department_name = src.department_name
)
ORDER BY src.department_name;

-- -----------------------------------------------------------------------------
-- 2. Load Employees (all 100,000 current employee snapshots)
--    Preserves EmployeeNumber -> employee_id and Faker FirstName/LastName.
-- -----------------------------------------------------------------------------
INSERT INTO employee_oltp.Employees (
    employee_id,
    first_name,
    last_name,
    age,
    gender,
    marital_status,
    education,
    job_role,
    job_level,
    monthly_income,
    hire_date,
    years_at_company,
    attrition,
    overtime,
    department_id,
    manager_id
)
SELECT
    s.EmployeeNumber                                                     AS employee_id,
    s.FirstName                                                          AS first_name,
    s.LastName                                                           AS last_name,
    s.Age                                                                AS age,
    s.Gender                                                             AS gender,
    s.MaritalStatus                                                      AS marital_status,
    s.Education                                                          AS education,
    s.JobRole                                                            AS job_role,
    s.JobLevel                                                           AS job_level,
    CAST(s.MonthlyIncome AS DECIMAL(12, 2))                              AS monthly_income,
    LEAST(
        DATE_SUB(DATE('2025-12-31'), INTERVAL s.YearsAtCompany YEAR),
        COALESCE(h.min_effective_date, DATE('2025-12-31'))
    )                                                                    AS hire_date,
    s.YearsAtCompany                                                     AS years_at_company,
    CASE WHEN s.Attrition = 'Yes' THEN 'Y' ELSE 'N' END                  AS attrition,
    CASE WHEN s.OverTime  = 'Yes' THEN 'Y' ELSE 'N' END                  AS overtime,
    d.department_id                                                      AS department_id,
    NULL                                                                 AS manager_id
FROM employee_staging.stg_ibm_employees s
INNER JOIN employee_oltp.Departments d
    ON d.department_name = s.Department
LEFT JOIN (
    SELECT
        employee_id,
        MIN(effective_date) AS min_effective_date
    FROM employee_staging.stg_employee_history
    GROUP BY employee_id
) AS h
    ON h.employee_id = s.EmployeeNumber
WHERE NOT EXISTS (
    SELECT 1
    FROM employee_oltp.Employees e
    WHERE e.employee_id = s.EmployeeNumber
)
ORDER BY s.EmployeeNumber;

-- -----------------------------------------------------------------------------
-- 3. Load Employee_History (append-only historical snapshots for SCD Type 2)
--    Excludes current snapshot; validates employee_id and department_id FKs;
--    preserves chronological order per employee.
-- -----------------------------------------------------------------------------
INSERT INTO employee_oltp.Employee_History (
    employee_id,
    department_id,
    job_role,
    job_level,
    monthly_income,
    effective_date
)
SELECT
    sh.employee_id,
    d.department_id,
    sh.job_role,
    sh.job_level,
    sh.monthly_income,
    sh.effective_date
FROM employee_staging.stg_employee_history sh
INNER JOIN employee_oltp.Employees e
    ON e.employee_id = sh.employee_id
INNER JOIN employee_oltp.Departments d
    ON d.department_name = sh.department
WHERE NOT EXISTS (
    SELECT 1
    FROM employee_oltp.Employee_History eh
    WHERE eh.employee_id    = sh.employee_id
      AND eh.effective_date = sh.effective_date
      AND eh.department_id  = d.department_id
      AND eh.job_role       = sh.job_role
      AND eh.job_level      = sh.job_level
      AND eh.monthly_income = sh.monthly_income
)
ORDER BY sh.employee_id ASC, sh.effective_date ASC, sh.history_id ASC;

COMMIT;
