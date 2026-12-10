-- =============================================================================
-- 01_ddl_staging.sql
-- Purpose : Create the raw staging schema (employee_staging) and staging tables
--           to hold ingested IBM HR Analytics source data and synthesized SCD2
--           employee history before OLTP normalization.
-- Target  : MySQL 8.0 (InnoDB, utf8mb4)
-- =============================================================================

CREATE DATABASE IF NOT EXISTS employee_staging
    CHARACTER SET utf8mb4
    COLLATE utf8mb4_unicode_ci;

USE employee_staging;

-- -----------------------------------------------------------------------------
-- Table: stg_ibm_employees
-- Holds all 35 original IBM HR Analytics columns in raw form without
-- transformations, plus synthetic Faker-generated FirstName and LastName
-- attributes (not part of the original IBM dataset) for downstream OLTP
-- Employees and Dim_Employee population, along with a surrogate staging row ID
-- and ingestion timestamp.
-- UNIQUE(EmployeeNumber) prevents duplicate employee loads while supporting
-- idempotent reloads (via TRUNCATE or INSERT ... ON DUPLICATE KEY UPDATE).
-- -----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS stg_ibm_employees (
    stg_id                     BIGINT       NOT NULL AUTO_INCREMENT,
    Age                        INT          NOT NULL,
    Attrition                  VARCHAR(10)  NOT NULL,
    BusinessTravel             VARCHAR(50)  NOT NULL,
    DailyRate                  INT          NOT NULL,
    Department                 VARCHAR(100) NOT NULL,
    DistanceFromHome           INT          NOT NULL,
    Education                  INT          NOT NULL,
    EducationField             VARCHAR(100) NOT NULL,
    EmployeeCount              INT          NOT NULL,
    EmployeeNumber             INT          NOT NULL,
    EnvironmentSatisfaction    INT          NOT NULL,
    Gender                     VARCHAR(20)  NOT NULL,
    HourlyRate                 INT          NOT NULL,
    JobInvolvement             INT          NOT NULL,
    JobLevel                   INT          NOT NULL,
    JobRole                    VARCHAR(100) NOT NULL,
    JobSatisfaction            INT          NOT NULL,
    MaritalStatus              VARCHAR(20)  NOT NULL,
    MonthlyIncome              INT          NOT NULL,
    MonthlyRate                INT          NOT NULL,
    NumCompaniesWorked         INT          NOT NULL,
    Over18                     CHAR(1)      NOT NULL,
    OverTime                   VARCHAR(10)  NOT NULL,
    PercentSalaryHike          INT          NOT NULL,
    PerformanceRating          INT          NOT NULL,
    RelationshipSatisfaction   INT          NOT NULL,
    StandardHours              INT          NOT NULL,
    StockOptionLevel           INT          NOT NULL,
    TotalWorkingYears          INT          NOT NULL,
    TrainingTimesLastYear      INT          NOT NULL,
    WorkLifeBalance            INT          NOT NULL,
    YearsAtCompany             INT          NOT NULL,
    YearsInCurrentRole         INT          NOT NULL,
    YearsSinceLastPromotion    INT          NOT NULL,
    YearsWithCurrManager       INT          NOT NULL,
    -- Synthetic Faker-generated name attributes (not in original IBM dataset)
    FirstName                  VARCHAR(80)  NOT NULL,
    LastName                   VARCHAR(80)  NOT NULL,
    loaded_at                  TIMESTAMP    NOT NULL DEFAULT CURRENT_TIMESTAMP,
    PRIMARY KEY (stg_id),
    UNIQUE KEY uq_stg_ibm_employee_number (EmployeeNumber),
    KEY idx_stg_ibm_department (Department)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- -----------------------------------------------------------------------------
-- Table: stg_employee_history
-- Holds generated historical employee attribute changes (department transfers,
-- promotions, salary bumps) for downstream OLTP Employee_History & SCD2 ETL.
-- -----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS stg_employee_history (
    history_id     BIGINT         NOT NULL AUTO_INCREMENT,
    employee_id    INT            NOT NULL,
    department     VARCHAR(100)   NOT NULL,
    job_role       VARCHAR(100)   NOT NULL,
    job_level      TINYINT        NOT NULL,
    monthly_income DECIMAL(12, 2) NOT NULL,
    effective_date DATE           NOT NULL,
    created_at     TIMESTAMP      NOT NULL DEFAULT CURRENT_TIMESTAMP,
    PRIMARY KEY (history_id),
    KEY idx_stg_hist_employee_date (employee_id, effective_date),
    CONSTRAINT chk_stg_hist_job_level CHECK (job_level BETWEEN 1 AND 5),
    CONSTRAINT chk_stg_hist_income CHECK (monthly_income > 0)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;
