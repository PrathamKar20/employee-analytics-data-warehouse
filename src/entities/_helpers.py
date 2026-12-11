"""Shared validation helpers for domain entities and managers."""

from __future__ import annotations

from datetime import date, datetime
from typing import Any, Mapping, Sequence

DIM_DATE_MIN: date = date(2015, 1, 1)
DIM_DATE_MAX: date = date(2035, 12, 31)
OPEN_END_DATE: date = date(9999, 12, 31)
CLOSED_PROJECT_STATUSES: frozenset[str] = frozenset({"Completed", "Cancelled"})


def coerce_date(value: date | datetime | str, field_name: str) -> date:
    """Parse an ISO YYYY-MM-DD string or datetime into a datetime.date object."""
    if isinstance(value, datetime):
        return value.date()
    if isinstance(value, date):
        return value
    if isinstance(value, str):
        try:
            return date.fromisoformat(value.strip())
        except ValueError as exc:
            raise ValueError(f"{field_name} must be a valid YYYY-MM-DD date, got {value!r}") from exc
    raise TypeError(f"{field_name} must be a date or ISO date string, got {type(value).__name__}")


def validate_assignment_inputs(
    employee_id: int,
    project_id: int,
    role: str,
    allocation_pct: float,
    assigned_date: date | datetime | str | None = None,
    end_date: date | datetime | str | None = None,
) -> tuple[date, date | None]:
    """Validate standalone assignment inputs before querying the database."""
    if int(employee_id) <= 0 or int(project_id) <= 0:
        raise ValueError("employee_id and project_id must be positive integers.")
    if not role or not str(role).strip():
        raise ValueError("role cannot be empty.")
    if not (0 < float(allocation_pct) <= 100):
        raise ValueError(f"allocation_pct must be in (0, 100], got {allocation_pct}.")

    start = coerce_date(assigned_date, "assigned_date") if assigned_date else date.today()
    end = coerce_date(end_date, "end_date") if end_date is not None else None
    if end is not None and end < start:
        raise ValueError("end_date cannot be earlier than assigned_date.")
    return start, end


def validate_assignment_rules(
    employee: Mapping[str, Any] | None,
    project: Mapping[str, Any] | None,
    assigned_date: date,
    end_date: date | None,
    existing_assignments: Sequence[Mapping[str, Any]],
) -> None:
    """Validate relational, date-window, status, and overlap rules for an assignment."""
    if employee is None:
        raise ValueError("Cannot assign nonexistent employee.")
    if project is None:
        raise ValueError("Cannot assign to nonexistent project.")

    status = str(project.get("status", "")).strip()
    if status in CLOSED_PROJECT_STATUSES:
        raise ValueError(
            f"Cannot create new assignment for project in '{status}' status."
        )

    hire_date = coerce_date(employee["hire_date"], "hire_date")
    if assigned_date < hire_date:
        raise ValueError(
            f"assigned_date ({assigned_date}) cannot be earlier than employee hire_date ({hire_date})."
        )

    proj_start = coerce_date(project["start_date"], "project.start_date")
    proj_end_raw = project.get("end_date")
    proj_end = coerce_date(proj_end_raw, "project.end_date") if proj_end_raw is not None else None

    if assigned_date < proj_start:
        raise ValueError(
            f"assigned_date ({assigned_date}) cannot precede project start_date ({proj_start})."
        )
    if proj_end is not None:
        if assigned_date > proj_end:
            raise ValueError(
                f"assigned_date ({assigned_date}) cannot be after project end_date ({proj_end})."
            )
        if end_date is not None and end_date > proj_end:
            raise ValueError(
                f"assignment end_date ({end_date}) cannot be after project end_date ({proj_end})."
            )

    proposed_end = end_date if end_date is not None else OPEN_END_DATE
    for existing in existing_assignments:
        ex_start = coerce_date(existing["assigned_date"], "existing.assigned_date")
        ex_end_raw = existing.get("end_date")
        ex_end = coerce_date(ex_end_raw, "existing.end_date") if ex_end_raw is not None else OPEN_END_DATE
        if assigned_date <= ex_end and ex_start <= proposed_end:
            raise ValueError(
                f"Assignment [{assigned_date}..{end_date or 'open'}] overlaps existing assignment "
                f"[{ex_start}..{ex_end_raw or 'open'}] for the same employee and project."
            )


def validate_review_dates(
    employee: Mapping[str, Any] | None,
    review_date: date,
) -> None:
    """Validate review_date against Dim_Date coverage and employee hire_date."""
    if employee is None:
        raise ValueError("Cannot submit review for nonexistent employee.")
    if review_date < DIM_DATE_MIN or review_date > DIM_DATE_MAX:
        raise ValueError(
            f"review_date ({review_date}) must fall within Dim_Date coverage "
            f"({DIM_DATE_MIN} to {DIM_DATE_MAX})."
        )
    hire_date = coerce_date(employee["hire_date"], "hire_date")
    if review_date < hire_date:
        raise ValueError(
            f"review_date ({review_date}) cannot precede employee hire_date ({hire_date})."
        )
