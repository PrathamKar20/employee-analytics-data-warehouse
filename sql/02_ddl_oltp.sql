-- =============================================================================
-- 02_ddl_oltp.sql
-- Purpose : Create the normalized operational (OLTP) schema (employee_oltp)
--           supporting employees, departments, historical changes, projects,
--           project assignments, and performance reviews.
-- Target  : MySQL 8.0 (InnoDB, utf8mb4)
-- =============================================================================

CREATE DATABASE IF NOT EXISTS employee_oltp
    CHARACTER SET utf8mb4
    COLLATE utf8mb4_unicode_ci;

USE employee_oltp;

-- -----------------------------------------------------------------------------
-- 1. Departments
-- -----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS Departments (
    department_id   INT          NOT NULL AUTO_INCREMENT,
    department_name VARCHAR(100) NOT NULL,
    PRIMARY KEY (department_id),
    UNIQUE KEY uq_departments_name (department_name)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- -----------------------------------------------------------------------------
-- 2. Employees
-- Preserves original IBM EmployeeNumber values on bulk load while allowing
-- AUTO_INCREMENT for new employees onboarded via the Streamlit UI.
-- manager_id is a nullable self-referencing FK to support top-level leaders.
-- -----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS Employees (
    employee_id      INT            NOT NULL AUTO_INCREMENT,
    first_name       VARCHAR(80)    NOT NULL,
    last_name        VARCHAR(80)    NOT NULL,
    age              TINYINT UNSIGNED NOT NULL,
    gender           VARCHAR(20)    NOT NULL,
    marital_status   VARCHAR(20)    NOT NULL,
    education        TINYINT UNSIGNED NOT NULL,
    job_role         VARCHAR(100)   NOT NULL,
    job_level        TINYINT UNSIGNED NOT NULL,
    monthly_income   DECIMAL(12, 2) NOT NULL,
    hire_date        DATE           NOT NULL,
    years_at_company TINYINT UNSIGNED NOT NULL DEFAULT 0,
    attrition        CHAR(1)        NOT NULL DEFAULT 'N',
    overtime         CHAR(1)        NOT NULL DEFAULT 'N',
    department_id    INT            NOT NULL,
    manager_id       INT            NULL,
    created_at       TIMESTAMP      NOT NULL DEFAULT CURRENT_TIMESTAMP,
    updated_at       TIMESTAMP      NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
    PRIMARY KEY (employee_id),
    KEY idx_employees_department (department_id),
    KEY idx_employees_manager (manager_id),
    KEY idx_employees_attrition (attrition),
    CONSTRAINT fk_employees_department
        FOREIGN KEY (department_id) REFERENCES Departments (department_id)
        ON UPDATE CASCADE
        ON DELETE RESTRICT,
    CONSTRAINT fk_employees_manager
        FOREIGN KEY (manager_id) REFERENCES Employees (employee_id)
        ON UPDATE CASCADE
        ON DELETE SET NULL,
    CONSTRAINT chk_employees_age CHECK (age BETWEEN 18 AND 100),
    CONSTRAINT chk_employees_education CHECK (education BETWEEN 1 AND 5),
    CONSTRAINT chk_employees_job_level CHECK (job_level BETWEEN 1 AND 5),
    CONSTRAINT chk_employees_income CHECK (monthly_income > 0),
    CONSTRAINT chk_employees_attrition CHECK (attrition IN ('Y', 'N')),
    CONSTRAINT chk_employees_overtime CHECK (overtime IN ('Y', 'N'))
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- -----------------------------------------------------------------------------
-- 3. Employee_History (Append-only SCD Type 2 source log)
-- Stores historical snapshots whenever an employee changes department, role,
-- job level, or salary without overwriting prior records.
-- -----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS Employee_History (
    history_id     BIGINT         NOT NULL AUTO_INCREMENT,
    employee_id    INT            NOT NULL,
    department_id  INT            NOT NULL,
    job_role       VARCHAR(100)   NOT NULL,
    job_level      TINYINT UNSIGNED NOT NULL,
    monthly_income DECIMAL(12, 2) NOT NULL,
    effective_date DATE           NOT NULL,
    created_at     TIMESTAMP      NOT NULL DEFAULT CURRENT_TIMESTAMP,
    PRIMARY KEY (history_id),
    KEY idx_emp_history_emp_date (employee_id, effective_date, history_id),
    KEY idx_emp_history_department (department_id),
    CONSTRAINT fk_emp_history_employee
        FOREIGN KEY (employee_id) REFERENCES Employees (employee_id)
        ON UPDATE CASCADE
        ON DELETE CASCADE,
    CONSTRAINT fk_emp_history_department
        FOREIGN KEY (department_id) REFERENCES Departments (department_id)
        ON UPDATE CASCADE
        ON DELETE RESTRICT,
    CONSTRAINT chk_emp_history_job_level CHECK (job_level BETWEEN 1 AND 5),
    CONSTRAINT chk_emp_history_income CHECK (monthly_income > 0)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- -----------------------------------------------------------------------------
-- 4. Projects
-- -----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS Projects (
    project_id    INT            NOT NULL AUTO_INCREMENT,
    project_name  VARCHAR(150)   NOT NULL,
    department_id INT            NOT NULL,
    start_date    DATE           NOT NULL,
    end_date      DATE           NULL,
    status        VARCHAR(30)    NOT NULL DEFAULT 'Active',
    budget        DECIMAL(14, 2) NOT NULL,
    PRIMARY KEY (project_id),
    KEY idx_projects_department (department_id),
    KEY idx_projects_status (status),
    CONSTRAINT fk_projects_department
        FOREIGN KEY (department_id) REFERENCES Departments (department_id)
        ON UPDATE CASCADE
        ON DELETE RESTRICT,
    CONSTRAINT chk_projects_status CHECK (status IN ('Planned', 'Active', 'On Hold', 'Completed', 'Cancelled')),
    CONSTRAINT chk_projects_budget CHECK (budget >= 0),
    CONSTRAINT chk_projects_dates CHECK (end_date IS NULL OR end_date >= start_date)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- -----------------------------------------------------------------------------
-- 5. Assignments (Many-to-many bridge between Employees and Projects)
-- An employee may hold multiple assignments; a project may have many employees.
-- -----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS Assignments (
    assignment_id  BIGINT        NOT NULL AUTO_INCREMENT,
    employee_id    INT           NOT NULL,
    project_id     INT           NOT NULL,
    role_on_project VARCHAR(100) NOT NULL,
    allocation_pct DECIMAL(5, 2) NOT NULL,
    assigned_date  DATE          NOT NULL,
    end_date       DATE          NULL,
    PRIMARY KEY (assignment_id),
    KEY idx_assignments_employee (employee_id),
    KEY idx_assignments_project (project_id),
    CONSTRAINT fk_assignments_employee
        FOREIGN KEY (employee_id) REFERENCES Employees (employee_id)
        ON UPDATE CASCADE
        ON DELETE CASCADE,
    CONSTRAINT fk_assignments_project
        FOREIGN KEY (project_id) REFERENCES Projects (project_id)
        ON UPDATE CASCADE
        ON DELETE CASCADE,
    CONSTRAINT chk_assignments_alloc CHECK (allocation_pct > 0 AND allocation_pct <= 100),
    CONSTRAINT chk_assignments_dates CHECK (end_date IS NULL OR end_date >= assigned_date)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- -----------------------------------------------------------------------------
-- 6. Reviews
-- Performance reviews tied to an employee and optionally to a project.
-- -----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS Reviews (
    review_id                BIGINT           NOT NULL AUTO_INCREMENT,
    employee_id              INT              NOT NULL,
    project_id               INT              NULL,
    review_date              DATE             NOT NULL,
    performance_rating       TINYINT UNSIGNED NOT NULL,
    job_satisfaction         TINYINT UNSIGNED NOT NULL,
    work_life_balance        TINYINT UNSIGNED NOT NULL,
    environment_satisfaction TINYINT UNSIGNED NOT NULL,
    reviewer_comments        TEXT             NULL,
    PRIMARY KEY (review_id),
    KEY idx_reviews_employee (employee_id),
    KEY idx_reviews_project (project_id),
    KEY idx_reviews_date (review_date),
    CONSTRAINT fk_reviews_employee
        FOREIGN KEY (employee_id) REFERENCES Employees (employee_id)
        ON UPDATE CASCADE
        ON DELETE CASCADE,
    CONSTRAINT fk_reviews_project
        FOREIGN KEY (project_id) REFERENCES Projects (project_id)
        ON UPDATE CASCADE
        ON DELETE SET NULL,
    CONSTRAINT chk_reviews_perf CHECK (performance_rating BETWEEN 1 AND 5),
    CONSTRAINT chk_reviews_job_sat CHECK (job_satisfaction BETWEEN 1 AND 4),
    CONSTRAINT chk_reviews_wlb CHECK (work_life_balance BETWEEN 1 AND 4),
    CONSTRAINT chk_reviews_env_sat CHECK (environment_satisfaction BETWEEN 1 AND 4)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;
