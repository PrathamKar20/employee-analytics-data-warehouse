"""Performance Review domain entity matching employee_oltp.Reviews."""

from __future__ import annotations

from dataclasses import asdict, dataclass
from datetime import date
from typing import Any

from src.entities._helpers import coerce_date


@dataclass
class Review:
    """Operational Performance Review entity with schema-aligned rating checks."""

    employee_id: int
    review_date: date | str
    performance_rating: int
    job_satisfaction: int
    work_life_balance: int
    environment_satisfaction: int
    project_id: int | None = None
    reviewer_comments: str = ""
    review_id: int | None = None

    def __post_init__(self) -> None:
        self.review_date = coerce_date(self.review_date, "review_date")
        self.reviewer_comments = "" if self.reviewer_comments is None else str(self.reviewer_comments)
        self.validate()

    def validate(self) -> None:
        """Validate Review attributes against employee_oltp.Reviews constraints."""
        if int(self.employee_id) <= 0:
            raise ValueError("employee_id must be a positive integer.")
        if self.project_id is not None and int(self.project_id) <= 0:
            raise ValueError("project_id must be positive when provided.")
        if not (1 <= int(self.performance_rating) <= 5):
            raise ValueError(
                f"performance_rating must be between 1 and 5, got {self.performance_rating}."
            )
        for field_name, val in (
            ("job_satisfaction", self.job_satisfaction),
            ("work_life_balance", self.work_life_balance),
            ("environment_satisfaction", self.environment_satisfaction),
        ):
            if not (1 <= int(val) <= 4):
                raise ValueError(f"{field_name} must be between 1 and 4, got {val}.")
        if self.review_id is not None and int(self.review_id) <= 0:
            raise ValueError("review_id must be positive when provided.")

    def to_dict(self) -> dict[str, Any]:
        """Convert entity fields to a plain dictionary."""
        return asdict(self)
