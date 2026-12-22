"""Validation tests for bootc-image-builder TOML configurations."""

from __future__ import annotations

import re
import tomllib
from pathlib import Path
import pytest

ALLOWED_CUSTOMIZATION_KEYS = {
    "user",
    "filesystem",
    "kernel",
    "firewall",
    "installer",
    "disk",
    "sshkey",
    "group",
}


def _parse_gib(size_str: str) -> float:
    match = re.fullmatch(r"(\d+(?:\.\d+)?)\s*GiB", size_str.strip())
    assert match, f"Expected size in GiB, got: {size_str!r}"
    return float(match.group(1))


@pytest.mark.parametrize("filename", ["config.toml", "config-usb.toml"])
def test_bib_toml_parses_and_has_valid_schema(repo_root: Path, filename: str) -> None:
    path = repo_root / "bib" / filename
    assert path.is_file(), f"Missing {path}"

    data = tomllib.loads(path.read_text(encoding="utf-8"))
    assert set(data.keys()) == {"customizations"}

    customizations = data["customizations"]
    assert set(customizations.keys()).issubset(ALLOWED_CUSTOMIZATION_KEYS)

    # User checks: placeholder example-admin, SSH key placeholder, no password hash
    users = customizations.get("user", [])
    assert len(users) == 1
    user = users[0]
    assert user["name"] == "example-admin"
    assert "wheel" in user.get("groups", [])
    assert "password" not in user, "Do not bake password hashes into public bib config"
    assert "REPLACE" in user["key"], "SSH key must be an explicit placeholder"

    # Filesystem layout checks
    fs_by_mount = {fs["mountpoint"]: fs for fs in customizations.get("filesystem", [])}
    assert {"/", "/boot", "/var"}.issubset(fs_by_mount.keys())
    assert _parse_gib(fs_by_mount["/var"]["minsize"]) >= 100.0
    assert _parse_gib(fs_by_mount["/"]["minsize"]) >= 16.0
    assert _parse_gib(fs_by_mount["/boot"]["minsize"]) >= 1.0

    # Firewall ports include HTTPS (443), Quay (8443), hw-collector (5000), PXE/DNS
    ports = set(customizations.get("firewall", {}).get("ports", []))
    for required in ("443:tcp", "5000:tcp", "8443:tcp", "53:udp", "67:udp", "69:udp"):
        assert required in ports, f"{filename} missing firewall port {required}"
