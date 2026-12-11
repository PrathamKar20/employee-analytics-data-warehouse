-- =============================================================================
-- 05_sp_dimensions.sql
-- Purpose : Create dimension-loading stored procedures in employee_dwh:
--             1. sp_load_dim_department()
--             2. sp_load_dim_project()
-- Notes   :
--   - Uses two-step UPDATE (on actual attribute changes via NULL-safe <=>) +
--     INSERT ... WHERE NOT EXISTS so surrogate keys and AUTO_INCREMENT values
--     are preserved across idempotent reruns (no deprecated VALUES() syntax).
--   - Protects the special Dim_Project unknown member (project_key = -1,
--     project_id = -1, 'No Project') from modification or deletion.
--   - Includes transaction boundaries and SQLEXCEPTION rollback + RESIGNAL.
-- Target  : MySQL 8.0
-- =============================================================================

USE employee_dwh;

DROP PROCEDURE IF EXISTS employee_dwh.sp_load_dim_department;
DROP PROCEDURE IF EXISTS employee_dwh.sp_load_dim_project;

DELIMITER //

-- -----------------------------------------------------------------------------
-- Procedure: sp_load_dim_department()
-- Loads and synchronizes employee_oltp.Departments into Dim_Department
-- using department_id as the stable business key.
-- -----------------------------------------------------------------------------
CREATE PROCEDURE employee_dwh.sp_load_dim_department()
BEGIN
    DECLARE EXIT HANDLER FOR SQLEXCEPTION
    BEGIN
        ROLLBACK;
        RESIGNAL;
    END;

    START TRANSACTION;

    -- 1. Update descriptive attributes for existing departments only if changed
    UPDATE employee_dwh.Dim_Department AS dim
    INNER JOIN employee_oltp.Departments AS src
        ON src.department_id = dim.department_id
    SET dim.department_name = src.department_name
    WHERE NOT (dim.department_name <=> src.department_name);

    -- 2. Insert newly added OLTP departments without touching existing keys
    INSERT INTO employee_dwh.Dim_Department (
        department_id,
        department_name
    )
    SELECT
        src.department_id,
        src.department_name
    FROM employee_oltp.Departments AS src
    WHERE NOT EXISTS (
        SELECT 1
        FROM employee_dwh.Dim_Department AS dim
        WHERE dim.department_id = src.department_id
    )
    ORDER BY src.department_id;

    COMMIT;
END //

-- -----------------------------------------------------------------------------
-- Procedure: sp_load_dim_project()
-- Loads and synchronizes employee_oltp.Projects into Dim_Project using
-- project_id as the stable business key. Preserves existing surrogate keys
-- and never modifies or deletes the special 'No Project' row (project_key = -1).
-- -----------------------------------------------------------------------------
CREATE PROCEDURE employee_dwh.sp_load_dim_project()
BEGIN
    DECLARE EXIT HANDLER FOR SQLEXCEPTION
    BEGIN
        ROLLBACK;
        RESIGNAL;
    END;

    START TRANSACTION;

    -- 0. Safeguard: ensure the special 'No Project' unknown member (-1) exists
    INSERT INTO employee_dwh.Dim_Project (
        project_key,
        project_id,
        project_name,
        status,
        start_date,
        end_date
    )
    SELECT -1, -1, 'No Project', 'N/A', NULL, NULL
    WHERE NOT EXISTS (
        SELECT 1
        FROM employee_dwh.Dim_Project AS dim
        WHERE dim.project_key = -1
    );

    -- 1. Update descriptive attributes for existing real projects if changed
    --    Explicitly excludes the special unknown member (project_key = -1).
    UPDATE employee_dwh.Dim_Project AS dim
    INNER JOIN employee_oltp.Projects AS src
        ON src.project_id = dim.project_id
    SET
        dim.project_name = src.project_name,
        dim.status       = src.status,
        dim.start_date   = src.start_date,
        dim.end_date     = src.end_date
    WHERE dim.project_key <> -1
      AND (
          NOT (dim.project_name <=> src.project_name)
          OR NOT (dim.status     <=> src.status)
          OR NOT (dim.start_date <=> src.start_date)
          OR NOT (dim.end_date   <=> src.end_date)
      );

    -- 2. Insert new OLTP projects (project_id > 0) without disturbing keys
    INSERT INTO employee_dwh.Dim_Project (
        project_id,
        project_name,
        status,
        start_date,
        end_date
    )
    SELECT
        src.project_id,
        src.project_name,
        src.status,
        src.start_date,
        src.end_date
    FROM employee_oltp.Projects AS src
    WHERE src.project_id > 0
      AND NOT EXISTS (
          SELECT 1
          FROM employee_dwh.Dim_Project AS dim
          WHERE dim.project_id = src.project_id
      )
    ORDER BY src.project_id;

    COMMIT;
END //

DELIMITER ;
