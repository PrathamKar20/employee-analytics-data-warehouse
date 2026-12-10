-- =============================================================================
-- 04b_seed_oltp_operational_data.sql
-- Purpose : Deterministically seed synthetic operational data into
--           employee_oltp.Projects, Assignments, and Reviews so the OLTP
--           application and downstream Star Schema (Dim_Project,
--           Fact_PerformanceReviews) have realistic, constraint-valid data.
--
-- Data Provenance & Attribution:
--   - Original IBM employee attributes (used verbatim in Reviews):
--       PerformanceRating, JobSatisfaction, WorkLifeBalance,
--       EnvironmentSatisfaction (joined from employee_staging.stg_ibm_employees).
--   - Derived attributes:
--       Employees.hire_date (already derived from YearsAtCompany & 2025-12-31).
--   - Synthetic operational attributes (not present in IBM HR source):
--       Projects (names, budgets, statuses, start/end dates),
--       Assignments (employee-project links, role_on_project, allocation_pct,
--       assigned_date/end_date), and Reviews (review_date, project_id link,
--       reviewer_comments). Deterministic generation via CRC32 hashing.
--
-- Safety & Idempotency:
--   - Wrapped in START TRANSACTION / COMMIT.
--   - Does NOT modify Departments, Employees, or Employee_History.
--   - Uses NOT EXISTS guards; safe to rerun without duplicates or overwriting
--     manually created records.
-- =============================================================================

USE employee_oltp;

START TRANSACTION;

-- -----------------------------------------------------------------------------
-- 1. Seed Projects (18 deterministic portfolio projects across all 3 depts)
--    Projects 1..16 are staffed (Active, Completed, On Hold).
--    Projects 17..18 (Planned, Cancelled) intentionally remain unassigned to
--    support "projects without assignments" analytics.
-- -----------------------------------------------------------------------------
INSERT INTO employee_oltp.Projects (
    project_id,
    project_name,
    department_id,
    start_date,
    end_date,
    status,
    budget
)
SELECT
    seed.project_id,
    seed.project_name,
    d.department_id,
    seed.start_date,
    seed.end_date,
    seed.status,
    seed.budget
FROM (
    SELECT 1  AS project_id, 'HRIS Cloud Migration'             AS project_name, 'Human Resources'        AS dept_name, DATE('2021-02-01') AS start_date, DATE('2023-06-30') AS end_date, 'Completed' AS status, 420000.00  AS budget UNION ALL
    SELECT 2,  'Global Talent Retention Program',  'Human Resources',        DATE('2022-04-01'), NULL,               'Active',    680000.00  UNION ALL
    SELECT 3,  'Diversity & Inclusion Analytics',  'Human Resources',        DATE('2023-09-01'), NULL,               'Active',    310000.00  UNION ALL
    SELECT 4,  'Core Platform Modernization',      'Research & Development', DATE('2020-03-01'), DATE('2022-12-31'), 'Completed', 1250000.00 UNION ALL
    SELECT 5,  'NextGen Lab Automation',           'Research & Development', DATE('2021-06-01'), DATE('2024-03-31'), 'Completed', 940000.00  UNION ALL
    SELECT 6,  'AI Diagnostics Engine',            'Research & Development', DATE('2022-09-01'), NULL,               'Active',    1150000.00 UNION ALL
    SELECT 7,  'BioSensor Firmware v3',            'Research & Development', DATE('2023-03-15'), NULL,               'Active',    790000.00  UNION ALL
    SELECT 8,  'Clinical Data Pipeline',           'Research & Development', DATE('2024-01-10'), NULL,               'Active',    860000.00  UNION ALL
    SELECT 9,  'Quality Telemetry Modernization',  'Research & Development', DATE('2024-07-01'), NULL,               'On Hold',   520000.00  UNION ALL
    SELECT 10, 'Edge Compute Prototype',           'Research & Development', DATE('2025-01-15'), NULL,               'Active',    640000.00  UNION ALL
    SELECT 11, 'Enterprise CRM Rollout',           'Sales',                  DATE('2020-06-01'), DATE('2022-09-30'), 'Completed', 710000.00  UNION ALL
    SELECT 12, 'APAC Market Expansion',            'Sales',                  DATE('2021-10-01'), DATE('2024-06-30'), 'Completed', 890000.00  UNION ALL
    SELECT 13, 'Revenue Forecasting Hub',          'Sales',                  DATE('2022-11-01'), NULL,               'Active',    540000.00  UNION ALL
    SELECT 14, 'Partner Channel Acceleration',     'Sales',                  DATE('2023-07-01'), NULL,               'Active',    620000.00  UNION ALL
    SELECT 15, 'Key Account Renewal Drive',        'Sales',                  DATE('2024-04-01'), NULL,               'Active',    475000.00  UNION ALL
    SELECT 16, 'Self-Serve Digital Funnel',        'Sales',                  DATE('2025-02-01'), NULL,               'Active',    395000.00  UNION ALL
    SELECT 17, '2026 Compensation Redesign',       'Human Resources',        DATE('2026-02-01'), NULL,               'Planned',   250000.00  UNION ALL
    SELECT 18, 'Legacy Territory Sunset',          'Sales',                  DATE('2025-06-01'), DATE('2025-09-30'), 'Cancelled', 150000.00
) AS seed
INNER JOIN employee_oltp.Departments d
    ON d.department_name = seed.dept_name
WHERE NOT EXISTS (
    SELECT 1
    FROM employee_oltp.Projects p
    WHERE p.project_id = seed.project_id
       OR p.project_name = seed.project_name
)
ORDER BY seed.project_id;

-- -----------------------------------------------------------------------------
-- 2. Seed Assignments (~75% of employees assigned to 1-2 department projects)
--    ~25% of employees intentionally have no assignments; projects 17 & 18
--    intentionally remain unstaffed.
--    Dates satisfy: assigned_date >= GREATEST(hire_date, project.start_date)
--    and assigned_date <= COALESCE(project.end_date, '2025-12-31').
-- -----------------------------------------------------------------------------
INSERT INTO employee_oltp.Assignments (
    employee_id,
    project_id,
    role_on_project,
    allocation_pct,
    assigned_date,
    end_date
)
WITH eligible_pairs AS (
    SELECT
        e.employee_id,
        e.job_role,
        e.job_level,
        e.hire_date,
        p.project_id,
        p.start_date AS proj_start,
        p.end_date   AS proj_end,
        GREATEST(e.hire_date, p.start_date) AS min_assign_date,
        COALESCE(p.end_date, DATE('2025-12-31')) AS max_assign_date,
        ROW_NUMBER() OVER (
            PARTITION BY e.employee_id
            ORDER BY CRC32(CONCAT('proj-', e.employee_id, '-', p.project_id)), p.project_id
        ) AS rn
    FROM employee_oltp.Employees e
    INNER JOIN employee_oltp.Projects p
        ON p.department_id = e.department_id
       AND p.project_id BETWEEN 1 AND 16
       AND e.hire_date <= COALESCE(p.end_date, DATE('2025-12-31'))
    WHERE (CRC32(CONCAT('assign-', e.employee_id)) % 100) < 75
),
chosen_assignments AS (
    SELECT
        employee_id,
        project_id,
        CASE
            WHEN job_role IN ('Manager', 'Research Director', 'Manufacturing Director') THEN 'Project Lead'
            WHEN job_level >= 3 THEN 'Senior Contributor'
            WHEN rn = 2 THEN 'Support Specialist'
            ELSE 'Project Contributor'
        END AS role_on_project,
        CASE
            WHEN rn = 1 THEN
                CASE (CRC32(CONCAT('alloc1-', employee_id, '-', project_id)) % 4)
                    WHEN 0 THEN 50.00
                    WHEN 1 THEN 60.00
                    WHEN 2 THEN 75.00
                    ELSE 80.00
                END
            ELSE
                CASE (CRC32(CONCAT('alloc2-', employee_id, '-', project_id)) % 3)
                    WHEN 0 THEN 20.00
                    WHEN 1 THEN 25.00
                    ELSE 40.00
                END
        END AS allocation_pct,
        DATE_ADD(
            min_assign_date,
            INTERVAL (
                CRC32(CONCAT('adate-', employee_id, '-', project_id))
                % GREATEST(1, LEAST(90, DATEDIFF(max_assign_date, min_assign_date) + 1))
            ) DAY
        ) AS assigned_date,
        proj_end AS end_date
    FROM eligible_pairs
    WHERE rn = 1
       OR (rn = 2 AND (CRC32(CONCAT('second-', employee_id)) % 100) < 20)
)
SELECT
    ca.employee_id,
    ca.project_id,
    ca.role_on_project,
    ca.allocation_pct,
    ca.assigned_date,
    ca.end_date
FROM chosen_assignments ca
WHERE NOT EXISTS (
    SELECT 1
    FROM employee_oltp.Assignments a
    WHERE a.employee_id = ca.employee_id
      AND a.project_id  = ca.project_id
)
ORDER BY ca.employee_id, ca.project_id;

-- -----------------------------------------------------------------------------
-- 3. Seed Reviews (1 deterministic review per employee = 100,000 rows)
--    Uses original IBM rating columns from employee_staging.stg_ibm_employees.
--    Links assigned employees to their primary assignment's project_id;
--    unassigned employees have project_id = NULL (maps to Dim_Project -1).
--    review_date falls within [GREATEST(hire_date, 2019-01-01, assigned_date),
--    COALESCE(assignment.end_date, 2025-12-31)].
-- -----------------------------------------------------------------------------
INSERT INTO employee_oltp.Reviews (
    employee_id,
    project_id,
    review_date,
    performance_rating,
    job_satisfaction,
    work_life_balance,
    environment_satisfaction,
    reviewer_comments
)
WITH primary_assignment AS (
    SELECT
        a.employee_id,
        a.project_id,
        a.assigned_date,
        a.end_date,
        ROW_NUMBER() OVER (
            PARTITION BY a.employee_id
            ORDER BY a.assigned_date ASC, a.assignment_id ASC
        ) AS rn
    FROM employee_oltp.Assignments a
),
review_candidates AS (
    SELECT
        e.employee_id,
        pa.project_id,
        GREATEST(
            e.hire_date,
            DATE('2019-01-01'),
            COALESCE(pa.assigned_date, DATE('2019-01-01'))
        ) AS min_rev_date,
        COALESCE(pa.end_date, DATE('2025-12-31')) AS max_rev_date,
        s.PerformanceRating        AS performance_rating,
        s.JobSatisfaction          AS job_satisfaction,
        s.WorkLifeBalance          AS work_life_balance,
        s.EnvironmentSatisfaction  AS environment_satisfaction
    FROM employee_oltp.Employees e
    INNER JOIN employee_staging.stg_ibm_employees s
        ON s.EmployeeNumber = e.employee_id
    LEFT JOIN primary_assignment pa
        ON pa.employee_id = e.employee_id
       AND pa.rn = 1
),
seeded_reviews AS (
    SELECT
        rc.employee_id,
        rc.project_id,
        DATE_ADD(
            rc.min_rev_date,
            INTERVAL (
                CRC32(CONCAT('revdate-', rc.employee_id))
                % GREATEST(1, DATEDIFF(rc.max_rev_date, rc.min_rev_date) + 1)
            ) DAY
        ) AS review_date,
        rc.performance_rating,
        rc.job_satisfaction,
        rc.work_life_balance,
        rc.environment_satisfaction,
        CONCAT(
            'Synthetic review record (IBM ratings preserved) - ',
            CASE
                WHEN rc.performance_rating >= 4 THEN 'Exceeds expectations'
                WHEN rc.performance_rating = 3 THEN 'Meets expectations'
                ELSE 'Needs development'
            END,
            CASE
                WHEN rc.project_id IS NOT NULL THEN ' [Project-linked]'
                ELSE ' [General evaluation]'
            END
        ) AS reviewer_comments
    FROM review_candidates rc
)
SELECT
    sr.employee_id,
    sr.project_id,
    sr.review_date,
    sr.performance_rating,
    sr.job_satisfaction,
    sr.work_life_balance,
    sr.environment_satisfaction,
    sr.reviewer_comments
FROM seeded_reviews sr
WHERE NOT EXISTS (
    SELECT 1
    FROM employee_oltp.Reviews r
    WHERE r.employee_id = sr.employee_id
      AND r.review_date = sr.review_date
)
ORDER BY sr.employee_id;

COMMIT;
