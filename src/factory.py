"""Centralized manager factory selecting real MySQL or mock demonstration managers."""

from __future__ import annotations

import os
from pathlib import Path
from typing import Any

from dotenv import load_dotenv

from src.config import _parse_bool, _read_streamlit_secrets, load_config
from src.db_manager import DatabaseConnection
from src.managers import (
    AnalyticsManager,
    EmployeeManager,
    ProjectManager,
    ReviewManager,
)
from src.mocks import (
    MockAnalyticsManager,
    MockEmployeeManager,
    MockProjectManager,
    MockReviewManager,
)
from src.mocks.mock_managers import _DemoStore


def should_use_mock(use_mock: bool | None = None, env_file: str | Path | None = ".env") -> bool:
    """Determine whether mock mode is enabled without requiring DB credentials."""
    if use_mock is not None:
        return bool(use_mock)

    if env_file is not None and Path(env_file).exists():
        load_dotenv(dotenv_path=env_file, override=False)

    top_secrets, _ = _read_streamlit_secrets()
    raw_flag = top_secrets.get("USE_MOCK", os.getenv("USE_MOCK", "0"))
    return _parse_bool(raw_flag, default=False)


def get_managers(
    use_mock: bool | None = None,
) -> tuple[
    EmployeeManager | MockEmployeeManager,
    ProjectManager | MockProjectManager,
    ReviewManager | MockReviewManager,
    AnalyticsManager | MockAnalyticsManager,
]:
    """Return ``(employee_mgr, project_mgr, review_mgr, analytics_mgr)``.

    When ``USE_MOCK=1`` (or ``use_mock=True``), returns shared-state in-memory
    mock managers without initializing ``DatabaseConnection`` or connecting to
    MySQL. Otherwise initializes the Singleton ``DatabaseConnection`` from
    ``load_config()`` and returns the real MySQL-backed managers.
    """
    if should_use_mock(use_mock=use_mock):
        demo_store = _DemoStore()
        return (
            MockEmployeeManager(demo_store),
            MockProjectManager(demo_store),
            MockReviewManager(demo_store),
            MockAnalyticsManager(demo_store),
        )

    cfg = load_config()
    DatabaseConnection.get_instance(config=cfg)
    return (
        EmployeeManager(),
        ProjectManager(),
        ReviewManager(),
        AnalyticsManager(),
    )
