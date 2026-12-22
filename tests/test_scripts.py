"""Syntax, shellcheck, dry-run, and first-boot helper tests for shell scripts."""

from __future__ import annotations

import re
import shutil
import stat
import subprocess
from pathlib import Path
import pytest


def _all_scripts(repo_root: Path) -> list[Path]:
    return sorted(
        list((repo_root / "scripts").glob("*.sh"))
        + list((repo_root / "rootfs" / "usr" / "local" / "share" / "ocp-bastion" / "scripts").glob("*.sh"))
    )


def test_options_without_value_give_usage_error(repo_root: Path) -> None:
    for rel, opt in (
        ("scripts/build-image.sh", "--tag"),
        ("scripts/build-disk.sh", "--pull"),
        ("scripts/bundle-offline.sh", "--output-dir"),
        ("rootfs/usr/local/share/ocp-bastion/scripts/init-firstboot-env.sh", "--target-dir"),
    ):
        res = subprocess.run([str(repo_root / rel), opt], capture_output=True, text=True, check=False)
        assert res.returncode == 2, rel
        assert "requires a value" in res.stderr, rel
        assert "unbound variable" not in res.stderr


def test_build_disk_is_offline_safe_and_pinned(repo_root: Path) -> None:
    text = (repo_root / "scripts" / "build-disk.sh").read_text()
    assert "--pull=newer" not in text
    assert not re.search(r"bootc-image-builder:latest|ocp-bastion-bootc:latest", text)
    res = subprocess.run([str(repo_root / "scripts" / "build-disk.sh"), "--dry-run", "--pull", "never"],
                         capture_output=True, text=True, check=False)
    assert res.returncode == 0 and "--pull=never" in res.stdout


def test_bundle_loader_restores_exact_image_names(repo_root: Path) -> None:
    text = (repo_root / "scripts" / "bundle-offline.sh").read_text()
    assert "images.tsv" in text
    assert "containers-storage:" + "$" + "{name}" in text
    assert "podman image exists" in text
    assert "bootc switch --transport containers-storage" in text


def test_scripts_pass_bash_n_and_strict_mode(repo_root: Path) -> None:
    scripts = _all_scripts(repo_root)
    assert len(scripts) == 4
    for script in scripts:
        text = script.read_text(encoding="utf-8")
        assert text.startswith("#!/usr/bin/env bash\n"), f"{script.name} missing bash shebang"
        assert "set -euo pipefail" in text, f"{script.name} missing strict mode"
        res = subprocess.run(["bash", "-n", str(script)], capture_output=True, text=True, check=False)
        assert res.returncode == 0, f"bash -n failed on {script.name}: {res.stderr}"


def test_scripts_pass_shellcheck(repo_root: Path) -> None:
    shellcheck = shutil.which("shellcheck")
    if shellcheck is None:
        pytest.skip("shellcheck not installed")
    for script in _all_scripts(repo_root):
        res = subprocess.run([shellcheck, str(script)], capture_output=True, text=True, check=False)
        assert res.returncode == 0, f"shellcheck failed on {script.name}:\n{res.stdout}\n{res.stderr}"


def test_build_image_dry_run(repo_root: Path) -> None:
    script = repo_root / "scripts" / "build-image.sh"
    res = subprocess.run([str(script), "--dry-run"], capture_output=True, text=True, check=False)
    assert res.returncode == 0, res.stderr
    assert "quay.io/centos-bootc/centos-bootc:stream9" in res.stdout

    res_rhel = subprocess.run([str(script), "--rhel", "--dry-run"], capture_output=True, text=True, check=False)
    assert res_rhel.returncode == 0, res_rhel.stderr
    assert "registry.redhat.io/rhel9/rhel-bootc:9.5" in res_rhel.stdout


@pytest.mark.parametrize("disk_type,expected_cfg", [
    ("iso", "config.toml"),
    ("qcow2", "config.toml"),
    ("raw", "config-usb.toml"),
])
def test_build_disk_dry_run(repo_root: Path, disk_type: str, expected_cfg: str) -> None:
    script = repo_root / "scripts" / "build-disk.sh"
    res = subprocess.run(
        [str(script), "--type", disk_type, "--dry-run"],
        capture_output=True,
        text=True,
        check=False,
    )
    assert res.returncode == 0, res.stderr
    assert f"--type {disk_type}" in res.stdout
    assert expected_cfg in res.stdout


def test_bundle_offline_dry_run(repo_root: Path) -> None:
    script = repo_root / "scripts" / "bundle-offline.sh"
    res = subprocess.run([str(script), "--dry-run"], capture_output=True, text=True, check=False)
    assert res.returncode == 0, res.stderr
    assert "bastion.oci.tar" in res.stdout
    assert "quay.io/projectquay/quay:v3.13.0" in res.stdout
    assert "localhost/ocp-bastion/ocp-metal-ui:1.0.0" in res.stdout


def test_init_firstboot_env_idempotent(repo_root: Path, tmp_path: Path) -> None:
    script = repo_root / "rootfs" / "usr" / "local" / "share" / "ocp-bastion" / "scripts" / "init-firstboot-env.sh"
    tpl_dir = repo_root / "rootfs" / "usr" / "local" / "share" / "ocp-bastion" / "env-templates"
    target = tmp_path / "ocp-bastion"
    state = tmp_path / "state"
    extra = ["--state-dir", str(state)]

    # Dry run first
    dry = subprocess.run(
        [str(script), "--target-dir", str(target), "--template-dir", str(tpl_dir), "--dry-run"],
        capture_output=True,
        text=True,
        check=False,
    )
    assert dry.returncode == 0, dry.stderr
    assert not target.exists()

    # First real run
    run1 = subprocess.run(
        [str(script), "--target-dir", str(target), "--template-dir", str(tpl_dir)] + extra,
        capture_output=True,
        text=True,
        check=False,
    )
    assert run1.returncode == 0, run1.stderr

    db_env = (target / "metal-ui-db.env").read_text(encoding="utf-8")
    ui_env = (target / "metal-ui.env").read_text(encoding="utf-8")
    assert "REPLACE_WITH_" not in db_env
    assert "REPLACE_WITH_" not in ui_env

    # Extract DB password and confirm metal-ui.env uses the exact same one
    db_pw = [line.split("=", 1)[1] for line in db_env.splitlines() if line.startswith("POSTGRESQL_PASSWORD=")][0]
    assert f"postgresql://ocp_metal_ui:{db_pw}@127.0.0.1:5433/ocp_metal_ui" in ui_env

    # Verify strict file permissions
    assert stat.S_IMODE((target / "metal-ui.env").stat().st_mode) == 0o600
    assert stat.S_IMODE((target / "tokens" / "discovery-intake.token").stat().st_mode) == 0o640

    # Second run must be idempotent (existing files untouched)
    run2 = subprocess.run(
        [str(script), "--target-dir", str(target), "--template-dir", str(tpl_dir)] + extra,
        capture_output=True,
        text=True,
        check=False,
    )
    assert run2.returncode == 0, run2.stderr
    assert (target / "metal-ui.env").read_text(encoding="utf-8") == ui_env
