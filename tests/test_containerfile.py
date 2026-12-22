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
    # Vendor Quadlets belong under /usr (immutable), not /etc (S9).
    assert "COPY rootfs/usr/share/containers/systemd/ /usr/share/containers/systemd/" in cf
    assert "/etc/containers/systemd/ /etc" not in cf
    assert "COPY rootfs/usr/lib/sysusers.d/ocp-bastion.conf /usr/lib/sysusers.d/ocp-bastion.conf" in cf
    assert "COPY rootfs/usr/lib/tmpfiles.d/ocp-bastion.conf /usr/lib/tmpfiles.d/ocp-bastion.conf" in cf
    assert "COPY rootfs/usr/local/share/ocp-bastion/ /usr/local/share/ocp-bastion/" in cf
    assert "dnf -y clean all" in cf
    assert "bootc container lint" in cf


def test_containerfile_enables_only_host_units(repo_root: Path) -> None:
    cf = (repo_root / "Containerfile").read_text(encoding="utf-8")
    enable_lines = [
        line for line in cf.splitlines() if "systemctl enable" in line and not line.strip().startswith("#")
    ]
    assert enable_lines
    joined = " ".join(enable_lines)
    assert "ocp-bastion-firstboot.service" in joined
    assert "httpd.service" in joined
    # N4: podman.socket exposes the rootful API and nothing uses it.
    assert "podman.socket" not in joined
    for line in enable_lines:
        for forbidden in ("quay", "ocp-metal-ui", "hw-collector", "pxe-services", "ocp-install-runner"):
            assert forbidden not in line, f"Quadlet/runner unit {forbidden} must not be enabled at build time"


def test_containerfile_minimal_packages_and_no_frontend_fetch(repo_root: Path) -> None:
    cf = (repo_root / "Containerfile").read_text(encoding="utf-8")
    assert not cf.startswith("# syntax="), "N2: no remote Dockerfile frontend"
    install = cf.split("dnf -y install", 1)[1].split("dnf -y clean all", 1)[0]
    for pkg in ("dnsmasq", "tftp-server"):
        assert not re.search(rf"^\s+{pkg}\s*\\?$", install, re.MULTILINE), f"N3: host {pkg} unused"
    assert "openssl" in install


def test_containerfile_firewall_and_no_port_80(repo_root: Path) -> None:
    cf = (repo_root / "Containerfile").read_text(encoding="utf-8")
    assert "firewall-offline-cmd --zone=public --add-service=ocp-bastion" in cf
    assert "Listen 80" in cf and "sed -ri" in cf
    listen = (repo_root / "rootfs/usr/local/share/ocp-bastion/httpd/00-ocp-bastion-listen.conf").read_text()
    assert "Listen 443 https" in listen
    assert not re.search(r"^Listen 80", listen, re.MULTILINE)


def test_containerfile_does_not_lock_down_secret_dirs_as_root_only(repo_root: Path) -> None:
    cf = (repo_root / "Containerfile").read_text(encoding="utf-8")
    assert "chmod 0750 /etc/ocp-bastion" not in cf
    assert "install -d -m 0755 -o root -g metal-ui /etc/ocp-bastion/certs" in cf
    assert "install -d -m 0750 -o root -g ocp-bastion-intake /etc/ocp-bastion/tokens" in cf


def test_containerfile_no_secrets_and_no_semaphore_or_mariadb(repo_root: Path) -> None:
    cf = (repo_root / "Containerfile").read_text(encoding="utf-8")
    lower = cf.lower()
    assert "semaphore" not in lower
    assert "mariadb" not in lower
    assert not re.search(r"(PASSWORD|SECRET|TOKEN)\s*=", cf)
    assert "PRIVATE KEY" not in cf
