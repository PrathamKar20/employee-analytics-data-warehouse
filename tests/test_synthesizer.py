"""Unit and data-quality tests for synthesizer/synthesize.py."""

from __future__ import annotations

from datetime import date
from pathlib import Path

import pandas as pd
import pytest

from synthesizer.synthesize import (
    DEFAULT_RAW_CSV,
    EXTRA_OLTP_COLUMNS,
    HISTORY_COLUMNS,
    IBM_COLUMNS,
    synthesize_employees,
    synthesize_history,
    validate_synthesized_data,
)

RAW_CSV = Path(DEFAULT_RAW_CSV)


@pytest.fixture(scope="module")
def raw_df() -> pd.DataFrame:
    assert RAW_CSV.exists(), f"Original IBM CSV missing at {RAW_CSV}"
    return pd.read_csv(RAW_CSV)


def test_required_columns_and_original_preservation(raw_df: pd.DataFrame) -> None:
    emp_df = synthesize_employees(raw_df, target_count=3000, seed=42)
    hist_df = synthesize_history(emp_df, history_fraction=0.25, seed=42)

    for col in IBM_COLUMNS + EXTRA_OLTP_COLUMNS:
        assert col in emp_df.columns
    for col in HISTORY_COLUMNS:
        assert col in hist_df.columns

    assert len(emp_df) == 3000
    assert emp_df["EmployeeNumber"].nunique() == 3000
    assert emp_df.iloc[: len(raw_df)][list(IBM_COLUMNS)].reset_index(drop=True).equals(
        raw_df[list(IBM_COLUMNS)].reset_index(drop=True)
    )


def test_reproducibility_with_fixed_seed(raw_df: pd.DataFrame) -> None:
    emp_a = synthesize_employees(raw_df, target_count=2500, seed=123)
    hist_a = synthesize_history(emp_a, history_fraction=0.25, seed=123)

    emp_b = synthesize_employees(raw_df, target_count=2500, seed=123)
    hist_b = synthesize_history(emp_b, history_fraction=0.25, seed=123)

    pd.testing.assert_frame_equal(emp_a, emp_b)
    pd.testing.assert_frame_equal(hist_a, hist_b)


def test_historical_date_validity_and_chronology(raw_df: pd.DataFrame) -> None:
    snapshot = date(2025, 12, 31)
    emp_df = synthesize_employees(raw_df, target_count=3000, seed=42)
    hist_df = synthesize_history(emp_df, history_fraction=0.30, seed=42, snapshot_date=snapshot)

    summary = validate_synthesized_data(
        raw_df, emp_df, hist_df, min_employees=3000, snapshot_date=snapshot
    )
    assert summary["validated"] is True
    assert summary["total_history_rows"] > 0

    eff = pd.to_datetime(hist_df["EffectiveDate"]).dt.date
    assert (eff < snapshot).all()
    assert (eff >= date(2015, 1, 1)).all()
    assert not hist_df.duplicated(subset=["EmployeeNumber", "EffectiveDate"]).any()


def test_validation_rejects_invalid_records(raw_df: pd.DataFrame) -> None:
    emp_df = synthesize_employees(raw_df, target_count=2000, seed=42)
    hist_df = synthesize_history(emp_df, history_fraction=0.25, seed=42)

    # Duplicate EmployeeNumber
    bad_dup = emp_df.copy()
    bad_dup.loc[bad_dup.index[-1], "EmployeeNumber"] = bad_dup.loc[bad_dup.index[0], "EmployeeNumber"]
    with pytest.raises(AssertionError, match="Duplicate EmployeeNumber"):
        validate_synthesized_data(raw_df, bad_dup, hist_df, min_employees=2000)

    # Negative MonthlyIncome
    bad_income = emp_df.copy()
    bad_income.loc[bad_income.index[-1], "MonthlyIncome"] = -500
    with pytest.raises(AssertionError, match="MonthlyIncome"):
        validate_synthesized_data(raw_df, bad_income, hist_df, min_employees=2000)

    # Impossible Age
    bad_age = emp_df.copy()
    bad_age.loc[bad_age.index[-1], "Age"] = 12
    with pytest.raises(AssertionError, match="Age"):
        validate_synthesized_data(raw_df, bad_age, hist_df, min_employees=2000)

    # Invalid PerformanceRating
    bad_rating = emp_df.copy()
    bad_rating.loc[bad_rating.index[-1], "PerformanceRating"] = 9
    with pytest.raises(AssertionError, match="PerformanceRating"):
        validate_synthesized_data(raw_df, bad_rating, hist_df, min_employees=2000)

    # Non-chronological history for an employee
    bad_hist = hist_df.copy()
    multi = bad_hist["EmployeeNumber"].value_counts()
    emp_with_multi = int(multi[multi >= 2].index[0])
    idx_list = bad_hist.index[bad_hist["EmployeeNumber"] == emp_with_multi].tolist()
    bad_hist.loc[idx_list[0], "EffectiveDate"], bad_hist.loc[idx_list[1], "EffectiveDate"] = (
        bad_hist.loc[idx_list[1], "EffectiveDate"],
        bad_hist.loc[idx_list[0], "EffectiveDate"],
    )
    with pytest.raises(AssertionError, match="chronologically"):
        validate_synthesized_data(raw_df, emp_df, bad_hist, min_employees=2000)
