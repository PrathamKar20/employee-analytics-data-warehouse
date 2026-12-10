-- =============================================================================
-- 04b_verify_oltp_operational_data.sql
-- Purpose : Read-only verification queries for Projects, Assignments, and
--           Reviews seeded by 04b_seed_oltp_operational_data.sql.
-- =============================================================================

USE employee_oltp;

-- 1. Project count, status distribution, and department mapping check
SELECT COUNT(*) AS project_count FROM Projects;
SELECT p.project_id, p.project_name, d.department_name, p.status, p.start_date, p.end_date, p.budget
FROM Projects p
LEFT JOIN Departments d ON p.department_id = d.department_id
ORDER BY p.project_id;

SELECT COUNT(*) AS orphan_project_departments
FROM Projects p
LEFT JOIN Departments d ON p.department_id = d.department_id
WHERE d.department_id IS NULL;

-- 2. Assignment count, valid employee/project references, duplicates, date checks
SELECT COUNT(*) AS assignment_count FROM Assignments;

SELECT COUNT(*) AS orphan_assignment_employees
FROM Assignments a
LEFT JOIN Employees e ON a.employee_id = e.employee_id
WHERE e.employee_id IS NULL;

SELECT COUNT(*) AS orphan_assignment_projects
FROM Assignments a
LEFT JOIN Projects p ON a.project_id = p.project_id
WHERE p.project_id IS NULL;

SELECT COUNT(*) AS duplicate_employee_project_assignments
FROM (
    SELECT employee_id, project_id, COUNT(*) AS cnt
    FROM Assignments
    GROUP BY employee_id, project_id
    HAVING cnt > 1
) AS d;

SELECT COUNT(*) AS invalid_assignment_dates
FROM Assignments a
INNER JOIN Employees e ON a.employee_id = e.employee_id
INNER JOIN Projects p  ON a.project_id = p.project_id
WHERE a.assigned_date < e.hire_date
   OR a.assigned_date < p.start_date
   OR (a.end_date IS NOT NULL AND a.end_date < a.assigned_date)
   OR (p.end_date IS NOT NULL AND a.assigned_date > p.end_date);

-- 3. Employees with and without assignments; Projects with and without assignments
SELECT
    SUM(CASE WHEN a_cnt > 0 THEN 1 ELSE 0 END) AS employees_with_assignments,
    SUM(CASE WHEN a_cnt = 0 THEN 1 ELSE 0 END) AS employees_without_assignments
FROM (
    SELECT e.employee_id, COUNT(a.assignment_id) AS a_cnt
    FROM Employees e
    LEFT JOIN Assignments a ON e.employee_id = a.employee_id
    GROUP BY e.employee_id
) AS emp_assign_stats;

SELECT
    SUM(CASE WHEN a_cnt > 0 THEN 1 ELSE 0 END) AS projects_with_assignments,
    SUM(CASE WHEN a_cnt = 0 THEN 1 ELSE 0 END) AS projects_without_assignments
FROM (
    SELECT p.project_id, COUNT(a.assignment_id) AS a_cnt
    FROM Projects p
    LEFT JOIN Assignments a ON p.project_id = a.project_id
    GROUP BY p.project_id
) AS proj_assign_stats;

-- 4. Review count, references, duplicates, date/rating validity, assignment linkage
SELECT
    COUNT(*) AS total_reviews,
    SUM(CASE WHEN project_id IS NOT NULL THEN 1 ELSE 0 END) AS reviews_with_project,
    SUM(CASE WHEN project_id IS NULL THEN 1 ELSE 0 END) AS reviews_without_project
FROM Reviews;

SELECT COUNT(*) AS orphan_review_employees
FROM Reviews r
LEFT JOIN Employees e ON r.employee_id = e.employee_id
WHERE e.employee_id IS NULL;

SELECT COUNT(*) AS orphan_review_projects
FROM Reviews r
LEFT JOIN Projects p ON r.project_id = p.project_id
WHERE r.project_id IS NOT NULL AND p.project_id IS NULL;

SELECT COUNT(*) AS reviews_missing_matching_assignment
FROM Reviews r
LEFT JOIN Assignments a
  ON r.employee_id = a.employee_id
 AND r.project_id  = a.project_id
WHERE r.project_id IS NOT NULL AND a.assignment_id IS NULL;

SELECT COUNT(*) AS duplicate_employee_review_dates
FROM (
    SELECT employee_id, review_date, COUNT(*) AS cnt
    FROM Reviews
    GROUP BY employee_id, review_date
    HAVING cnt > 1
) AS dr;

SELECT COUNT(*) AS invalid_review_dates
FROM Reviews r
INNER JOIN Employees e ON r.employee_id = e.employee_id
WHERE r.review_date < e.hire_date
   OR r.review_date < DATE('2015-01-01')
   OR r.review_date > DATE('2025-12-31');

SELECT COUNT(*) AS invalid_review_ratings
FROM Reviews
WHERE performance_rating NOT BETWEEN 1 AND 5
   OR job_satisfaction NOT BETWEEN 1 AND 4
   OR work_life_balance NOT BETWEEN 1 AND 4
   OR environment_satisfaction NOT BETWEEN 1 AND 4;

SELECT YEAR(review_date) AS review_year, COUNT(*) AS review_count, ROUND(AVG(performance_rating), 3) AS avg_rating
FROM Reviews
GROUP BY YEAR(review_date)
ORDER BY review_year;

-- 5. Confirm Employees, Employee_History, and DWH remain unchanged
SELECT 'Departments' AS tbl, COUNT(*) AS cnt FROM employee_oltp.Departments
UNION ALL SELECT 'Employees', COUNT(*) FROM employee_oltp.Employees
UNION ALL SELECT 'Employee_History', COUNT(*) FROM employee_oltp.Employee_History
UNION ALL SELECT 'Projects', COUNT(*) FROM employee_oltp.Projects
UNION ALL SELECT 'Assignments', COUNT(*) FROM employee_oltp.Assignments
UNION ALL SELECT 'Reviews', COUNT(*) FROM employee_oltp.Reviews
UNION ALL SELECT 'DWH_Dim_Department', COUNT(*) FROM employee_dwh.Dim_Department
UNION ALL SELECT 'DWH_Dim_Employee', COUNT(*) FROM employee_dwh.Dim_Employee
UNION ALL SELECT 'DWH_Dim_Project', COUNT(*) FROM employee_dwh.Dim_Project
UNION ALL SELECT 'DWH_Fact_PerformanceReviews', COUNT(*) FROM employee_dwh.Fact_PerformanceReviews;
