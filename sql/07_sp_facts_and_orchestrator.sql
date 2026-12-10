-- =============================================================================
-- 07_sp_facts_and_orchestrator.sql
-- Purpose : Implement fact-loading and full ETL orchestration stored procedures
--           in employee_dwh:
--             1. sp_load_fact_reviews()
--             2. sp_run_full_etl()
--
-- Semantic & Architectural Notes:
--   1. Grain of Fact_PerformanceReviews: 1 row per OLTP Reviews.review_id
--      (enforced via UNIQUE KEY uq_fact_review_id).
--   2. SCD Type 2 Point-in-Time Lookup: Joins Dim_Employee on
--      de.employee_id = r.employee_id AND r.review_date BETWEEN de.start_date
--      AND de.end_date, and resolves department_key using de.department_id
--      (the employee's department at the time of the review, not current).
--   3. Unknown Project Handling: NULL project_id maps via COALESCE(r.project_id, -1)
--      to Dim_Project's reserved unknown member (project_key = -1, 'No Project').
--   4. Attrition Flag Semantics (Decision 1 - Option B):
--      attrition_flag is sourced from employee_oltp.Employees.attrition
--      (CASE WHEN e.attrition = 'Y' THEN 1 ELSE 0 END). It represents the
--      observed current attrition outcome in the source dataset snapshot, NOT
--      point-in-time historical attrition status as of review_date. Historical
--      Dim_Employee versions intentionally retain NULL for attrition/overtime.
--      WARNING: Using attrition_flag as a predictive feature on historical
--      reviews introduces target leakage because the outcome reflects future/final
--      observed attrition rather than status known at review_date.
--   5. Fact Synchronization (Decision 2): Inserts unseen review_id rows and
--      updates existing facts when any mapped dimension key or measure changes
--      (NULL-safe <=>), preserving fact_id and review_id.
--   6. Orchestration Transaction Semantics: MySQL does not support nested
--      transactions. sp_run_full_etl() does NOT wrap child CALLs in an outer
--      START TRANSACTION; each child procedure is independently atomic with
--      ROLLBACK + RESIGNAL. On failure, subsequent steps halt immediately.
--      Because every step is idempotent, re-running sp_run_full_etl() recovers
--      safely without duplicates or surrogate-key churn.
-- Target  : MySQL 8.0
-- =============================================================================

USE employee_dwh;

DROP PROCEDURE IF EXISTS employee_dwh.sp_load_fact_reviews;
DROP PROCEDURE IF EXISTS employee_dwh.sp_run_full_etl;

DELIMITER //

-- -----------------------------------------------------------------------------
-- Procedure: sp_load_fact_reviews()
-- Set-based, idempotent loader and synchronizer for Fact_PerformanceReviews.
-- -----------------------------------------------------------------------------
CREATE PROCEDURE employee_dwh.sp_load_fact_reviews()
BEGIN
    DECLARE v_missing_dates    INT DEFAULT 0;
    DECLARE v_missing_projects INT DEFAULT 0;
    DECLARE v_bad_emp_matches  INT DEFAULT 0;
    DECLARE v_missing_depts    INT DEFAULT 0;
    DECLARE v_missing_oltp_emp INT DEFAULT 0;

    DECLARE EXIT HANDLER FOR SQLEXCEPTION
    BEGIN
        ROLLBACK;
        RESIGNAL;
    END;

    START TRANSACTION;

    -- -------------------------------------------------------------------------
    -- Integrity Guards: fail loudly instead of silently skipping reviews
    -- -------------------------------------------------------------------------
    SELECT COUNT(*) INTO v_missing_oltp_emp
    FROM employee_oltp.Reviews r
    LEFT JOIN employee_oltp.Employees e
        ON e.employee_id = r.employee_id
    WHERE e.employee_id IS NULL;

    IF v_missing_oltp_emp > 0 THEN
        SIGNAL SQLSTATE '45000'
            SET MESSAGE_TEXT = 'Fact load aborted: Reviews reference employee_id(s) missing from employee_oltp.Employees.';
    END IF;

    SELECT COUNT(*) INTO v_missing_dates
    FROM employee_oltp.Reviews r
    LEFT JOIN employee_dwh.Dim_Date dt
        ON dt.full_date = r.review_date
    WHERE dt.date_key IS NULL;

    IF v_missing_dates > 0 THEN
        SIGNAL SQLSTATE '45000'
            SET MESSAGE_TEXT = 'Fact load aborted: Reviews contain review_date(s) missing from Dim_Date.';
    END IF;

    SELECT COUNT(*) INTO v_missing_projects
    FROM employee_oltp.Reviews r
    LEFT JOIN employee_dwh.Dim_Project dp
        ON dp.project_id = COALESCE(r.project_id, -1)
    WHERE dp.project_key IS NULL;

    IF v_missing_projects > 0 THEN
        SIGNAL SQLSTATE '45000'
            SET MESSAGE_TEXT = 'Fact load aborted: Reviews reference project_id(s) or -1 No Project missing from Dim_Project.';
    END IF;

    SELECT COUNT(*) INTO v_bad_emp_matches
    FROM (
        SELECT r.review_id, COUNT(de.employee_key) AS match_cnt
        FROM employee_oltp.Reviews r
        LEFT JOIN employee_dwh.Dim_Employee de
            ON de.employee_id = r.employee_id
           AND r.review_date BETWEEN de.start_date AND de.end_date
        GROUP BY r.review_id
        HAVING match_cnt <> 1
    ) bad_emp;

    IF v_bad_emp_matches > 0 THEN
        SIGNAL SQLSTATE '45000'
            SET MESSAGE_TEXT = 'Fact load aborted: Some Reviews do not match exactly one Dim_Employee SCD2 version.';
    END IF;

    SELECT COUNT(*) INTO v_missing_depts
    FROM employee_oltp.Reviews r
    INNER JOIN employee_dwh.Dim_Employee de
        ON de.employee_id = r.employee_id
       AND r.review_date BETWEEN de.start_date AND de.end_date
    LEFT JOIN employee_dwh.Dim_Department dd
        ON dd.department_id = de.department_id
    WHERE dd.department_key IS NULL;

    IF v_missing_depts > 0 THEN
        SIGNAL SQLSTATE '45000'
            SET MESSAGE_TEXT = 'Fact load aborted: Matched Dim_Employee department_id(s) missing from Dim_Department.';
    END IF;

    -- -------------------------------------------------------------------------
    -- Step 1: Synchronize existing fact rows only when values actually changed
    --         Preserves fact_id and review_id; avoids unnecessary writes.
    -- -------------------------------------------------------------------------
    UPDATE employee_dwh.Fact_PerformanceReviews AS f
    INNER JOIN employee_oltp.Reviews AS r
        ON r.review_id = f.review_id
    INNER JOIN employee_oltp.Employees AS e
        ON e.employee_id = r.employee_id
    INNER JOIN employee_dwh.Dim_Employee AS de
        ON de.employee_id = r.employee_id
       AND r.review_date BETWEEN de.start_date AND de.end_date
    INNER JOIN employee_dwh.Dim_Department AS dd
        ON dd.department_id = de.department_id
    INNER JOIN employee_dwh.Dim_Project AS dp
        ON dp.project_id = COALESCE(r.project_id, -1)
    INNER JOIN employee_dwh.Dim_Date AS dt
        ON dt.full_date = r.review_date
    SET
        f.employee_key             = de.employee_key,
        f.department_key           = dd.department_key,
        f.project_key              = dp.project_key,
        f.date_key                 = dt.date_key,
        f.performance_rating       = r.performance_rating,
        f.job_satisfaction         = r.job_satisfaction,
        f.work_life_balance        = r.work_life_balance,
        f.environment_satisfaction = r.environment_satisfaction,
        f.attrition_flag           = CASE WHEN e.attrition = 'Y' THEN 1 ELSE 0 END
    WHERE NOT (f.employee_key             <=> de.employee_key)
       OR NOT (f.department_key           <=> dd.department_key)
       OR NOT (f.project_key              <=> dp.project_key)
       OR NOT (f.date_key                 <=> dt.date_key)
       OR NOT (f.performance_rating       <=> r.performance_rating)
       OR NOT (f.job_satisfaction         <=> r.job_satisfaction)
       OR NOT (f.work_life_balance        <=> r.work_life_balance)
       OR NOT (f.environment_satisfaction <=> r.environment_satisfaction)
       OR NOT (f.attrition_flag           <=> (CASE WHEN e.attrition = 'Y' THEN 1 ELSE 0 END));

    -- -------------------------------------------------------------------------
    -- Step 2: Insert newly observed performance reviews
    -- -------------------------------------------------------------------------
    INSERT INTO employee_dwh.Fact_PerformanceReviews (
        review_id,
        employee_key,
        department_key,
        project_key,
        date_key,
        performance_rating,
        job_satisfaction,
        work_life_balance,
        environment_satisfaction,
        attrition_flag
    )
    SELECT
        r.review_id,
        de.employee_key,
        dd.department_key,
        dp.project_key,
        dt.date_key,
        r.performance_rating,
        r.job_satisfaction,
        r.work_life_balance,
        r.environment_satisfaction,
        CASE WHEN e.attrition = 'Y' THEN 1 ELSE 0 END AS attrition_flag
    FROM employee_oltp.Reviews AS r
    INNER JOIN employee_oltp.Employees AS e
        ON e.employee_id = r.employee_id
    INNER JOIN employee_dwh.Dim_Employee AS de
        ON de.employee_id = r.employee_id
       AND r.review_date BETWEEN de.start_date AND de.end_date
    INNER JOIN employee_dwh.Dim_Department AS dd
        ON dd.department_id = de.department_id
    INNER JOIN employee_dwh.Dim_Project AS dp
        ON dp.project_id = COALESCE(r.project_id, -1)
    INNER JOIN employee_dwh.Dim_Date AS dt
        ON dt.full_date = r.review_date
    WHERE NOT EXISTS (
        SELECT 1
        FROM employee_dwh.Fact_PerformanceReviews AS f
        WHERE f.review_id = r.review_id
    )
    ORDER BY r.review_id ASC;

    COMMIT;
END //

-- -----------------------------------------------------------------------------
-- Procedure: sp_run_full_etl()
-- Orchestrates all Data Warehouse dimensions and fact loading in dependency
-- order. Pipeline is step-atomic (each child procedure commits/rolls back
-- independently); errors halt subsequent steps and re-signal to the caller.
-- Safe to rerun for idempotent recovery.
-- -----------------------------------------------------------------------------
CREATE PROCEDURE employee_dwh.sp_run_full_etl()
BEGIN
    DECLARE EXIT HANDLER FOR SQLEXCEPTION
    BEGIN
        RESIGNAL;
    END;

    CALL employee_dwh.sp_load_dim_department();
    CALL employee_dwh.sp_load_dim_project();
    CALL employee_dwh.sp_scd2_dim_employee();
    CALL employee_dwh.sp_load_fact_reviews();
END //

DELIMITER ;
