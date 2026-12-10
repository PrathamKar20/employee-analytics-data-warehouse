"""Employee Management placeholder page (Milestone 5 shell)."""

from __future__ import annotations

import sys
from pathlib import Path

ROOT_DIR = Path(__file__).resolve().parent.parent.parent
if str(ROOT_DIR) not in sys.path:
    sys.path.insert(0, str(ROOT_DIR))

from app.shell import initialize_app_state, render_module_placeholder  # noqa: E402

state = initialize_app_state()
render_module_placeholder(
    state,
    title="👤 Employee Management",
    subtitle="Onboard employees, inspect profiles, record department transfers, and view SCD Type 2 timelines.",
    planned_capabilities=(
        "Filter and search OLTP employee directory records",
        "Create new employee records with entity and schema validation",
        "Record department, role, job-level, or salary updates with Employee_History & SCD2 sync",
        "Inspect chronological SCD Type 2 version history from Dim_Employee",
    ),
    backend_layer="EmployeeManager / MockEmployeeManager",
)
