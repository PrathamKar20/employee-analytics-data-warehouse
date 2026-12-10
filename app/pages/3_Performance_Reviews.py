"""Performance Reviews placeholder page (Milestone 5 shell)."""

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
    title="⭐ Performance Reviews",
    subtitle="Submit and inspect employee performance reviews and satisfaction scores.",
    planned_capabilities=(
        "Filter historical and operational performance reviews by employee or project",
        "Submit validated ratings (1-4 / 1-5) within hire-date and Dim_Date bounds",
        "Update existing reviews while preserving referential integrity",
        "Associate reviews with optional project assignments or 'No Project'",
    ),
    backend_layer="ReviewManager / MockReviewManager",
)
