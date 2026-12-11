"""Environment and Streamlit secrets configuration loader.

Reads configuration safely from Streamlit ``st.secrets`` (when running inside
Streamlit Cloud/app with secrets configured) and falls back to ``.env`` /
process environment variables via ``python-dotenv``. Never prints or logs
database credentials.
"""

from __future__ import annotations

import os
from dataclasses import dataclass, field
from pathlib import Path
from typing import Mapping

from dotenv import load_dotenv


class ConfigurationError(ValueError):
    """Raised when required application or database settings are missing/invalid."""


def _read_streamlit_secrets() -> tuple[Mapping[str, object], Mapping[str, object]]:
    """Return top-level and [database] secrets if Streamlit secrets are available."""
    try:
        import streamlit as st  # type: ignore

        secrets = st.secrets
        if secrets is None:
            return {}, {}
        top_level = dict(secrets)
        db_section = top_level.get("database", {})
        if isinstance(db_section, Mapping):
            return top_level, dict(db_section)
        return top_level, {}
    except Exception:
        return {}, {}


def _parse_bool(value: object, default: bool = False) -> bool:
    """Parse common truthy/falsy string or boolean flags."""
    if value is None:
        return default
    if isinstance(value, bool):
        return value
    text = str(value).strip().lower()
    if text in {"1", "true", "yes", "y", "on"}:
        return True
    if text in {"0", "false", "no", "n", "off", ""}:
        return False
    raise ConfigurationError(f"Invalid boolean flag value: {value!r}")


@dataclass(frozen=True)
class DatabaseConfig:
    """Immutable MySQL connection and schema configuration."""

    host: str
    port: int
    user: str
    password: str = field(repr=False)
    staging_schema: str = "employee_staging"
    oltp_schema: str = "employee_oltp"
    dwh_schema: str = "employee_dwh"
    ssl_ca: str = ""
    use_mock: bool = False

    def __post_init__(self) -> None:
        self.validate()

    def validate(self) -> None:
        """Validate required database settings without exposing credentials."""
        missing: list[str] = []
        if not self.host or not str(self.host).strip():
            missing.append("DB_HOST")
        if not self.user or not str(self.user).strip():
            missing.append("DB_USER")
        if self.password is None or str(self.password) == "":
            missing.append("DB_PASSWORD")
        for label, schema in (
            ("DB_NAME_STAGING", self.staging_schema),
            ("DB_NAME_OLTP", self.oltp_schema),
            ("DB_NAME_DWH", self.dwh_schema),
        ):
            if not schema or not str(schema).strip():
                missing.append(label)

        if missing:
            raise ConfigurationError(
                f"Missing required database configuration setting(s): {', '.join(missing)}"
            )

        if not (1 <= int(self.port) <= 65535):
            raise ConfigurationError(f"DB_PORT must be between 1 and 65535, got {self.port!r}")

    def schema_name(self, schema: str = "oltp") -> str:
        """Resolve a logical schema alias ('staging', 'oltp', 'dwh') to its MySQL schema."""
        mapping = {
            "staging": self.staging_schema,
            "oltp": self.oltp_schema,
            "dwh": self.dwh_schema,
        }
        key = str(schema).strip().lower()
        if key not in mapping:
            raise ConfigurationError(
                f"Unknown schema alias {schema!r}; expected one of {tuple(mapping.keys())}."
            )
        return mapping[key]


def load_config(
    env_file: str | Path | None = ".env",
    override_env: bool = False,
) -> DatabaseConfig:
    """Load database configuration from Streamlit secrets or environment/.env."""
    if env_file is not None:
        env_path = Path(env_file)
        if env_path.exists():
            load_dotenv(dotenv_path=env_path, override=override_env)

    top_secrets, db_secrets = _read_streamlit_secrets()

    def _pick(secret_key: str, env_key: str, default: str | None = None) -> str | None:
        if secret_key in db_secrets and db_secrets[secret_key] not in (None, ""):
            return str(db_secrets[secret_key])
        env_val = os.getenv(env_key)
        if env_val is not None and env_val != "":
            return env_val
        return default

    host = _pick("host", "DB_HOST", "localhost") or ""
    raw_port = _pick("port", "DB_PORT", "3306") or "3306"
    try:
        port = int(raw_port)
    except ValueError as exc:
        raise ConfigurationError(f"DB_PORT must be an integer, got {raw_port!r}") from exc

    user = _pick("user", "DB_USER") or ""
    password = _pick("password", "DB_PASSWORD") or ""
    staging_schema = _pick("staging_schema", "DB_NAME_STAGING", "employee_staging") or ""
    oltp_schema = _pick("oltp_schema", "DB_NAME_OLTP", "employee_oltp") or ""
    dwh_schema = _pick("dwh_schema", "DB_NAME_DWH", "employee_dwh") or ""
    ssl_ca = _pick("ssl_ca", "DB_SSL_CA", "") or ""

    raw_mock = top_secrets.get("USE_MOCK", os.getenv("USE_MOCK", "0"))
    use_mock = _parse_bool(raw_mock, default=False)

    return DatabaseConfig(
        host=host,
        port=port,
        user=user,
        password=password,
        staging_schema=staging_schema,
        oltp_schema=oltp_schema,
        dwh_schema=dwh_schema,
        ssl_ca=ssl_ca,
        use_mock=use_mock,
    )
