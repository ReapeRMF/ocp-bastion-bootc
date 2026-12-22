"""Validation tests for the bootc Containerfile."""

from __future__ import annotations

import re
from pathlib import Path


def test_containerfile_exists_and_parameterized_base(repo_root: Path) -> None:
    cf = (repo_root / "Containerfile").read_text(encoding="utf-8")
    assert "ARG BASE_IMAGE=quay.io/centos-bootc/centos-bootc:stream9" in cf
    assert re.search(r"^FROM\s+\$\{BASE_IMAGE\}\s*$", cf, re.MULTILINE)
    assert "registry.redhat.io/rhel9/rhel-bootc" in cf


def test_containerfile_installs_quadlets_and_image_mode_dirs(repo_root: Path) -> None:
    cf = (repo_root / "Containerfile").read_text(encoding="utf-8")
    assert "COPY rootfs/etc/containers/systemd/ /etc/containers/systemd/" in cf
    assert "COPY rootfs/usr/lib/sysusers.d/ocp-bastion.conf /usr/lib/sysusers.d/ocp-bastion.conf" in cf
    assert "COPY rootfs/usr/lib/tmpfiles.d/ocp-bastion.conf /usr/lib/tmpfiles.d/ocp-bastion.conf" in cf
    assert "COPY rootfs/usr/local/share/ocp-bastion/ /usr/local/share/ocp-bastion/" in cf
    assert "dnf -y clean all" in cf
    assert "bootc container lint" in cf


def test_containerfile_does_not_enable_quadlets_at_build_time(repo_root: Path) -> None:
    cf = (repo_root / "Containerfile").read_text(encoding="utf-8")
    enable_lines = [
        line for line in cf.splitlines() if "systemctl enable" in line and not line.strip().startswith("#")
    ]
    assert enable_lines, "Expected at least one systemctl enable for host services"
    for line in enable_lines:
        for forbidden in ("quay", "ocp-metal-ui", "hw-collector", "pxe-services"):
            assert forbidden not in line, f"Quadlet unit {forbidden} must not be systemctl-enabled at build time"


def test_containerfile_no_secrets_and_no_semaphore_or_mariadb(repo_root: Path) -> None:
    cf = (repo_root / "Containerfile").read_text(encoding="utf-8")
    lower = cf.lower()
    assert "semaphore" not in lower
    assert "mariadb" not in lower
    assert not re.search(r"(PASSWORD|SECRET|TOKEN)\s*=", cf)
    assert "PRIVATE KEY" not in cf
