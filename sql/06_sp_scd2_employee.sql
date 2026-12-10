-- =============================================================================
-- 06_sp_scd2_employee.sql
-- Purpose : Implement Slowly Changing Dimension Type 2 (SCD2) stored procedures
--           for employee_dwh.Dim_Employee:
--             1. sp_scd2_dim_employee_single(IN p_employee_id INT)
--             2. sp_scd2_dim_employee()
--
-- Documented Design & Reconstruction Assumptions:
--   1. Dim_Employee tracks: full_name (CONCAT(first_name, ' ', last_name)),
--      job_role, job_level, monthly_income, department_id, department_name
--      (resolved via employee_dwh.Dim_Department), attrition, and overtime.
--   2. Snapshot date for initial current OLTP state: 2025-12-31.
--   3. Historical attrition and overtime: employee_oltp.Employee_History does
--      not record attrition or overtime, so historical SCD2 versions
--      (is_current = 0) store NULL for attrition and overtime rather than
--      fabricating values; current versions (is_current = 1) carry actual
--      values from employee_oltp.Employees.
--   4. Historical names: Employee_History does not store names, so historical
--      versions map full_name from employee_oltp.Employees.
--   5. Hire-date coverage assumption (Option A): For employees with
--      Employee_History, hire_date is used as start_date for the earliest
--      known historical version (using the earliest Employee_History row's
--      attributes) when hire_date < MIN(effective_date). This is a documented
--      reconstruction assumption for continuous date coverage (covering early
--      performance reviews), not a verified historical fact. Employees without
--      history start at hire_date.
--   6. Same-day precedence rule: On duplicate effective_date in source
--      history, the latest history_id wins; for incremental same-day changes
--      (new effective_date = current version's start_date), the active row is
--      updated in place so no duplicate effective-date rows or zero/negative
--      ranges are created.
-- Target  : MySQL 8.0
-- =============================================================================

USE employee_dwh;

DROP PROCEDURE IF EXISTS employee_dwh.sp_scd2_dim_employee_single;
DROP PROCEDURE IF EXISTS employee_dwh.sp_scd2_dim_employee;

DELIMITER //

-- -----------------------------------------------------------------------------
-- Procedure: sp_scd2_dim_employee_single(IN p_employee_id INT)
-- Reconstructs full SCD2 history for a new employee or incrementally expires
-- and inserts a new version if tracked current attributes changed.
-- -----------------------------------------------------------------------------
CREATE PROCEDURE employee_dwh.sp_scd2_dim_employee_single(IN p_employee_id INT)
BEGIN
    DECLARE v_missing_dept INT DEFAULT 0;

    DECLARE EXIT HANDLER FOR SQLEXCEPTION
    BEGIN
        ROLLBACK;
        RESIGNAL;
    END;

    -- Guard: ensure Dim_Department contains the employee's current & historical depts
    SELECT COUNT(*) INTO v_missing_dept
    FROM (
        SELECT e.department_id
        FROM employee_oltp.Employees e
        WHERE e.employee_id = p_employee_id
        UNION
        SELECT eh.department_id
        FROM employee_oltp.Employee_History eh
        WHERE eh.employee_id = p_employee_id
    ) req
    LEFT JOIN employee_dwh.Dim_Department dd
        ON dd.department_id = req.department_id
    WHERE dd.department_key IS NULL;

    IF v_missing_dept > 0 THEN
        SIGNAL SQLSTATE '45000'
            SET MESSAGE_TEXT = 'Dim_Department is missing department(s) for employee; run sp_load_dim_department() first.';
    END IF;

    START TRANSACTION;

    -- -------------------------------------------------------------------------
    -- Step 1: Initial SCD2 timeline reconstruction if employee not yet in DWH
    -- -------------------------------------------------------------------------
    INSERT INTO employee_dwh.Dim_Employee (
        employee_id,
        full_name,
        job_role,
        job_level,
        monthly_income,
        department_id,
        department_name,
        attrition,
        overtime,
        start_date,
        end_date,
        is_current
    )
    WITH target_emp AS (
        SELECT
            e.employee_id,
            CONCAT(e.first_name, ' ', e.last_name) AS full_name,
            e.job_role,
            e.job_level,
            e.monthly_income,
            e.department_id,
            dd.department_name,
            e.hire_date,
            e.attrition,
            e.overtime
        FROM employee_oltp.Employees e
        INNER JOIN employee_dwh.Dim_Department dd
            ON dd.department_id = e.department_id
        WHERE e.employee_id = p_employee_id
          AND NOT EXISTS (
              SELECT 1
              FROM employee_dwh.Dim_Employee dim
              WHERE dim.employee_id = e.employee_id
          )
    ),
    dedup_history AS (
        SELECT
            eh.employee_id,
            eh.department_id,
            eh.job_role,
            eh.job_level,
            eh.monthly_income,
            eh.effective_date,
            ROW_NUMBER() OVER (
                PARTITION BY eh.employee_id, eh.effective_date
                ORDER BY eh.history_id DESC
            ) AS same_day_rn
        FROM employee_oltp.Employee_History eh
        INNER JOIN target_emp te
            ON te.employee_id = eh.employee_id
        WHERE eh.effective_date < DATE('2025-12-31')
    ),
    ranked_history AS (
        SELECT
            dh.employee_id,
            te.full_name,
            dh.job_role,
            dh.job_level,
            dh.monthly_income,
            dh.department_id,
            ddh.department_name AS hist_department_name,
            dh.effective_date,
            te.hire_date,
            te.attrition AS curr_attrition,
            te.overtime  AS curr_overtime,
            ROW_NUMBER() OVER (
                PARTITION BY dh.employee_id
                ORDER BY dh.effective_date ASC
            ) AS seq_no,
            LEAD(dh.effective_date) OVER (
                PARTITION BY dh.employee_id
                ORDER BY dh.effective_date ASC
            ) AS next_eff_date,
            COUNT(*) OVER (
                PARTITION BY dh.employee_id
            ) AS total_hist,
            CASE
                WHEN dh.department_id  <=> te.department_id
                 AND dh.job_role       <=> te.job_role
                 AND dh.job_level      <=> te.job_level
                 AND dh.monthly_income <=> te.monthly_income
                THEN 1 ELSE 0
            END AS matches_current
        FROM dedup_history dh
        INNER JOIN target_emp te
            ON te.employee_id = dh.employee_id
        INNER JOIN employee_dwh.Dim_Department ddh
            ON ddh.department_id = dh.department_id
        WHERE dh.same_day_rn = 1
    ),
    latest_hist AS (
        SELECT employee_id, matches_current
        FROM ranked_history
        WHERE seq_no = total_hist
    ),
    timeline_rows AS (
        -- Historical rows from Employee_History (with earliest anchored at hire_date)
        SELECT
            rh.employee_id,
            rh.full_name,
            rh.job_role,
            rh.job_level,
            rh.monthly_income,
            rh.department_id,
            rh.hist_department_name AS department_name,
            CASE
                WHEN rh.seq_no = rh.total_hist AND rh.matches_current = 1 THEN rh.curr_attrition
                ELSE NULL
            END AS attrition,
            CASE
                WHEN rh.seq_no = rh.total_hist AND rh.matches_current = 1 THEN rh.curr_overtime
                ELSE NULL
            END AS overtime,
            CASE
                WHEN rh.seq_no = 1 THEN LEAST(rh.hire_date, rh.effective_date)
                ELSE rh.effective_date
            END AS start_date,
            CASE
                WHEN rh.next_eff_date IS NOT NULL THEN DATE_SUB(rh.next_eff_date, INTERVAL 1 DAY)
                WHEN rh.matches_current = 1 THEN DATE('9999-12-31')
                ELSE DATE_SUB(DATE('2025-12-31'), INTERVAL 1 DAY)
            END AS end_date,
            CASE
                WHEN rh.seq_no = rh.total_hist AND rh.matches_current = 1 THEN 1
                ELSE 0
            END AS is_current
        FROM ranked_history rh

        UNION ALL

        -- Current snapshot row (if no history or latest history differs from current)
        SELECT
            te.employee_id,
            te.full_name,
            te.job_role,
            te.job_level,
            te.monthly_income,
            te.department_id,
            te.department_name,
            te.attrition,
            te.overtime,
            CASE
                WHEN lh.employee_id IS NULL THEN te.hire_date
                ELSE DATE('2025-12-31')
            END AS start_date,
            DATE('9999-12-31') AS end_date,
            1 AS is_current
        FROM target_emp te
        LEFT JOIN latest_hist lh
            ON lh.employee_id = te.employee_id
        WHERE lh.employee_id IS NULL
           OR lh.matches_current = 0
    )
    SELECT
        employee_id,
        full_name,
        job_role,
        job_level,
        monthly_income,
        department_id,
        department_name,
        attrition,
        overtime,
        start_date,
        end_date,
        is_current
    FROM timeline_rows
    ORDER BY employee_id ASC, start_date ASC;

    -- -------------------------------------------------------------------------
    -- Step 2: Incremental SCD2 update if employee already exists with is_current = 1
    -- -------------------------------------------------------------------------
    -- 2a. Expire prior current row when a tracked attribute changed on a newer date
    UPDATE employee_dwh.Dim_Employee d
    INNER JOIN employee_oltp.Employees e
        ON e.employee_id = d.employee_id
    INNER JOIN employee_dwh.Dim_Department dd
        ON dd.department_id = e.department_id
    LEFT JOIN (
        SELECT employee_id, MAX(effective_date) AS max_eff_date
        FROM employee_oltp.Employee_History
        WHERE employee_id = p_employee_id
        GROUP BY employee_id
    ) mh
        ON mh.employee_id = e.employee_id
    SET
        d.end_date = DATE_SUB(
            CASE
                WHEN mh.max_eff_date IS NOT NULL AND mh.max_eff_date > d.start_date
                THEN mh.max_eff_date
                ELSE GREATEST(d.start_date, CURDATE())
            END,
            INTERVAL 1 DAY
        ),
        d.is_current = 0
    WHERE d.employee_id = p_employee_id
      AND d.is_current = 1
      AND (
          CASE
              WHEN mh.max_eff_date IS NOT NULL AND mh.max_eff_date > d.start_date
              THEN mh.max_eff_date
              ELSE GREATEST(d.start_date, CURDATE())
          END
      ) > d.start_date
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

    -- 2b. Same-day change precedence rule (latest change on same start_date wins in place)
    UPDATE employee_dwh.Dim_Employee d
    INNER JOIN employee_oltp.Employees e
        ON e.employee_id = d.employee_id
    INNER JOIN employee_dwh.Dim_Department dd
        ON dd.department_id = e.department_id
    SET
        d.full_name       = CONCAT(e.first_name, ' ', e.last_name),
        d.job_role        = e.job_role,
        d.job_level       = e.job_level,
        d.monthly_income  = e.monthly_income,
        d.department_id   = e.department_id,
        d.department_name = dd.department_name,
        d.attrition       = e.attrition,
        d.overtime        = e.overtime
    WHERE d.employee_id = p_employee_id
      AND d.is_current = 1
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

    -- 2c. Insert new current version for employee expired in Step 2a
    INSERT INTO employee_dwh.Dim_Employee (
        employee_id,
        full_name,
        job_role,
        job_level,
        monthly_income,
        department_id,
        department_name,
        attrition,
        overtime,
        start_date,
        end_date,
        is_current
    )
    SELECT
        e.employee_id,
        CONCAT(e.first_name, ' ', e.last_name),
        e.job_role,
        e.job_level,
        e.monthly_income,
        e.department_id,
        dd.department_name,
        e.attrition,
        e.overtime,
        CASE
            WHEN mh.max_eff_date IS NOT NULL AND mh.max_eff_date > prev.max_prev_start
            THEN mh.max_eff_date
            ELSE GREATEST(prev.max_prev_start, CURDATE())
        END AS start_date,
        DATE('9999-12-31') AS end_date,
        1 AS is_current
    FROM employee_oltp.Employees e
    INNER JOIN employee_dwh.Dim_Department dd
        ON dd.department_id = e.department_id
    INNER JOIN (
        SELECT employee_id, MAX(start_date) AS max_prev_start
        FROM employee_dwh.Dim_Employee
        WHERE employee_id = p_employee_id
        GROUP BY employee_id
    ) prev
        ON prev.employee_id = e.employee_id
    LEFT JOIN (
        SELECT employee_id, MAX(effective_date) AS max_eff_date
        FROM employee_oltp.Employee_History
        WHERE employee_id = p_employee_id
        GROUP BY employee_id
    ) mh
        ON mh.employee_id = e.employee_id
    WHERE e.employee_id = p_employee_id
      AND NOT EXISTS (
          SELECT 1
          FROM employee_dwh.Dim_Employee curr
          WHERE curr.employee_id = e.employee_id
            AND curr.is_current = 1
      );

    COMMIT;
END //

-- -----------------------------------------------------------------------------
-- Procedure: sp_scd2_dim_employee()
-- Set-based SCD Type 2 load & synchronization across all 100,000+ OLTP
-- employees. Shares the exact same timeline reconstruction and incremental
-- update rules as sp_scd2_dim_employee_single(), avoiding slow row-by-row
-- cursors.
-- -----------------------------------------------------------------------------
CREATE PROCEDURE employee_dwh.sp_scd2_dim_employee()
BEGIN
    DECLARE v_missing_dept INT DEFAULT 0;

    DECLARE EXIT HANDLER FOR SQLEXCEPTION
    BEGIN
        ROLLBACK;
        RESIGNAL;
    END;

    -- Guard: ensure Dim_Department contains all current & historical OLTP depts
    SELECT COUNT(*) INTO v_missing_dept
    FROM (
        SELECT department_id FROM employee_oltp.Employees
        UNION
        SELECT department_id FROM employee_oltp.Employee_History
    ) req
    LEFT JOIN employee_dwh.Dim_Department dd
        ON dd.department_id = req.department_id
    WHERE dd.department_key IS NULL;

    IF v_missing_dept > 0 THEN
        SIGNAL SQLSTATE '45000'
            SET MESSAGE_TEXT = 'Dim_Department is missing department(s); run sp_load_dim_department() first.';
    END IF;

    START TRANSACTION;

    -- -------------------------------------------------------------------------
    -- Step 1: Set-based initial SCD2 timeline reconstruction for new employees
    -- -------------------------------------------------------------------------
    INSERT INTO employee_dwh.Dim_Employee (
        employee_id,
        full_name,
        job_role,
        job_level,
        monthly_income,
        department_id,
        department_name,
        attrition,
        overtime,
        start_date,
        end_date,
        is_current
    )
    WITH new_emps AS (
        SELECT
            e.employee_id,
            CONCAT(e.first_name, ' ', e.last_name) AS full_name,
            e.job_role,
            e.job_level,
            e.monthly_income,
            e.department_id,
            dd.department_name,
            e.hire_date,
            e.attrition,
            e.overtime
        FROM employee_oltp.Employees e
        INNER JOIN employee_dwh.Dim_Department dd
            ON dd.department_id = e.department_id
        WHERE NOT EXISTS (
            SELECT 1
            FROM employee_dwh.Dim_Employee dim
            WHERE dim.employee_id = e.employee_id
        )
    ),
    dedup_history AS (
        SELECT
            eh.employee_id,
            eh.department_id,
            eh.job_role,
            eh.job_level,
            eh.monthly_income,
            eh.effective_date,
            ROW_NUMBER() OVER (
                PARTITION BY eh.employee_id, eh.effective_date
                ORDER BY eh.history_id DESC
            ) AS same_day_rn
        FROM employee_oltp.Employee_History eh
        INNER JOIN new_emps ne
            ON ne.employee_id = eh.employee_id
        WHERE eh.effective_date < DATE('2025-12-31')
    ),
    ranked_history AS (
        SELECT
            dh.employee_id,
            ne.full_name,
            dh.job_role,
            dh.job_level,
            dh.monthly_income,
            dh.department_id,
            ddh.department_name AS hist_department_name,
            dh.effective_date,
            ne.hire_date,
            ne.attrition AS curr_attrition,
            ne.overtime  AS curr_overtime,
            ROW_NUMBER() OVER (
                PARTITION BY dh.employee_id
                ORDER BY dh.effective_date ASC
            ) AS seq_no,
            LEAD(dh.effective_date) OVER (
                PARTITION BY dh.employee_id
                ORDER BY dh.effective_date ASC
            ) AS next_eff_date,
            COUNT(*) OVER (
                PARTITION BY dh.employee_id
            ) AS total_hist,
            CASE
                WHEN dh.department_id  <=> ne.department_id
                 AND dh.job_role       <=> ne.job_role
                 AND dh.job_level      <=> ne.job_level
                 AND dh.monthly_income <=> ne.monthly_income
                THEN 1 ELSE 0
            END AS matches_current
        FROM dedup_history dh
        INNER JOIN new_emps ne
            ON ne.employee_id = dh.employee_id
        INNER JOIN employee_dwh.Dim_Department ddh
            ON ddh.department_id = dh.department_id
        WHERE dh.same_day_rn = 1
    ),
    latest_hist AS (
        SELECT employee_id, matches_current
        FROM ranked_history
        WHERE seq_no = total_hist
    ),
    timeline_rows AS (
        -- Historical rows from Employee_History (earliest anchored at hire_date)
        SELECT
            rh.employee_id,
            rh.full_name,
            rh.job_role,
            rh.job_level,
            rh.monthly_income,
            rh.department_id,
            rh.hist_department_name AS department_name,
            CASE
                WHEN rh.seq_no = rh.total_hist AND rh.matches_current = 1 THEN rh.curr_attrition
                ELSE NULL
            END AS attrition,
            CASE
                WHEN rh.seq_no = rh.total_hist AND rh.matches_current = 1 THEN rh.curr_overtime
                ELSE NULL
            END AS overtime,
            CASE
                WHEN rh.seq_no = 1 THEN LEAST(rh.hire_date, rh.effective_date)
                ELSE rh.effective_date
            END AS start_date,
            CASE
                WHEN rh.next_eff_date IS NOT NULL THEN DATE_SUB(rh.next_eff_date, INTERVAL 1 DAY)
                WHEN rh.matches_current = 1 THEN DATE('9999-12-31')
                ELSE DATE_SUB(DATE('2025-12-31'), INTERVAL 1 DAY)
            END AS end_date,
            CASE
                WHEN rh.seq_no = rh.total_hist AND rh.matches_current = 1 THEN 1
                ELSE 0
            END AS is_current
        FROM ranked_history rh

        UNION ALL

        -- Current snapshot row (if no history or latest history differs from current)
        SELECT
            ne.employee_id,
            ne.full_name,
            ne.job_role,
            ne.job_level,
            ne.monthly_income,
            ne.department_id,
            ne.department_name,
            ne.attrition,
            ne.overtime,
            CASE
                WHEN lh.employee_id IS NULL THEN ne.hire_date
                ELSE DATE('2025-12-31')
            END AS start_date,
            DATE('9999-12-31') AS end_date,
            1 AS is_current
        FROM new_emps ne
        LEFT JOIN latest_hist lh
            ON lh.employee_id = ne.employee_id
        WHERE lh.employee_id IS NULL
           OR lh.matches_current = 0
    )
    SELECT
        employee_id,
        full_name,
        job_role,
        job_level,
        monthly_income,
        department_id,
        department_name,
        attrition,
        overtime,
        start_date,
        end_date,
        is_current
    FROM timeline_rows
    ORDER BY employee_id ASC, start_date ASC;

    -- -------------------------------------------------------------------------
    -- Step 2: Set-based incremental SCD2 updates for existing employees
    -- -------------------------------------------------------------------------
    -- 2a. Expire prior current rows where tracked attributes changed on a newer date
    UPDATE employee_dwh.Dim_Employee d
    INNER JOIN employee_oltp.Employees e
        ON e.employee_id = d.employee_id
    INNER JOIN employee_dwh.Dim_Department dd
        ON dd.department_id = e.department_id
    LEFT JOIN (
        SELECT employee_id, MAX(effective_date) AS max_eff_date
        FROM employee_oltp.Employee_History
        GROUP BY employee_id
    ) mh
        ON mh.employee_id = e.employee_id
    SET
        d.end_date = DATE_SUB(
            CASE
                WHEN mh.max_eff_date IS NOT NULL AND mh.max_eff_date > d.start_date
                THEN mh.max_eff_date
                ELSE GREATEST(d.start_date, CURDATE())
            END,
            INTERVAL 1 DAY
        ),
        d.is_current = 0
    WHERE d.is_current = 1
      AND (
          CASE
              WHEN mh.max_eff_date IS NOT NULL AND mh.max_eff_date > d.start_date
              THEN mh.max_eff_date
              ELSE GREATEST(d.start_date, CURDATE())
          END
      ) > d.start_date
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

    -- 2b. Same-day change precedence rule (update in place when date = start_date)
    UPDATE employee_dwh.Dim_Employee d
    INNER JOIN employee_oltp.Employees e
        ON e.employee_id = d.employee_id
    INNER JOIN employee_dwh.Dim_Department dd
        ON dd.department_id = e.department_id
    SET
        d.full_name       = CONCAT(e.first_name, ' ', e.last_name),
        d.job_role        = e.job_role,
        d.job_level       = e.job_level,
        d.monthly_income  = e.monthly_income,
        d.department_id   = e.department_id,
        d.department_name = dd.department_name,
        d.attrition       = e.attrition,
        d.overtime        = e.overtime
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

    -- 2c. Insert new current versions for employees expired in Step 2a
    INSERT INTO employee_dwh.Dim_Employee (
        employee_id,
        full_name,
        job_role,
        job_level,
        monthly_income,
        department_id,
        department_name,
        attrition,
        overtime,
        start_date,
        end_date,
        is_current
    )
    SELECT
        e.employee_id,
        CONCAT(e.first_name, ' ', e.last_name),
        e.job_role,
        e.job_level,
        e.monthly_income,
        e.department_id,
        dd.department_name,
        e.attrition,
        e.overtime,
        CASE
            WHEN mh.max_eff_date IS NOT NULL AND mh.max_eff_date > prev.max_prev_start
            THEN mh.max_eff_date
            ELSE GREATEST(prev.max_prev_start, CURDATE())
        END AS start_date,
        DATE('9999-12-31') AS end_date,
        1 AS is_current
    FROM employee_oltp.Employees e
    INNER JOIN employee_dwh.Dim_Department dd
        ON dd.department_id = e.department_id
    INNER JOIN (
        SELECT employee_id, MAX(start_date) AS max_prev_start
        FROM employee_dwh.Dim_Employee
        GROUP BY employee_id
    ) prev
        ON prev.employee_id = e.employee_id
    LEFT JOIN (
        SELECT employee_id, MAX(effective_date) AS max_eff_date
        FROM employee_oltp.Employee_History
        GROUP BY employee_id
    ) mh
        ON mh.employee_id = e.employee_id
    WHERE NOT EXISTS (
        SELECT 1
        FROM employee_dwh.Dim_Employee curr
        WHERE curr.employee_id = e.employee_id
          AND curr.is_current = 1
    )
    ORDER BY e.employee_id ASC;

    COMMIT;
END //

DELIMITER ;
