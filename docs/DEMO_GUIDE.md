# Demonstration & Evaluation Guide

A concise walkthrough for presenting the **Enterprise Employee Analytics & Data Warehouse System** in both **Live MySQL Mode** (`100,000` workforce records) and **`[DEMO]` Mock Mode** (`USE_MOCK=1`).

> **Security Note:** Never display `.env`, `.streamlit/secrets.toml`, or database passwords during screen-sharing.

---

## 1. Starting the Application

Activate the virtual environment from the project root:
```powershell
.\.venv\Scripts\Activate.ps1
```

### Option A — Real MySQL Mode (100K+ Local Data Warehouse)
Ensure MySQL Server `8.0` is running and `.env` has `USE_MOCK=0` and valid database settings:
```powershell
streamlit run app/streamlit_app.py
```

### Option B — `[DEMO]` Mock Mode (Zero Database Dependency)
```powershell
$env:USE_MOCK="1"
streamlit run app/streamlit_app.py
```
- The sidebar shows an amber **`[DEMO] Mock Mode`** badge and a **Reset Demo Session** button.
- Every page displays a banner confirming that changes remain in memory only and are **not persisted to MySQL**.

---

## 2. Suggested 8–10 Minute Evaluation Walkthrough

| Time | Section | Key Points to Show |
|---|---|---|
| **0:00 – 1:00** | **Home / Overview** | Explain the 3-schema separation (`employee_staging`, `employee_oltp`, `employee_dwh`) and show active connection status without credentials. |
| **1:00 – 3:00** | **Employee Management & SCD2** | Search `35` in **Directory & Search**; onboard a test employee (or `[DEMO]` record); switch to **Department & SCD2 History**, transfer department, highlight separate OLTP vs. DWH status banners, and inspect the resulting SCD2 timeline. |
| **3:00 – 4:30** | **Project Management** | Filter **Project Directory** (`Active` vs. `Completed`); create a project; on **Assign Employee**, enter an employee ID (`9001` in demo mode) to show existing allocations *before* submit, raise proposed `%` past `100%` to show the non-blocking warning, and show overlap rejection on an already-assigned active project. |
| **4:30 – 5:30** | **Performance Reviews** | Paginate the **Review Directory** (25 rows/page out of 100,000 reviews); submit a review with **`No Project (NULL)`** and show `hire_date`/`Dim_Date` validation; open **Inspect & Update Review** (`Review ID` & `Employee` read-only). |
| **5:30 – 7:30** | **Analytics Dashboard (Plotly)** | Show the **KPI Overview** (`100,000` employees, `100,000` reviews, `3.15` avg rating, `16.21%` attrition, `10` active projects), filter **YoY Performance Trend** by department, demonstrate **DB-side pagination** on **Top Performers** (`97,637` tied `DENSE_RANK <= 3` rows), point out the **descriptive attrition disclaimer**, inspect **Project Bottlenecks** (unstaffed vs. high-allocation projects), and look up Employee `35` in the **SCD2 History Explorer**. |
| **7:30 – 9:30** | **MySQL Workbench (SQL Deep Dive)** | Run ETL orchestrator and inspect CTEs / window functions directly against `employee_dwh`. |

---

## 3. Step-by-Step Feature Demonstrations

### A. Employee Onboarding, Transfer & SCD Type 2
1. Navigate to **Employee Management → Onboard Employee**.
2. Enter First/Last Name, pick a department (populated dynamically from `Departments`), Job Role, Level (`1–5`), Salary, and Hire Date, then click **Onboard Employee**.
3. Open **Directory & Search** and search by the employee's name or assigned ID (`limit` stays bounded at `25–100` rows).
4. Open **Department & SCD2 History**, load the employee (or `35` in live mode / `9001` in mock mode), select a new department and `Effective Date`, and click **Apply Department Change**.
5. Point out:
   - **OLTP Status** and **DWH Synchronization Status** are reported independently.
   - Historical rows (`is_current = 0`) set `end_date = effective_date - 1 day` and keep `attrition`/`overtime` as `NULL` (never fabricated); the active row (`is_current = 1`) has `end_date = 9999-12-31`.

### B. Project Creation & Allocation Warning
1. Navigate to **Project Management → Create Project** and create a new `Active` project (leave `Include Project End Date` unchecked for open-ended projects).
2. Open **Assign Employee**, enter an employee ID (`9001` in mock mode), and observe their **Existing Assignments** table loaded *before* submission.
3. Propose an allocation that takes active total above `100%` (e.g., `50%` on top of `75%` = `125.0%`) to demonstrate the **non-blocking `Allocation Warning`**.
4. Try assigning to a `Completed` project (e.g., `903` in demo mode or `1` in live mode) or before `hire_date` to show authoritative backend rejection.

### C. Performance Review Submission & Inspection
1. Open **Performance Reviews → Submit Review**.
2. Use the optional **Search Employee by Name** expander to locate an Employee ID, then verify the live employee name, department, and `hire_date` preview.
3. Submit a review with **Project Association = `No Project (NULL)`** (maps to `Dim_Project.project_key = -1` in the warehouse).
4. Open **Inspect & Update Review** to inspect rating cards and update comments or ratings without exposing deletion.

### D. Running Full ETL & Refreshing Analytics
- **Important Distinction:** Employee onboarding and transfers sync `Dim_Employee` immediately via `sp_scd2_dim_employee_single`. Newly added OLTP `Projects` and `Reviews` propagate into `Dim_Project` and `Fact_PerformanceReviews` when batch ETL runs:
  ```sql
  CALL employee_dwh.sp_run_full_etl();
  ```
- In **Analytics Dashboard**, click **Refresh Analytics Data** (clears `@st.cache_data(ttl=300)`) to pull updated figures into all KPI cards, charts, and tables.

---

## 4. MySQL Workbench SQL Demonstration Queries

Run these verified queries in MySQL Workbench to showcase CTEs, window functions, SCD2 point-in-time joins, and stored procedures:

```sql
-- 1. Inspect stored-procedure ETL orchestration (idempotent rerun)
CALL employee_dwh.sp_run_full_etl();

-- 2. Global KPI reconciliation (100,000 employees & 100,000 reviews)
SELECT * FROM employee_dwh.vw_kpi_summary;

-- 3. Year-over-Year Performance with LAG() window function
SELECT year, department_name, review_count, avg_rating,
       prev_year_avg_rating, yoy_rating_delta
FROM employee_dwh.vw_yoy_performance_trend
WHERE department_name = 'Sales'
ORDER BY year ASC;

-- 4. Top Performers per Department with DENSE_RANK() (ties preserved)
SELECT department_name, employee_id, full_name,
       review_count, avg_rating, rank_in_dept
FROM employee_dwh.vw_top_performers_by_department
WHERE rank_in_dept <= 3
ORDER BY department_name ASC, rank_in_dept ASC, review_count DESC, employee_id ASC
LIMIT 25;

-- 5. Observed Attrition Breakdown & Satisfaction Averages (Descriptive Only)
SELECT * FROM employee_dwh.vw_attrition_risk_by_department;

-- 6. Project Bottlenecks (including -1 No Project isolation & unstaffed projects 17-18)
SELECT * FROM employee_dwh.vw_project_bottlenecks;

-- 7. SCD Type 2 Chronological History for Employee 35 (4 versions)
SELECT version_number, department_name, job_role, job_level,
       monthly_income, attrition, overtime, start_date, end_date, is_current
FROM employee_dwh.vw_employee_scd_history
WHERE employee_id = 35
ORDER BY start_date ASC;
```

---

## 5. Dashboard Metrics to Highlight During Evaluation

- **Scale & Integrity:** `100,000` active employees in `Dim_Employee` (`146,754` total SCD2 rows) and `100,000` reviews in `Fact_PerformanceReviews` (`1` row per OLTP review, `0` fan-out).
- **Overall Avg Rating & Snapshot Attrition:** `3.15` (`3.1548`) average performance rating and `16,211` (`16.21%`) observed attrition (explicitly noted as descriptive historical outcomes, not predictive risk).
- **`DENSE_RANK` Tie Handling:** `97,637` employees tie within `rank_in_dept <= 3` (`Rank 1: 1,618`, `Rank 2: 14,605`, `Rank 3: 81,414`), cleanly bounded to `25–100` rows/page via DB-side `LIMIT`/`OFFSET` + `top_performers_summary()`.
- **Unknown Member & Unstaffed Projects:** `25,029` reviews with `NULL` `project_id` map to `Dim_Project` (`project_key = -1`, `'No Project'`), while projects `17` (`Planned`) and `18` (`Cancelled`) appear as `Unstaffed` in `Project Bottlenecks`.
