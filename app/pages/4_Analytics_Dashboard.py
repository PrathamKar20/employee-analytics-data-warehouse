"""Analytics Dashboard placeholder page (Milestone 5 shell)."""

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
    title="📊 Analytics Dashboard",
    subtitle="Executive KPI summaries, YoY performance trends, DENSE_RANK() top performers, and SCD2 analytics.",
    planned_capabilities=(
        "Organization and department KPI summary metrics backed by Star Schema views",
        "Year-over-Year performance trend charts with department filtering",
        "Department Top-N performers ranked via DENSE_RANK() with tie preservation",
        "Snapshot attrition rates by department, project bottlenecks, and SCD2 employee timeline explorer",
    ),
    backend_layer="AnalyticsManager / MockAnalyticsManager",
)
