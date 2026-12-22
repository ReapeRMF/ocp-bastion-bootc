"""Shared fixtures and systemd/Quadlet parsing helpers."""

from __future__ import annotations

import configparser
from pathlib import Path
import pytest

REPO_ROOT = Path(__file__).resolve().parent.parent
QUADLET_DIR = REPO_ROOT / "rootfs" / "usr" / "share" / "containers" / "systemd"
ENV_TEMPLATE_DIR = (
    REPO_ROOT / "rootfs" / "usr" / "local" / "share" / "ocp-bastion" / "env-templates"
)
FIRSTBOOT_SCRIPT = (
    REPO_ROOT / "rootfs" / "usr" / "local" / "share" / "ocp-bastion" / "scripts" / "init-firstboot-env.sh"
)


def parse_systemd_multimap(path: Path) -> dict[str, dict[str, list[str]]]:
    """Parse a systemd/Quadlet unit preserving repeated keys as lists."""
    sections: dict[str, dict[str, list[str]]] = {}
    current: str | None = None
    for raw_line in path.read_text(encoding="utf-8").splitlines():
        line = raw_line.strip()
        if not line or line.startswith(("#", ";")):
            continue
        if line.startswith("[") and line.endswith("]"):
            current = line[1:-1].strip()
            sections.setdefault(current, {})
            continue
        if "=" in line and current is not None:
            key, val = line.split("=", 1)
            sections[current].setdefault(key.strip(), []).append(val.strip())
    return sections


def assert_configparser_valid(path: Path) -> configparser.ConfigParser:
    """Validate that a Quadlet file parses cleanly with configparser."""
    parser = configparser.ConfigParser(strict=False, interpolation=None)
    parser.optionxform = str  # preserve case
    parser.read_string(path.read_text(encoding="utf-8"), source=str(path))
    return parser


@pytest.fixture(scope="session")
def repo_root() -> Path:
    return REPO_ROOT


@pytest.fixture(scope="session")
def quadlet_dir() -> Path:
    return QUADLET_DIR


@pytest.fixture(scope="session")
def env_template_dir() -> Path:
    return ENV_TEMPLATE_DIR
