"""Employee domain entity matching employee_oltp.Employees."""

from __future__ import annotations

from dataclasses import asdict, dataclass
from datetime import date
from typing import Any

from src.entities._helpers import coerce_date


@dataclass
class Employee:
    """Operational Employee entity encapsulating validation and serialization."""

    first_name: str
    last_name: str
    department_id: int
    job_role: str
    job_level: int
    monthly_income: float
    hire_date: date | str
    employee_id: int | None = None
    age: int = 30
    gender: str = "Not Specified"
    marital_status: str = "Single"
    education: int = 3
    years_at_company: int = 0
    attrition: str = "N"
    overtime: str = "N"
    manager_id: int | None = None

    def __post_init__(self) -> None:
        self.hire_date = coerce_date(self.hire_date, "hire_date")
        self.first_name = str(self.first_name).strip()
        self.last_name = str(self.last_name).strip()
        self.job_role = str(self.job_role).strip()
        self.gender = str(self.gender).strip()
        self.marital_status = str(self.marital_status).strip()
        self.attrition = str(self.attrition).strip().upper()
        self.overtime = str(self.overtime).strip().upper()
        self.validate()

    def validate(self) -> None:
        """Validate Employee attributes against employee_oltp.Employees constraints."""
        if not self.first_name:
            raise ValueError("first_name cannot be empty.")
        if not self.last_name:
            raise ValueError("last_name cannot be empty.")
        if int(self.department_id) <= 0:
            raise ValueError("department_id must be a positive integer.")
        if not self.job_role:
            raise ValueError("job_role cannot be empty.")
        if not (1 <= int(self.job_level) <= 5):
            raise ValueError(f"job_level must be between 1 and 5, got {self.job_level}.")
        if float(self.monthly_income) <= 0:
            raise ValueError(f"monthly_income must be positive, got {self.monthly_income}.")
        if not (18 <= int(self.age) <= 100):
            raise ValueError(f"age must be between 18 and 100, got {self.age}.")
        if not (1 <= int(self.education) <= 5):
            raise ValueError(f"education must be between 1 and 5, got {self.education}.")
        if int(self.years_at_company) < 0:
            raise ValueError("years_at_company cannot be negative.")
        if self.attrition not in {"Y", "N"}:
            raise ValueError(f"attrition must be 'Y' or 'N', got {self.attrition!r}.")
        if self.overtime not in {"Y", "N"}:
            raise ValueError(f"overtime must be 'Y' or 'N', got {self.overtime!r}.")
        if self.employee_id is not None and int(self.employee_id) <= 0:
            raise ValueError("employee_id must be positive when provided.")
        if self.manager_id is not None and int(self.manager_id) <= 0:
            raise ValueError("manager_id must be positive when provided.")

    @property
    def full_name(self) -> str:
        """Return formatted full name."""
        return f"{self.first_name} {self.last_name}"

    def to_dict(self) -> dict[str, Any]:
        """Convert entity fields to a plain dictionary."""
        return asdict(self)
