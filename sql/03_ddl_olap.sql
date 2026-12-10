-- =============================================================================
-- 03_ddl_olap.sql
-- Purpose : Create the OLAP Star Schema (employee_dwh) with surrogate keys,
--           SCD Type 2 Dim_Employee, Dim_Department, Dim_Project (with -1
--           "No Project" member), Dim_Date, and Fact_PerformanceReviews.
-- Grain   : Fact_PerformanceReviews has one row per performance review.
-- Target  : MySQL 8.0 (InnoDB, utf8mb4)
-- =============================================================================

CREATE DATABASE IF NOT EXISTS employee_dwh
    CHARACTER SET utf8mb4
    COLLATE utf8mb4_unicode_ci;

USE employee_dwh;

-- -----------------------------------------------------------------------------
-- Dimension 1: Dim_Department
-- -----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS Dim_Department (
    department_key  INT          NOT NULL AUTO_INCREMENT,
    department_id   INT          NOT NULL,
    department_name VARCHAR(100) NOT NULL,
    PRIMARY KEY (department_key),
    UNIQUE KEY uq_dim_dept_business_id (department_id)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- -----------------------------------------------------------------------------
-- Dimension 2: Dim_Employee (SCD Type 2)
-- employee_id is intentionally NON-UNIQUE so multiple historical versions can
-- coexist, bounded by [start_date, end_date] with end_date = '9999-12-31' and
-- is_current = 1 for the active version.
-- attrition and overtime allow NULL for historical versions (is_current = 0)
-- because Employee_History does not track those attributes; current versions
-- populate them from employee_oltp.Employees.
-- -----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS Dim_Employee (
    employee_key    BIGINT           NOT NULL AUTO_INCREMENT,
    employee_id     INT              NOT NULL,
    full_name       VARCHAR(200)     NOT NULL,
    job_role        VARCHAR(100)     NOT NULL,
    job_level       TINYINT UNSIGNED NOT NULL,
    monthly_income  DECIMAL(12, 2)   NOT NULL,
    department_id   INT              NOT NULL,
    department_name VARCHAR(100)     NOT NULL,
    attrition       CHAR(1)          NULL DEFAULT NULL,
    overtime        CHAR(1)          NULL DEFAULT NULL,
    start_date      DATE             NOT NULL,
    end_date        DATE             NOT NULL DEFAULT '9999-12-31',
    is_current      TINYINT(1)       NOT NULL DEFAULT 1,
    PRIMARY KEY (employee_key),
    KEY idx_dim_emp_business_current (employee_id, is_current),
    KEY idx_dim_emp_point_in_time (employee_id, start_date, end_date),
    KEY idx_dim_emp_dept_current (department_id, is_current),
    CONSTRAINT chk_dim_emp_job_level CHECK (job_level BETWEEN 1 AND 5),
    CONSTRAINT chk_dim_emp_income CHECK (monthly_income > 0),
    CONSTRAINT chk_dim_emp_attrition CHECK (attrition IS NULL OR attrition IN ('Y', 'N')),
    CONSTRAINT chk_dim_emp_overtime CHECK (overtime IS NULL OR overtime IN ('Y', 'N')),
    CONSTRAINT chk_dim_emp_is_current CHECK (is_current IN (0, 1)),
    CONSTRAINT chk_dim_emp_dates CHECK (end_date >= start_date)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- -----------------------------------------------------------------------------
-- Dimension 3: Dim_Project
-- Reserves project_key = -1 for "No Project" (reviews with NULL project_id).
-- -----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS Dim_Project (
    project_key  INT          NOT NULL AUTO_INCREMENT,
    project_id   INT          NOT NULL,
    project_name VARCHAR(150) NOT NULL,
    status       VARCHAR(30)  NOT NULL,
    start_date   DATE         NULL,
    end_date     DATE         NULL,
    PRIMARY KEY (project_key),
    UNIQUE KEY uq_dim_project_business_id (project_id)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- Ensure the unknown/default "No Project" member exists safely on reruns
INSERT INTO Dim_Project (project_key, project_id, project_name, status, start_date, end_date)
VALUES (-1, -1, 'No Project', 'N/A', NULL, NULL)
ON DUPLICATE KEY UPDATE
    project_name = VALUES(project_name),
    status       = VALUES(status);

-- Keep auto-increment starting at 1 or above for real projects
ALTER TABLE Dim_Project AUTO_INCREMENT = 1;

-- -----------------------------------------------------------------------------
-- Dimension 4: Dim_Date
-- Natural integer key YYYYMMDD; populated by 09_dim_date_seed.sql.
-- -----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS Dim_Date (
    date_key   INT         NOT NULL,
    full_date  DATE        NOT NULL,
    year       SMALLINT    NOT NULL,
    quarter    TINYINT     NOT NULL,
    month      TINYINT     NOT NULL,
    month_name VARCHAR(15) NOT NULL,
    week       TINYINT     NOT NULL,
    day        TINYINT     NOT NULL,
    is_weekend TINYINT(1)  NOT NULL,
    PRIMARY KEY (date_key),
    UNIQUE KEY uq_dim_date_full_date (full_date),
    KEY idx_dim_date_yqm (year, quarter, month),
    CONSTRAINT chk_dim_date_quarter CHECK (quarter BETWEEN 1 AND 4),
    CONSTRAINT chk_dim_date_month CHECK (month BETWEEN 1 AND 12),
    CONSTRAINT chk_dim_date_day CHECK (day BETWEEN 1 AND 31),
    CONSTRAINT chk_dim_date_weekend CHECK (is_weekend IN (0, 1))
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- -----------------------------------------------------------------------------
-- Fact Table: Fact_PerformanceReviews
-- Grain: One row per performance review (enforced via uq_fact_review_id).
-- Links to historical Dim_Employee versions via surrogate employee_key.
-- -----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS Fact_PerformanceReviews (
    fact_id                  BIGINT           NOT NULL AUTO_INCREMENT,
    review_id                BIGINT           NOT NULL,
    employee_key             BIGINT           NOT NULL,
    department_key           INT              NOT NULL,
    project_key              INT              NOT NULL DEFAULT -1,
    date_key                 INT              NOT NULL,
    performance_rating       TINYINT UNSIGNED NOT NULL,
    job_satisfaction         TINYINT UNSIGNED NOT NULL,
    work_life_balance        TINYINT UNSIGNED NOT NULL,
    environment_satisfaction TINYINT UNSIGNED NOT NULL,
    attrition_flag           TINYINT(1)       NOT NULL,
    PRIMARY KEY (fact_id),
    UNIQUE KEY uq_fact_review_id (review_id),
    KEY idx_fact_employee_key (employee_key),
    KEY idx_fact_department_key (department_key),
    KEY idx_fact_project_key (project_key),
    KEY idx_fact_date_key (date_key),
    CONSTRAINT fk_fact_dim_employee
        FOREIGN KEY (employee_key) REFERENCES Dim_Employee (employee_key)
        ON UPDATE CASCADE
        ON DELETE RESTRICT,
    CONSTRAINT fk_fact_dim_department
        FOREIGN KEY (department_key) REFERENCES Dim_Department (department_key)
        ON UPDATE CASCADE
        ON DELETE RESTRICT,
    CONSTRAINT fk_fact_dim_project
        FOREIGN KEY (project_key) REFERENCES Dim_Project (project_key)
        ON UPDATE CASCADE
        ON DELETE RESTRICT,
    CONSTRAINT fk_fact_dim_date
        FOREIGN KEY (date_key) REFERENCES Dim_Date (date_key)
        ON UPDATE CASCADE
        ON DELETE RESTRICT,
    CONSTRAINT chk_fact_perf_rating CHECK (performance_rating BETWEEN 1 AND 5),
    CONSTRAINT chk_fact_job_sat CHECK (job_satisfaction BETWEEN 1 AND 4),
    CONSTRAINT chk_fact_wlb CHECK (work_life_balance BETWEEN 1 AND 4),
    CONSTRAINT chk_fact_env_sat CHECK (environment_satisfaction BETWEEN 1 AND 4),
    CONSTRAINT chk_fact_attrition_flag CHECK (attrition_flag IN (0, 1))
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;
