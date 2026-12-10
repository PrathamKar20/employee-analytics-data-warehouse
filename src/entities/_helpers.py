"""Shared validation helpers for domain entity dataclasses."""

from __future__ import annotations

from datetime import date, datetime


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
