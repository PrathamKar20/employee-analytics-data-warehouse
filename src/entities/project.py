"""Project domain entity matching employee_oltp.Projects."""

from __future__ import annotations

from dataclasses import asdict, dataclass
from datetime import date
from typing import Any

from src.entities._helpers import coerce_date

VALID_PROJECT_STATUSES: frozenset[str] = frozenset(
    {"Planned", "Active", "On Hold", "Completed", "Cancelled"}
)


@dataclass
class Project:
    """Operational Project entity encapsulating validation and serialization."""

    project_name: str
    department_id: int
    start_date: date | str
    end_date: date | str | None = None
    project_id: int | None = None
    status: str = "Active"
    budget: float = 0.0

    def __post_init__(self) -> None:
        self.project_name = str(self.project_name).strip()
        self.status = str(self.status).strip()
        self.start_date = coerce_date(self.start_date, "start_date")
        if self.end_date is not None:
            self.end_date = coerce_date(self.end_date, "end_date")
        self.validate()

    def validate(self) -> None:
        """Validate Project attributes against employee_oltp.Projects constraints."""
        if not self.project_name:
            raise ValueError("project_name cannot be empty.")
        if len(self.project_name) > 150:
            raise ValueError("project_name cannot exceed 150 characters.")
        if int(self.department_id) <= 0:
            raise ValueError("department_id must be a positive integer.")
        if self.end_date is not None and self.end_date < self.start_date:
            raise ValueError("end_date cannot be earlier than start_date.")
        if self.status not in VALID_PROJECT_STATUSES:
            raise ValueError(
                f"status must be one of {sorted(VALID_PROJECT_STATUSES)}, got {self.status!r}."
            )
        if float(self.budget) < 0:
            raise ValueError(f"budget cannot be negative, got {self.budget}.")
        if self.project_id is not None and int(self.project_id) <= 0:
            raise ValueError("project_id must be positive when provided.")

    def to_dict(self) -> dict[str, Any]:
        """Convert entity fields to a plain dictionary."""
        return asdict(self)
