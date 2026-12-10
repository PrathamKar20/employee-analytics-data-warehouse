"""Project Management placeholder page (Milestone 5 shell)."""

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
    title="📁 Project Management",
    subtitle="Manage department projects, budgets, statuses, and validated employee assignments.",
    planned_capabilities=(
        "Browse and filter projects by department and status",
        "Create and update project schedules, budgets, and statuses",
        "Assign employees to active projects with date-window and overlap enforcement",
        "View current project staffing and allocation percentages",
    ),
    backend_layer="ProjectManager / MockProjectManager",
)
