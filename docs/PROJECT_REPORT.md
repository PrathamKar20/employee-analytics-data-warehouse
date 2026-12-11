# Enterprise Employee Analytics & Data Warehouse System — Technical Project Report

**Document Type:** Formal Technical & Academic Project Report (Google Docs Ready)  
**Target Environment:** Python 3.10.10 · MySQL Server 8.0.46 (Local) · Streamlit 1.65.0  
**Repository Branch:** `feature/oltp-etl`  
**Date:** December 10, 2026

---

## Title Page & Abstract

**Project Title:** Enterprise Employee Analytics & Data Warehouse System  
**Core Stack:** Python 3.10, MySQL 8.0 (InnoDB), pandas, NumPy, Faker, mysql-connector-python, Streamlit, Plotly, pytest

### Abstract
Enterprise workforce reporting fails when analytical queries run against mutable operational tables that overwrite employee roles, departments, and salaries upon every transfer or promotion. This project implements a complete three-tier data platform—comprising **`employee_staging`**, **`employee_oltp`**, and **`employee_dwh`**—backed by deterministic 100,000-row data synthesis from the 1,470-record IBM HR Analytics dataset, set-based MySQL 8.0 stored procedures for Slowly Changing Dimension Type 2 (SCD2) maintenance, a strict Object-Oriented Python Data Access Layer (DAL), and a five-page Streamlit web application with Plotly visualizations. Verification across **83 automated pytest tests** confirms end-to-end integrity across unit logic, SQL procedures, Star Schema reconciliation (`100,000` employees, `100,000` reviews, `146,754` SCD2 dimension rows), `[DEMO]` mock mode, and live local MySQL UI workflows.

---

## 1. Introduction

Modern Human Resources systems serve two fundamentally distinct workloads:
1. **Online Transaction Processing (OLTP):** High-integrity day-to-day onboarding, profile maintenance, project staffing, and performance review entry.
2. **Online Analytical Processing (OLAP):** Point-in-time historical reporting across department trends, workforce satisfaction, top performers, and project workload coverage.

When an employee moves from *Research & Development* to *Sales*, an OLTP table updates that employee's current `department_id` in place. Without historical versioning, past performance reviews become misattributed to the employee's new department. This system bridges that gap by logging career mutations in an append-only `Employee_History` log and maintaining an SCD Type 2 `Dim_Employee` dimension in a Star Schema warehouse.

---

## 2. Problem Definition

The original IBM HR Analytics dataset provides only a static **1,470-row** snapshot with **35 columns**—containing no employee names, no project assignments, no dated historical career transitions, and no multi-year review timeline. Furthermore, running unpaginated analytical queries or window functions across 100,000+ rows without caching or database-side pagination risks UI slowdowns and excessive memory usage.

The engineering problem therefore required:
- Scaling 1,470 source rows cleanly to **100,000+ employees** without distorting statistical realism or altering original IBM attributes.
- Enforcing strict referential integrity and business constraints across OLTP workflows.
- Reconstructing and incrementally maintaining **SCD Type 2** employee histories inside MySQL 8.0 without slow row-by-row cursors.
- Separating database connection lifecycle management (`Singleton`), domain validation (`Entities`), CRUD/analytics (`Managers`), and presentation (`Streamlit`) with full in-memory `[DEMO]` fallback capability.

---

## 3. Objectives and Scope

### Core Objectives
1. **3-Schema MySQL Architecture:** Separate raw ingestion (`employee_staging`), operational 3NF tables (`employee_oltp`), and dimensional Star Schema (`employee_dwh`).
2. **Preserved Source Provenance:** Retain all 1,470 original IBM records verbatim across 35 columns while generating 98,530 synthetic employees and 46,754 SCD2 history records.
3. **Automated Stored-Procedure ETL:** Implement idempotent MySQL 8.0 stored procedures using CTEs and window functions (`ROW_NUMBER()`, `LEAD()`, `DENSE_RANK()`, `LAG()`).
4. **OOP Python Backend:** Provide thread-safe `DatabaseConnection` Singleton, `BaseManager` delegation, `Employee`/`Project`/`Review` validation entities, `AnalyticsManager`, and `get_managers()` factory switching cleanly between live MySQL and `[DEMO]` mock mode.
5. **Multipage Streamlit UI:** Deliver operational forms, paginated directories, SCD2 timeline inspection, and Plotly executive charts.

### Current Scope Boundaries
- Supports **local MySQL 8.0.46** and **in-memory `[DEMO]` mock mode (`USE_MOCK=1`)**.
- **Cloud deployment (Cloud MySQL provisioning and Streamlit Community Cloud hosting) is not yet performed** and remains future deployment work.

---

## 4. Functional and Non-Functional Requirements

### Functional Requirements
- **F1:** Onboard employees, edit attributes (with read-only ID), and perform dedicated department/career transfers that append to `Employee_History` and trigger `sp_scd2_dim_employee_single`.
- **F2:** Create and update projects, enforce project staffing rules (existence, `hire_date`, project start/end window, active/non-closed status, no same-employee+project interval overlap), and warn (non-blocking) when active allocation exceeds `100%`.
- **F3:** Submit and update performance reviews bounded by `hire_date` and `Dim_Date` coverage (`2015-01-01` to `2035-12-31`), supporting optional `"No Project"` (`NULL` → `project_key = -1`).
- **F4:** Expose six analytical views (`vw_kpi_summary`, `vw_yoy_performance_trend`, `vw_top_performers_by_department`, `vw_attrition_risk_by_department`, `vw_project_bottlenecks`, `vw_employee_scd_history`).

### Non-Functional Requirements
- **NF1 (Security):** Never expose `DB_PASSWORD` or `.env` / `st.secrets` values in UI errors, logs, or version control; mask driver errors via `sanitize_error_message()`. All SQL queries use `%s` parameterization.
- **NF2 (Performance & Scalability):** Paginate 100K-row directories (`LIMIT`/`OFFSET`), cache dashboard views with `@st.cache_data(ttl=300)`, and paginate `DENSE_RANK()` top performers at the MySQL layer (`top_performers_summary` + `LIMIT`/`OFFSET`).
- **NF3 (Idempotency):** Pipeline scripts (`04`–`09`) and ETL procedures can be rerun safely without duplicating dimensions, overwriting surrogate keys, or corrupting facts.

---

## 5. System Architecture

```mermaid
flowchart TB
    subgraph Source["1. Ingestion & Synthesis"]
        IBM["WA_Fn-UseC_-HR-Employee-Attrition.csv<br/>(1,470 rows, 35 cols)"] --> SYN["synthesizer/synthesize.py"]
        SYN --> CSV["employees_synthesized.csv (100,000)<br/>employee_history_synthesized.csv (46,754)"]
        CSV --> STG_LOAD["synthesizer/load_staging.py"]
    end

    subgraph MySQL["2. MySQL Server 8.0.46 (Local)"]
        STG_LOAD --> STG[("employee_staging<br/>stg_ibm_employees (100,000)<br/>stg_employee_history (46,754)")]
        STG -->|"04_load_oltp_from_staging.sql"| OLTP[("employee_oltp (3NF)<br/>Departments (3), Employees (100,000),<br/>Employee_History (46,754), Projects (18),<br/>Assignments (90,130), Reviews (100,000)")]
        SEED["04b_seed_oltp_operational_data.sql"] --> OLTP
        OLTP -->|"sp_run_full_etl()"| DWH[("employee_dwh (Star Schema)<br/>Dim_Department (3), Dim_Project (19),<br/>Dim_Date (7,670), Dim_Employee (146,754),<br/>Fact_PerformanceReviews (100,000)")]
        DWH --> VIEWS["Analytical Views<br/>(08_analytics_queries.sql)"]
    end

    subgraph Backend["3. Python OOP Layer (src/)"]
        CFG["config.py (load_config)"] --> DB["db_manager.py<br/>DatabaseConnection Singleton"]
        DB --> MGR["EmployeeManager, ProjectManager,<br/>ReviewManager, AnalyticsManager"]
        MOCK["_DemoStore + Mock*Managers<br/>(USE_MOCK=1)"]
        FAC["factory.py (get_managers)"] --> MGR
        FAC --> MOCK
    end

    subgraph Frontend["4. Streamlit App (app/)"]
        SHELL["streamlit_app.py + shell.py<br/>(AppShellState + @st.cache_data)"] --> PAGES["Pages 0–4:<br/>Home, Employees, Projects,<br/>Reviews, Analytics (Plotly)"]
    end

    OLTP <--> MGR
    VIEWS --> MGR
    FAC --> SHELL
```

---

## 6. Database Design and Schema Descriptions

### 6.1 Staging Schema (`employee_staging`, `sql/01_ddl_staging.sql`)
- **`stg_ibm_employees` (`100,000` rows):** Stores all 35 original IBM columns with raw types (`Age`, `Attrition`, `Department`, `EmployeeNumber` `UNIQUE`, `MonthlyIncome`, `PerformanceRating`, etc.), plus Faker-generated `FirstName` and `LastName` (`VARCHAR(80) NOT NULL`), surrogate `stg_id`, and `loaded_at`.
- **`stg_employee_history` (`46,754` rows):** Stores generated career transitions (`history_id`, `employee_id`, `department`, `job_role`, `job_level` `1–5`, `monthly_income > 0`, `effective_date`).

### 6.2 OLTP Schema (`employee_oltp`, `sql/02_ddl_oltp.sql`)
- **`Departments` (`3` rows):** Normalized department lookup (`Human Resources`, `Research & Development`, `Sales`).
- **`Employees` (`100,000` rows):** Operational employee master table preserving IBM `EmployeeNumber` as `employee_id`, derived `hire_date`, `department_id` FK (`ON DELETE RESTRICT`), and nullable self-referencing `manager_id` FK (`ON DELETE SET NULL`). **Note:** Because the IBM source lacks supervisor reporting IDs, `manager_id` is initialized to `NULL` rather than fabricating hierarchy links.
- **`Employee_History` (`46,754` rows):** Append-only SCD2 source log recording prior `(employee_id, department_id, job_role, job_level, monthly_income, effective_date)` before `Employees` updates.
- **`Projects` (`18` seeded rows):** Department project portfolio with `status` check (`Planned`, `Active`, `On Hold`, `Completed`, `Cancelled`), `budget >= 0`, and `end_date >= start_date`.
- **`Assignments` (`90,130` seeded rows):** Many-to-many employee-project bridge with `allocation_pct` in `(0, 100]` and valid date range checks.
- **`Reviews` (`100,000` seeded rows):** Operational evaluations with rating constraints (`performance_rating` `1–5`; `job_satisfaction`, `work_life_balance`, `environment_satisfaction` `1–4`) and nullable `project_id` FK (`ON DELETE SET NULL`).

### 6.3 OLAP Star Schema (`employee_dwh`, `sql/03_ddl_olap.sql`)
- **`Dim_Department` (`3` rows):** Surrogate `department_key`, business `department_id` UK, `department_name`.
- **`Dim_Employee` (`146,754` rows):** Surrogate `employee_key`, **non-unique** business `employee_id`, `full_name`, `job_role`, `job_level`, `monthly_income`, `department_id`, `department_name`, nullable `attrition` and `overtime`, `start_date`, `end_date` (`9999-12-31` if current), `is_current` (`1`/`0`).
- **`Dim_Project` (`19` rows):** `18` operational projects plus reserved surrogate member `project_key = -1` (`project_id = -1`, `'No Project'`).
- **`Dim_Date` (`7,670` rows):** Continuous integer calendar `YYYYMMDD` from `2015-01-01` through `2035-12-31` (`sql/09_dim_date_seed.sql`).
- **`Fact_PerformanceReviews` (`100,000` rows):** Grain = **one row per `review_id`** (`UNIQUE KEY uq_fact_review_id`), holding surrogate FKs (`employee_key`, `department_key`, `project_key`, `date_key`), 4 review measures, and `attrition_flag`.

---

## 7. ER Model and Star Schema Explanations

Diagram files committed in repository:
- OLTP ER Diagram: [`docs/diagrams/er_oltp.drawio`](diagrams/er_oltp.drawio) and [`docs/diagrams/er_oltp.mmd`](diagrams/er_oltp.mmd)
- OLAP Star Schema Diagram: [`docs/diagrams/star_olap.drawio`](diagrams/star_olap.drawio) and [`docs/diagrams/star_olap.mmd`](diagrams/star_olap.mmd)

### OLTP Entity-Relationship Diagram (Mermaid)
```mermaid
erDiagram
    Departments ||--o{ Employees : "contains"
    Employees o|--o{ Employees : "manages (nullable)"
    Employees ||--o{ Employee_History : "logs changes"
    Departments ||--o{ Employee_History : "historical dept"
    Departments ||--o{ Projects : "owns"
    Employees ||--o{ Assignments : "assigned to"
    Projects ||--o{ Assignments : "staffed by"
    Employees ||--o{ Reviews : "receives"
    Projects o|--o{ Reviews : "optional project"
```

### OLAP Star Schema Diagram (Mermaid)
```mermaid
erDiagram
    Dim_Employee ||--o{ Fact_PerformanceReviews : "employee_key (SCD2)"
    Dim_Department ||--o{ Fact_PerformanceReviews : "department_key (at review_date)"
    Dim_Project ||--o{ Fact_PerformanceReviews : "project_key (-1 = No Project)"
    Dim_Date ||--o{ Fact_PerformanceReviews : "date_key (YYYYMMDD)"
```

---

## 8. Data Source and Synthesis Methodology

- **Source Attribution:** IBM HR Analytics Employee Attrition & Performance dataset (`data/raw/WA_Fn-UseC_-HR-Employee-Attrition.csv`, `227,977` bytes, `1,470` rows × `35` columns, `0` missing/duplicate records — see [`data/raw/SOURCE.md`](../data/raw/SOURCE.md)).
- **Employee Synthesis (`synthesizer/synthesize.py`, `--seed 42`):**
  - Retains all `1,470` IBM records verbatim for the 35 original fields.
  - Synthesizes `98,530` additional records (`target_count = 100,000`) conditioned on empirical IBM distributions and invariants (`Age >= 18 + YearsAtCompany`, `TotalWorkingYears >= YearsAtCompany`, realistic salary bands by `JobLevel`).
  - Generates deterministic US English `FirstName` and `LastName` aligned with `Gender` via `Faker`.
- **History Synthesis:** Generates `46,754` historical records for `25%` (`25,000`) of employees, building `1`–`3` chronologically ordered pre-snapshot (`< 2025-12-31`) promotions/transfers/salary revisions with unique effective dates per employee.
- **Staging Ingestion (`synthesizer/load_staging.py`):** Pre-validates CSV integrity against the raw dataset before executing parameterized `executemany()` batches (`5,000` rows/batch) with per-batch rollback safety and explicit `--truncate` guard.

---

## 9. Staging-to-OLTP Transformation

1. **`sql/04_load_oltp_from_staging.sql`:**
   - Inserts distinct department names across employees and history into `Departments` (`3` rows).
   - Inserts `100,000` `Employees` deriving `hire_date = LEAST(DATE_SUB('2025-12-31', INTERVAL YearsAtCompany YEAR), COALESCE(MIN(effective_date), '2025-12-31'))` so hire dates never succeed earliest history.
   - Loads `46,754` `Employee_History` rows mapped to resolved `department_id`s.
2. **`sql/04b_seed_oltp_operational_data.sql`:**
   - Seeds `18` department `Projects` (`16` staffed, `2` intentionally unstaffed: `Planned` #17 and `Cancelled` #18), `90,130` `Assignments` (`~75%` of employees staffed within `hire_date` and project date bounds), and `100,000` `Reviews` carrying verbatim IBM `PerformanceRating`, `JobSatisfaction`, `WorkLifeBalance`, and `EnvironmentSatisfaction` measures paired with synthetic `review_date`s (`25,029` reviews intentionally linked to `NULL` project for `"No Project"` coverage).

---

## 10. SCD Type 2 Implementation

Implemented in `sql/06_sp_scd2_employee.sql` via `sp_scd2_dim_employee_single(p_employee_id)` and set-based `sp_scd2_dim_employee()`:
- **Tracked Attributes:** `full_name`, `job_role`, `job_level`, `monthly_income`, `department_id`, `department_name`, `attrition`, `overtime`.
- **Initial Reconstruction (`100,000` employees + `46,754` history rows → `146,754` `Dim_Employee` rows):**
  - Uses CTEs (`dedup_history` with `ROW_NUMBER()` same-day tie-breaking + `ranked_history` with `LEAD(effective_date)`).
  - **Hire-Date Coverage Assumption:** For employees with prior `Employee_History` rows (`hire_date < MIN(effective_date)`), the earliest historical version begins at `hire_date` using the earliest historical row's attributes to guarantee continuous SCD2 date coverage for early reviews.
  - Historical versions (`is_current = 0`) explicitly set `attrition = NULL` and `overtime = NULL` because `Employee_History` does not record those fields; active versions (`is_current = 1`, `end_date = '9999-12-31'`) read them from `Employees`.
- **Incremental Updates:** Expires changed active rows (`end_date = new_effective_date - 1 day`, `is_current = 0`) and inserts the new active version (`9999-12-31`). Same-day updates replace the active row in place (`Step 2b`) to avoid zero/negative ranges.

---

## 11. Fact-Table Loading and ETL Orchestration

Implemented in `sql/07_sp_facts_and_orchestrator.sql`:
- **`sp_load_fact_reviews()`:**
  - Pre-insert integrity guards raise `SIGNAL SQLSTATE '45000'` if any OLTP review lacks a matching `Employees` row, `Dim_Date` row, `Dim_Project` row, `Dim_Department` row, or exactly one SCD2 `Dim_Employee` version (`r.review_date BETWEEN de.start_date AND de.end_date`).
  - Resolves `department_key` from the **matched historical `Dim_Employee` version**, preserving point-in-time department attribution.
  - Maps `NULL` `project_id` to `project_key = -1` (`'No Project'`).
  - Sets `attrition_flag = CASE WHEN e.attrition = 'Y' THEN 1 ELSE 0 END` (representing observed dataset snapshot attrition, **not** historical status at `review_date`).
  - Synchronizes both new (`WHERE NOT EXISTS`) and corrected source reviews (NULL-safe `<=>` `UPDATE`) without duplicating `review_id` or altering `fact_id`.
- **`sp_run_full_etl()`:** Executes `sp_load_dim_department()` → `sp_load_dim_project()` → `sp_scd2_dim_employee()` → `sp_load_fact_reviews()` in strict dependency order (step-atomic recovery on rerun).

---

## 12. Stored Procedures and Analytical SQL Techniques

`sql/08_analytics_queries.sql` defines seven views (6 analytical families + `vw_kpi_by_department`) demonstrating:
- **CTEs (`WITH`):** Multi-stage aggregation preventing fan-out / double-counting across SCD2 rows (`WHERE is_current = 1` for headcount vs. fact joins for historical reviews).
- **`DENSE_RANK()` & `ROW_NUMBER()`:** Used in `vw_top_performers_by_department` to preserve rating ties per department (`97,637` rows fall within `rank_in_dept <= 3` due to ties: Rank 1 = `1,618`, Rank 2 = `14,605`, Rank 3 = `81,414`).
- **`LAG()`:** Used in `vw_yoy_performance_trend` for previous-year ratings and YoY deltas partitioned by `department_name`.
- **Safe Ratios:** Guarded via `NULLIF(..., 0)` across attrition rates and review coverage metrics.

---

## 13. Python OOP Design and Class Responsibilities

- `src/config.py`: `DatabaseConfig` immutable dataclass (`repr=False` on `password`) and `load_config()` supporting `.env` and Streamlit `st.secrets`.
- `src/db_manager.py`: Thread-safe `DatabaseConnection` Singleton with connection caching per logical schema (`staging`, `oltp`, `dwh`), stale ping/reconnect, context-managed `transaction()`, and `DatabaseError`.
- `src/entities/`: `Employee`, `Project`, `Review` dataclasses plus `_helpers.py` (`validate_assignment_inputs`, `validate_assignment_rules`, `validate_review_dates`).
- `src/managers/`:
  - `BaseManager`: Delegates DB operations to `self.db` (Singleton), normalizing `Decimal` to `float` in `fetch_df()`.
  - `EmployeeManager`: CRUD, ID/name search pagination, `list_departments()`, `update_employee_department(..., return_details=True)` returning `DepartmentChangeResult` (and `SCD2SyncError` on partial sync), and `get_employee_scd_history()`.
  - `ProjectManager`: Project CRUD, search pagination, `assign_employee()` using `SELECT ... FOR UPDATE` + overlap checks (`OPEN_END_DATE = 9999-12-31`), and `get_project_assignments()` filtered by `project_id`/`employee_id`.
  - `ReviewManager`: Submission, detail lookup, date-range paginated directory, and updates validated against `hire_date` and `Dim_Date`.
  - `AnalyticsManager`: Exposes all views cleanly, including DB-side paginated `top_performers_by_department(limit, offset, department)` and `top_performers_summary()`.
- `src/factory.py` & `src/mocks/mock_managers.py`: Central `get_managers()` factory and `_DemoStore` in-memory parity implementations (`MockEmployeeManager`, `MockProjectManager`, `MockReviewManager`, `MockAnalyticsManager`).

---

## 14. Streamlit UI Implementation

1. **`app/streamlit_app.py` & `app/shell.py`:** `st.navigation` across 5 pages, session-cached `AppShellState` with monotonic `generation` counter, secret redaction (`***`), and clear mode badges (`Real MySQL Mode` vs. `[DEMO] Mock Mode`).
2. **`0_Home_Overview.py`:** Purpose, OLTP vs. OLAP architecture summary, and live connection/schema diagnostics.
3. **`1_Employee_Management.py`:** Paginated search directory, onboarding form, attribute editor (read-only ID/Dept), and dedicated department transfer + separate OLTP/DWH status banners + SCD2 timeline.
4. **`2_Project_Management.py`:** Filterable project directory, create/update forms, employee assignment showing pre-submit existing allocations and non-blocking `>100%` allocation warnings, and assignment directory.
5. **`3_Performance_Reviews.py`:** Paginated review directory (`employee_id`, `project_id`, `review_date` range), submission form (`"No Project (NULL)"` support + employee search), and detail inspection/update view.
6. **`4_Analytics_Dashboard.py`:** `@st.cache_data(ttl=300)` loaders (`_analytics_mgr` excluded from hashing) + **Refresh Analytics Data** button, 6 KPI cards, Plotly YoY line chart, DB-side paginated `DENSE_RANK` top performers, Plotly attrition bar chart with descriptive disclaimer, Plotly project bottlenecks bar chart, and single-employee SCD2 explorer.

---

## 15. Testing Methodology and Verified Results

The repository includes **15 test modules totaling 83 automated tests** executed with `pytest -v`:

| Category | Test Files | Verified Coverage |
|---|---|---|
| **Synthesizer & Loader** | `test_synthesizer.py` | 1,470 verbatim IBM preservation, 100K uniqueness, seed reproducibility, history chronology, name checks |
| **SQL ETL & Views** | `test_oltp_seed_sql.py`, `test_dimensions_sql.py`, `test_scd2_sql.py`, `test_fact_sql.py`, `test_analytics_sql.py` | Idempotent reruns, `-1` No Project protection, SCD2 invariants, `review_id` updates preserving `fact_id`, view reconciliation |
| **Config, DB & Managers** | `test_config_db_entities.py`, `test_managers_and_factory.py`, `test_assignment_and_review_validation.py` | Singleton safety, secret masking, entity checks, interval overlaps, `Dim_Date` bounds, mock parity |
| **Streamlit UI & E2E QA** | `test_streamlit_shell.py`, `test_employee_management_ui.py`, `test_project_management_ui.py`, `test_performance_reviews_ui.py`, `test_analytics_dashboard_ui.py`, `test_e2e_integration.py` | `AppTest` mock & isolated live MySQL CRUD, OLTP-commit/DWH-fail reporting, `>100%` warnings, DB-side pagination, `@st.cache_data` refresh, full 5-page E2E lifecycles |

**Latest Full Run (`pytest -v`):** **`83 passed, 7 warnings in 305.48s (0:05:05)`** (0 failures, 0 skipped).  
**Headless Server Verification (`streamlit run app/streamlit_app.py`):** `/_stcore/health` returned `200 ok`; HTTP routes `/`, `/Employee_Management`, `/Project_Management`, `/Performance_Reviews`, and `/Analytics_Dashboard` each returned HTTP `200`.

---

## 16. Performance Observations

- **100K Directory Queries:** All OLTP UI directories (`list_employees`, `list_projects`, `list_reviews`, `get_project_assignments`) use parameterized `LIMIT`/`OFFSET` and indexed filters (`PRIMARY KEY`, `idx_reviews_date`, `idx_assignments_employee`), keeping page sizes bounded to `25–100` rows.
- **`DENSE_RANK` Tie Cardinality Audit:** On the 100,000-review dataset, `vw_top_performers_by_department` returns **`97,637` rows** for `rank_in_dept <= 3` (`17.32 s` full transfer). Moving to DB-side `LIMIT`/`OFFSET` (`7.12 s` for 25 rows) plus `top_performers_summary()` (`8.36 s` for 3 count rows) paired with `@st.cache_data(ttl=300)` cuts wire transfer and cache size by **`>99.9%`** (`25` rows vs. `97,637` rows) without changing `vw_top_performers_by_department` or losing tie semantics.

---

## 17. Limitations and Assumptions

1. **Observed Attrition vs. Prediction:** `attrition_flag` and `vw_attrition_risk_by_department` report observed snapshot attrition outcomes (`Employees.attrition`), **not** a predictive model or point-in-time attrition history (using it to predict past reviews would introduce target leakage).
2. **Immediate SCD2 Sync vs. Batch Project/Fact ETL:** Employee UI actions trigger `sp_scd2_dim_employee_single` immediately, whereas new OLTP `Projects` and `Reviews` require running `sp_load_dim_project()` / `sp_load_fact_reviews()` (or `sp_run_full_etl()`) to appear in DWH analytics views.
3. **Unavailable Historical & Hierarchy Attributes:** IBM data lacks supervisor IDs (`manager_id` is `NULL`), historical attrition/overtime (`NULL` for `Dim_Employee.is_current = 0`), and historical names (mapped from current `Employees`). Early historical timelines use `hire_date` as a documented reconstruction start date.
4. **Local Deployment State:** Currently verified on local MySQL 8.0.46 and mock mode (`USE_MOCK=1`); Cloud MySQL and Streamlit Cloud deployment remain pending.

---

## 18. Conclusion

The Enterprise Employee Analytics & Data Warehouse System demonstrates a production-structured separation between raw staging, 3NF OLTP operations, and SCD Type 2 Star Schema analytics. Every layer—from deterministic 100K+ synthesis and stored-procedure ETL to OOP Python managers and the 5-page Streamlit/Plotly UI—is verified end-to-end by **83 passing automated tests**.

---

## 19. Future Enhancements

- Provision managed **Cloud MySQL 8.0** (with TLS `DB_SSL_CA`) and deploy the Streamlit frontend to **Streamlit Community Cloud** using `.streamlit/secrets.toml`.
- Add a scheduled/triggered incremental ETL job (`sp_run_full_etl()`) or admin trigger for propagating newly entered OLTP reviews and projects into `employee_dwh`.
- Materialize or pre-aggregate `vw_top_performers_by_department` into a summary table if sub-second uncached top-performer queries are required under WAN latency.

---

## 20. References

1. IBM HR Analytics Employee Attrition & Performance Dataset (`WA_Fn-UseC_-HR-Employee-Attrition.csv`, `data/raw/SOURCE.md`).
2. MySQL 8.0 Reference Manual — Window Functions, CTEs, Stored Programs, and InnoDB Transactions.
3. Kimball, R., & Ross, M. *The Data Warehouse Toolkit* (Slowly Changing Dimensions Type 2 & Unknown Dimension Members).
4. Streamlit Documentation (`st.navigation`, `st.cache_data`, `streamlit.testing.v1.AppTest`) and Plotly Python Express API.
