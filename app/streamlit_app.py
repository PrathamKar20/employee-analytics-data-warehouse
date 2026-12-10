"""Main Streamlit multipage entrypoint for the Employee Analytics & Data Warehouse System."""

from __future__ import annotations

import sys
from pathlib import Path

import streamlit as st

ROOT_DIR = Path(__file__).resolve().parent.parent
if str(ROOT_DIR) not in sys.path:
    sys.path.insert(0, str(ROOT_DIR))

from app.shell import (  # noqa: E402
    APP_TITLE,
    initialize_app_state,
    inject_shell_styles,
    render_sidebar_status,
)


def main() -> None:
    """Configure the Streamlit shell, initialize managers once, and run page navigation."""
    st.set_page_config(
        page_title=APP_TITLE,
        page_icon="🏢",
        layout="wide",
        initial_sidebar_state="expanded",
    )

    inject_shell_styles()
    state = initialize_app_state()

    pages = [
        st.Page("pages/0_Home_Overview.py", title="Home / Overview", icon="🏠", default=True),
        st.Page("pages/1_Employee_Management.py", title="Employee Management", icon="👤"),
        st.Page("pages/2_Project_Management.py", title="Project Management", icon="📁"),
        st.Page("pages/3_Performance_Reviews.py", title="Performance Reviews", icon="⭐"),
        st.Page("pages/4_Analytics_Dashboard.py", title="Analytics Dashboard", icon="📊"),
    ]

    with st.sidebar:
        st.markdown(f"### 🏢 {APP_TITLE}")
        st.caption("OLTP Operations & Star Schema DWH")

    current_page = st.navigation(pages, position="sidebar")
    render_sidebar_status(state)
    current_page.run()


if __name__ == "__main__":
    main()
