"""Synthetic employee & SCD Type 2 history generator from IBM HR Analytics data.

Preserves all 1,470 original IBM HR records verbatim across the 35 source
columns, scales to 100,000+ unique employees while respecting empirical IBM
distributions and invariants, adds OLTP first/last names, and generates
chronological career-history snapshots for SCD Type 2 processing.
"""

from __future__ import annotations

import argparse
import logging
import time
from datetime import date, timedelta
from pathlib import Path

import numpy as np
import pandas as pd
from faker import Faker

logging.basicConfig(
    level=logging.INFO,
    format="%(asctime)s [%(levelname)s] %(message)s",
)
logger = logging.getLogger(__name__)

IBM_COLUMNS: tuple[str, ...] = (
    "Age",
    "Attrition",
    "BusinessTravel",
    "DailyRate",
    "Department",
    "DistanceFromHome",
    "Education",
    "EducationField",
    "EmployeeCount",
    "EmployeeNumber",
    "EnvironmentSatisfaction",
    "Gender",
    "HourlyRate",
    "JobInvolvement",
    "JobLevel",
    "JobRole",
    "JobSatisfaction",
    "MaritalStatus",
    "MonthlyIncome",
    "MonthlyRate",
    "NumCompaniesWorked",
    "Over18",
    "OverTime",
    "PercentSalaryHike",
    "PerformanceRating",
    "RelationshipSatisfaction",
    "StandardHours",
    "StockOptionLevel",
    "TotalWorkingYears",
    "TrainingTimesLastYear",
    "WorkLifeBalance",
    "YearsAtCompany",
    "YearsInCurrentRole",
    "YearsSinceLastPromotion",
    "YearsWithCurrManager",
)

EXTRA_OLTP_COLUMNS: tuple[str, ...] = ("FirstName", "LastName")

HISTORY_COLUMNS: tuple[str, ...] = (
    "EmployeeNumber",
    "Department",
    "JobRole",
    "JobLevel",
    "MonthlyIncome",
    "EffectiveDate",
)

DEFAULT_RAW_CSV = Path("data/raw/WA_Fn-UseC_-HR-Employee-Attrition.csv")
DEFAULT_EMPLOYEES_OUT = Path("data/synthesized/employees_synthesized.csv")
DEFAULT_HISTORY_OUT = Path("data/synthesized/employee_history_synthesized.csv")
DEFAULT_SNAPSHOT_DATE = date(2025, 12, 31)
MIN_HISTORY_DATE = date(2015, 1, 1)

# Career progression ladders within each department (ordered roughly by seniority)
DEPARTMENT_ROLE_LADDER: dict[str, list[str]] = {
    "Research & Development": [
        "Laboratory Technician",
        "Research Scientist",
        "Healthcare Representative",
        "Manufacturing Director",
        "Research Director",
        "Manager",
    ],
    "Sales": [
        "Sales Representative",
        "Sales Executive",
        "Manager",
    ],
    "Human Resources": [
        "Human Resources",
        "Manager",
    ],
}


def _build_name_pools(seed: int, pool_size: int = 2500) -> tuple[np.ndarray, np.ndarray, np.ndarray]:
    """Build deterministic first/last name arrays using Faker."""
    fake = Faker("en_US")
    Faker.seed(seed)
    male_first = np.array([fake.first_name_male() for _ in range(pool_size)], dtype=object)
    female_first = np.array([fake.first_name_female() for _ in range(pool_size)], dtype=object)
    last_names = np.array([fake.last_name() for _ in range(pool_size)], dtype=object)
    return male_first, female_first, last_names


def _assign_names(genders: pd.Series, seed: int) -> tuple[np.ndarray, np.ndarray]:
    """Deterministically assign FirstName and LastName matching employee gender."""
    male_pool, female_pool, last_pool = _build_name_pools(seed)
    rng = np.random.default_rng(seed + 101)
    n = len(genders)
    male_idx = rng.integers(0, len(male_pool), size=n)
    female_idx = rng.integers(0, len(female_pool), size=n)
    last_idx = rng.integers(0, len(last_pool), size=n)
    is_male = genders.to_numpy() == "Male"
    first_names = np.where(is_male, male_pool[male_idx], female_pool[female_idx])
    last_names = last_pool[last_idx]
    return first_names, last_names


def synthesize_employees(
    raw_df: pd.DataFrame,
    target_count: int = 100_000,
    seed: int = 42,
) -> pd.DataFrame:
    """Scale the IBM HR dataset to ``target_count`` unique employees.

    Retains all rows of ``raw_df`` intact across the 35 IBM columns and adds
    synthetic records drawn from empirical IBM profiles with bounded numeric
    jitter and strict career-tenure consistency.
    """
    missing_cols = [c for c in IBM_COLUMNS if c not in raw_df.columns]
    if missing_cols:
        raise ValueError(f"Raw dataset missing required IBM columns: {missing_cols}")
    if target_count < len(raw_df):
        raise ValueError(f"target_count ({target_count}) cannot be less than raw row count ({len(raw_df)}).")

    rng = np.random.default_rng(seed)

    base_df = raw_df[list(IBM_COLUMNS)].copy()
    synth_needed = target_count - len(base_df)

    if synth_needed > 0:
        # Stratified-like bootstrap of full IBM rows preserves joint categorical
        # and JobLevel-Department-JobRole relationships.
        sample_idx = rng.integers(0, len(base_df), size=synth_needed)
        synth_df = base_df.iloc[sample_idx].reset_index(drop=True).copy()

        max_orig_id = int(base_df["EmployeeNumber"].max())
        synth_df["EmployeeNumber"] = np.arange(max_orig_id + 1, max_orig_id + 1 + synth_needed, dtype=np.int64)

        # Jitter Age within [18, 60]
        age = synth_df["Age"].to_numpy(dtype=np.int64) + rng.integers(-3, 4, size=synth_needed)
        age = np.clip(age, 18, 60)
        synth_df["Age"] = age

        # Enforce TotalWorkingYears <= Age - 16
        twy = synth_df["TotalWorkingYears"].to_numpy(dtype=np.int64) + rng.integers(-2, 3, size=synth_needed)
        twy = np.clip(twy, 0, np.maximum(0, age - 16))
        synth_df["TotalWorkingYears"] = twy

        # Enforce YearsAtCompany <= TotalWorkingYears
        yac = synth_df["YearsAtCompany"].to_numpy(dtype=np.int64) + rng.integers(-2, 3, size=synth_needed)
        yac = np.clip(yac, 0, twy)
        synth_df["YearsAtCompany"] = yac

        # Enforce sub-tenure columns <= YearsAtCompany
        for col in ("YearsInCurrentRole", "YearsSinceLastPromotion", "YearsWithCurrManager"):
            vals = synth_df[col].to_numpy(dtype=np.int64) + rng.integers(-1, 2, size=synth_needed)
            synth_df[col] = np.clip(vals, 0, yac)

        # Scale MonthlyIncome realistically within JobLevel empirical bounds
        level_bounds = base_df.groupby("JobLevel")["MonthlyIncome"].agg(["min", "max"])
        lvl_min = synth_df["JobLevel"].map(level_bounds["min"]).to_numpy(dtype=np.float64)
        lvl_max = synth_df["JobLevel"].map(level_bounds["max"]).to_numpy(dtype=np.float64)
        income_factor = rng.uniform(0.90, 1.12, size=synth_needed)
        income = np.round(synth_df["MonthlyIncome"].to_numpy(dtype=np.float64) * income_factor)
        synth_df["MonthlyIncome"] = np.clip(income, lvl_min, lvl_max).astype(np.int64)

        # Jitter bounded continuous/count attributes within IBM observed limits
        bounds = {
            "DailyRate": (102, 1499, (-75, 76)),
            "HourlyRate": (30, 100, (-5, 6)),
            "MonthlyRate": (2094, 26999, (-1000, 1001)),
            "DistanceFromHome": (1, 29, (-3, 4)),
            "NumCompaniesWorked": (0, 9, (-1, 2)),
            "PercentSalaryHike": (11, 25, (-2, 3)),
            "TrainingTimesLastYear": (0, 6, (-1, 2)),
        }
        for col, (lo, hi, delta) in bounds.items():
            vals = synth_df[col].to_numpy(dtype=np.int64) + rng.integers(delta[0], delta[1], size=synth_needed)
            synth_df[col] = np.clip(vals, lo, hi)

        # Small realistic perturbation on satisfaction ratings (1..4)
        for col in ("EnvironmentSatisfaction", "JobSatisfaction", "RelationshipSatisfaction", "WorkLifeBalance", "JobInvolvement"):
            vals = synth_df[col].to_numpy(dtype=np.int64) + rng.choice([-1, 0, 0, 0, 1], size=synth_needed)
            synth_df[col] = np.clip(vals, 1, 4)

        # Keep PerformanceRating predominantly 3 or 4 as in IBM, plus rare 2/5 edge ratings (valid 1..5)
        perf_vals = synth_df["PerformanceRating"].to_numpy(dtype=np.int64)
        rare_mask = rng.random(size=synth_needed) < 0.04
        perf_vals = np.where(rare_mask, rng.choice([2, 5], size=synth_needed, p=[0.6, 0.4]), perf_vals)
        synth_df["PerformanceRating"] = perf_vals

        combined_df = pd.concat([base_df, synth_df], ignore_index=True)
    else:
        combined_df = base_df

    first_names, last_names = _assign_names(combined_df["Gender"], seed)
    combined_df["FirstName"] = first_names
    combined_df["LastName"] = last_names
    return combined_df


def _prior_role_for_step(
    current_dept: str,
    current_role: str,
    steps_back: int,
    rng: np.random.Generator,
) -> tuple[str, str]:
    """Determine a plausible prior (Department, JobRole) given career progression."""
    # ~18% chance of an earlier cross-department transfer
    if steps_back >= 1 and rng.random() < 0.18:
        other_depts = [d for d in DEPARTMENT_ROLE_LADDER if d != current_dept]
        prior_dept = str(rng.choice(other_depts))
        ladder = DEPARTMENT_ROLE_LADDER[prior_dept]
        idx = min(max(0, len(ladder) - 1 - steps_back), len(ladder) - 1)
        return prior_dept, ladder[idx]

    ladder = DEPARTMENT_ROLE_LADDER.get(current_dept, [current_role])
    if current_role in ladder:
        pos = ladder.index(current_role)
        new_pos = max(0, pos - steps_back)
        return current_dept, ladder[new_pos]
    return current_dept, current_role


def synthesize_history(
    employees_df: pd.DataFrame,
    history_fraction: float = 0.25,
    max_changes_per_emp: int = 3,
    seed: int = 42,
    snapshot_date: date = DEFAULT_SNAPSHOT_DATE,
) -> pd.DataFrame:
    """Generate chronologically ordered historical snapshots for SCD Type 2.

    Selects a deterministic subset of employees with >= 1 year at the company
    and builds 1..``max_changes_per_emp`` historical versions strictly prior to
    ``snapshot_date`` with monotonically increasing dates, job levels, and pay.
    """
    if not (0.0 < history_fraction <= 1.0):
        raise ValueError("history_fraction must be in (0, 1].")

    rng = np.random.default_rng(seed + 777)
    eligible = employees_df[employees_df["YearsAtCompany"] >= 1]
    target_n = min(len(eligible), max(1, int(round(len(employees_df) * history_fraction))))

    chosen_idx = np.sort(rng.choice(eligible.index.to_numpy(), size=target_n, replace=False))
    subset = employees_df.loc[chosen_idx]

    # Precompute arrays for fast vectorized/loop construction
    emp_ids = subset["EmployeeNumber"].to_numpy(dtype=np.int64)
    depts = subset["Department"].to_numpy(dtype=object)
    roles = subset["JobRole"].to_numpy(dtype=object)
    levels = subset["JobLevel"].to_numpy(dtype=np.int64)
    incomes = subset["MonthlyIncome"].to_numpy(dtype=np.float64)
    tenures = subset["YearsAtCompany"].to_numpy(dtype=np.int64)

    max_allowed_end = snapshot_date - timedelta(days=30)
    records: list[tuple[int, str, str, int, float, str]] = []

    for i in range(target_n):
        emp_id = int(emp_ids[i])
        cur_dept = str(depts[i])
        cur_role = str(roles[i])
        cur_level = int(levels[i])
        cur_income = float(incomes[i])
        tenure_yrs = int(tenures[i])

        earliest_hire = max(MIN_HISTORY_DATE, snapshot_date - timedelta(days=tenure_yrs * 365))
        available_days = (max_allowed_end - earliest_hire).days
        if available_days < 60:
            earliest_hire = max(MIN_HISTORY_DATE, max_allowed_end - timedelta(days=180))
            available_days = (max_allowed_end - earliest_hire).days
        if available_days < 30:
            continue

        # Choose 1..max_changes_per_emp changes scaled by tenure
        max_k = min(max_changes_per_emp, max(1, min(tenure_yrs, available_days // 45)))
        k = int(rng.integers(1, max_k + 1))

        # Generate k strictly increasing distinct dates in [earliest_hire, max_allowed_end]
        day_offsets = np.sort(rng.choice(available_days, size=k, replace=False))

        # Build progression from oldest (step k) to most recent historical (step 1)
        prev_income = 0.0
        for idx_step, offset in enumerate(day_offsets):
            steps_back = k - idx_step  # k down to 1
            eff_date = (earliest_hire + timedelta(days=int(offset))).isoformat()

            hist_dept, hist_role = _prior_role_for_step(cur_dept, cur_role, steps_back, rng)
            hist_level = max(1, cur_level - (steps_back if cur_level > 1 else 0))

            # Ensure monotonically increasing income strictly below current income
            # e.g., 3 steps back ~0.72x, 2 steps back ~0.81x, 1 step back ~0.90x
            base_ratio = max(0.55, 1.0 - 0.09 * steps_back - float(rng.uniform(0.0, 0.04)))
            hist_income = round(max(1000.0, cur_income * base_ratio), 2)
            if hist_income <= prev_income:
                hist_income = round(min(cur_income - 10.0, prev_income + 150.0), 2)
            if hist_income >= cur_income:
                hist_income = round(max(1000.0, cur_income * 0.94), 2)
            prev_income = hist_income

            records.append((emp_id, hist_dept, hist_role, hist_level, hist_income, eff_date))

    history_df = pd.DataFrame(records, columns=list(HISTORY_COLUMNS))
    return history_df


def validate_synthesized_data(
    raw_df: pd.DataFrame,
    employees_df: pd.DataFrame,
    history_df: pd.DataFrame,
    min_employees: int = 100_000,
    snapshot_date: date = DEFAULT_SNAPSHOT_DATE,
) -> dict[str, int | bool]:
    """Validate synthesized employee and historical DataFrames against schema rules."""
    missing_ibm = [c for c in IBM_COLUMNS if c not in employees_df.columns]
    if missing_ibm:
        raise AssertionError(f"Missing IBM columns: {missing_ibm}")
    missing_extra = [c for c in EXTRA_OLTP_COLUMNS if c not in employees_df.columns]
    if missing_extra:
        raise AssertionError(f"Missing synthetic name columns: {missing_extra}")
    missing_hist = [c for c in HISTORY_COLUMNS if c not in history_df.columns]
    if missing_hist:
        raise AssertionError(f"Missing history columns: {missing_hist}")

    if len(employees_df) < min_employees:
        raise AssertionError(f"Expected >= {min_employees} employees, got {len(employees_df)}")
    if employees_df["EmployeeNumber"].nunique() != len(employees_df):
        raise AssertionError("Duplicate EmployeeNumber values detected.")
    if employees_df[list(IBM_COLUMNS) + list(EXTRA_OLTP_COLUMNS)].isna().any().any():
        raise AssertionError("Missing/NULL required values in employees_df.")
    for name_col in EXTRA_OLTP_COLUMNS:
        if (employees_df[name_col].astype(str).str.strip() == "").any():
            raise AssertionError(f"Empty or whitespace-only values detected in {name_col}.")
    if history_df.isna().any().any():
        raise AssertionError("Missing/NULL required values in history_df.")

    # Verify all 1,470 original IBM records are preserved verbatim across IBM_COLUMNS
    orig_part = employees_df.iloc[: len(raw_df)][list(IBM_COLUMNS)].reset_index(drop=True)
    raw_part = raw_df[list(IBM_COLUMNS)].reset_index(drop=True)
    if not orig_part.equals(raw_part):
        raise AssertionError("Original 1,470 IBM records were not preserved verbatim.")

    # Value range checks matching MySQL DDL constraints
    if not employees_df["Age"].between(18, 100).all():
        raise AssertionError("Invalid Age values outside [18, 100].")
    if not (employees_df["MonthlyIncome"] > 0).all():
        raise AssertionError("Non-positive MonthlyIncome detected in employees_df.")
    if not employees_df["PerformanceRating"].between(1, 5).all():
        raise AssertionError("Invalid PerformanceRating outside [1, 5].")
    for sat_col in ("EnvironmentSatisfaction", "JobSatisfaction", "WorkLifeBalance"):
        if not employees_df[sat_col].between(1, 4).all():
            raise AssertionError(f"Invalid {sat_col} outside [1, 4].")

    # History referential & chronological checks
    emp_id_set = set(employees_df["EmployeeNumber"].tolist())
    if not set(history_df["EmployeeNumber"].tolist()).issubset(emp_id_set):
        raise AssertionError("History contains EmployeeNumber not present in employees_df.")
    if not history_df["JobLevel"].between(1, 5).all():
        raise AssertionError("Invalid history JobLevel outside [1, 5].")
    if not (history_df["MonthlyIncome"] > 0).all():
        raise AssertionError("Non-positive MonthlyIncome in history_df.")

    eff_dates = pd.to_datetime(history_df["EffectiveDate"]).dt.date
    if not (eff_dates < snapshot_date).all():
        raise AssertionError("History EffectiveDate must be strictly before snapshot_date.")
    if not (eff_dates >= MIN_HISTORY_DATE).all():
        raise AssertionError("History EffectiveDate precedes Dim_Date minimum (2015-01-01).")
    if history_df.duplicated(subset=["EmployeeNumber", "EffectiveDate"]).any():
        raise AssertionError("Duplicate EffectiveDate for same EmployeeNumber.")

    # Verify strictly ascending EffectiveDate per employee
    grouped_sorted = history_df.groupby("EmployeeNumber")["EffectiveDate"].apply(
        lambda s: s.is_monotonic_increasing
    )
    if not grouped_sorted.all():
        raise AssertionError("History EffectiveDate is not chronologically ordered per employee.")

    return {
        "total_employees": int(len(employees_df)),
        "unique_employee_numbers": int(employees_df["EmployeeNumber"].nunique()),
        "original_rows_preserved": int(len(raw_df)),
        "total_history_rows": int(len(history_df)),
        "employees_with_history": int(history_df["EmployeeNumber"].nunique()),
        "validated": True,
    }


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description="Synthesize 100k+ HR records and SCD2 history.")
    parser.add_argument("--raw-csv", type=Path, default=DEFAULT_RAW_CSV)
    parser.add_argument("--employees-out", type=Path, default=DEFAULT_EMPLOYEES_OUT)
    parser.add_argument("--history-out", type=Path, default=DEFAULT_HISTORY_OUT)
    parser.add_argument("--target-count", type=int, default=100_000)
    parser.add_argument("--history-fraction", type=float, default=0.25)
    parser.add_argument("--seed", type=int, default=42)
    parser.add_argument("--snapshot-date", type=date.fromisoformat, default=DEFAULT_SNAPSHOT_DATE)
    return parser.parse_args()


def main() -> None:
    args = parse_args()
    t0 = time.perf_counter()

    logger.info("Reading raw IBM HR dataset from %s", args.raw_csv)
    raw_df = pd.read_csv(args.raw_csv)

    logger.info("Synthesizing %d employees (seed=%d)...", args.target_count, args.seed)
    employees_df = synthesize_employees(raw_df, target_count=args.target_count, seed=args.seed)

    logger.info("Synthesizing historical SCD2 snapshots (fraction=%.2f)...", args.history_fraction)
    history_df = synthesize_history(
        employees_df,
        history_fraction=args.history_fraction,
        seed=args.seed,
        snapshot_date=args.snapshot_date,
    )

    logger.info("Validating synthesized datasets...")
    summary = validate_synthesized_data(
        raw_df,
        employees_df,
        history_df,
        min_employees=args.target_count,
        snapshot_date=args.snapshot_date,
    )

    args.employees_out.parent.mkdir(parents=True, exist_ok=True)
    args.history_out.parent.mkdir(parents=True, exist_ok=True)
    employees_df.to_csv(args.employees_out, index=False)
    history_df.to_csv(args.history_out, index=False)

    elapsed = time.perf_counter() - t0
    emp_mb = args.employees_out.stat().st_size / (1024 * 1024)
    hist_mb = args.history_out.stat().st_size / (1024 * 1024)

    logger.info(
        "Completed in %.2fs | Employees: %d (%.2f MB) | History: %d rows for %d employees (%.2f MB)",
        elapsed,
        summary["total_employees"],
        emp_mb,
        summary["total_history_rows"],
        summary["employees_with_history"],
        hist_mb,
    )


if __name__ == "__main__":
    main()
