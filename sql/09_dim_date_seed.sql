-- =============================================================================
-- 09_dim_date_seed.sql
-- Purpose : Populate employee_dwh.Dim_Date with a continuous calendar range
--           from 2015-01-01 through 2035-12-31 (7,671 days).
-- Safety  : Sets session cte_max_recursion_depth = 10000 so MySQL 8.0's
--           default 1,000-row limit does not abort the recursive CTE, and uses
--           INSERT IGNORE for idempotent reruns.
-- =============================================================================

USE employee_dwh;

SET SESSION cte_max_recursion_depth = 10000;

INSERT IGNORE INTO Dim_Date (
    date_key,
    full_date,
    year,
    quarter,
    month,
    month_name,
    week,
    day,
    is_weekend
)
WITH RECURSIVE date_series AS (
    SELECT DATE('2015-01-01') AS d
    UNION ALL
    SELECT DATE_ADD(d, INTERVAL 1 DAY)
    FROM date_series
    WHERE d < DATE('2035-12-31')
)
SELECT
    CAST(DATE_FORMAT(d, '%Y%m%d') AS UNSIGNED) AS date_key,
    d                                         AS full_date,
    YEAR(d)                                   AS year,
    QUARTER(d)                                AS quarter,
    MONTH(d)                                  AS month,
    MONTHNAME(d)                              AS month_name,
    WEEKOFYEAR(d)                             AS week,
    DAYOFMONTH(d)                             AS day,
    CASE WHEN DAYOFWEEK(d) IN (1, 7) THEN 1 ELSE 0 END AS is_weekend
FROM date_series;
