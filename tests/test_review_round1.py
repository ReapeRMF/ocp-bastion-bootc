"""Regression tests for review REV-58 blockers B1-B4 and should-fix items.

Permissions are checked by actually running init-firstboot-env.sh into a temporary
directory (unprivileged), and by parsing sysusers.d/tmpfiles.d declarations.
"""

from __future__ import annotations

import shutil
import stat
import subprocess
from pathlib import Path

from conftest import ENV_TEMPLATE_DIR, FIRSTBOOT_SCRIPT, parse_systemd_multimap

ROOTFS = "rootfs"


def run_firstboot(tmp_path: Path) -> tuple[Path, Path]:
    target = tmp_path / "etc-ocp-bastion"
    state = tmp_path / "var-ocp-bastion"
    res = subprocess.run(
        [str(FIRSTBOOT_SCRIPT), "--template-dir", str(ENV_TEMPLATE_DIR),
         "--target-dir", str(target), "--state-dir", str(state)],
        capture_output=True, text=True, check=False,
    )
    assert res.returncode == 0, res.stderr
    return target, state


def mode(path: Path) -> int:
    return stat.S_IMODE(path.stat().st_mode)


def tmpfiles_lines(repo_root: Path) -> list[list[str]]:
    text = (repo_root / ROOTFS / "usr/lib/tmpfiles.d/ocp-bastion.conf").read_text()
    return [line.split() for line in text.splitlines() if line.strip() and not line.lstrip().startswith("#")]


# ---------------------------------------------------------------- B1 permissions
def test_b1_firstboot_sets_readable_modes_for_service_users(tmp_path: Path) -> None:
    target, state = run_firstboot(tmp_path)
    assert mode(target) == 0o751
    assert mode(target / "certs") == 0o755
    assert mode(target / "tokens") == 0o750
    assert mode(target / "certs" / "ui.key") == 0o640
    assert mode(target / "certs" / "ui.crt") == 0o644
    assert mode(target / "certs" / "ui-ca.crt") == 0o644
    assert mode(target / "certs" / "ca.key") == 0o600
    assert mode(target / "tokens" / "admin-api.token") == 0o640
    assert mode(target / "tokens" / "discovery-intake.token") == 0o640
    for env in target.glob("*.env"):
        if env.name != "site.env":
            assert mode(env) == 0o600, env.name
    assert mode(state / "quay" / "config" / "config.yaml") == 0o600


def test_b1_tmpfiles_declares_groups_for_secret_paths(repo_root: Path) -> None:
    rows = {(r[0], r[1]): r for r in tmpfiles_lines(repo_root)}
    expect = {
        ("d", "/etc/ocp-bastion"): ("0751", "root", "root"),
        ("d", "/etc/ocp-bastion/certs"): ("0755", "root", "metal-ui"),
        ("d", "/etc/ocp-bastion/tokens"): ("0750", "root", "ocp-bastion-intake"),
        ("z", "/etc/ocp-bastion/certs/ui.key"): ("0640", "root", "metal-ui"),
        ("z", "/etc/ocp-bastion/tokens/admin-api.token"): ("0640", "root", "metal-ui"),
        ("z", "/etc/ocp-bastion/tokens/discovery-intake.token"): ("0640", "root", "ocp-bastion-intake"),
        ("z", "/etc/ocp-bastion/certs/ui-ca.crt"): ("0644", "root", "root"),
    }
    for key, want in expect.items():
        assert key in rows, f"tmpfiles missing {key}"
        assert tuple(rows[key][2:5]) == want, f"{key}: {rows[key]}"


def test_b1_sysusers_groups_and_memberships(repo_root: Path) -> None:
    text = (repo_root / ROOTFS / "usr/lib/sysusers.d/ocp-bastion.conf").read_text()
    lines = [ln.split() for ln in text.splitlines() if ln.strip() and not ln.lstrip().startswith("#")]
    assert ["g", "ocp-bastion-intake", "10003"] in [ln[:3] for ln in lines]
    members = {(ln[1], ln[2]) for ln in lines if ln[0] == "m"}
    assert ("metal-ui", "ocp-bastion-intake") in members
    assert ("hw-collector", "ocp-bastion-intake") in members
    assert ("apache", "metal-ui") in members


def test_b1_containers_join_intake_group(quadlet_dir: Path) -> None:
    for name in ("ocp-metal-ui.container", "hw-collector.container"):
        c = parse_systemd_multimap(quadlet_dir / name)["Container"]
        assert c.get("GroupAdd") == ["10003"], name


def test_b1_firstboot_applies_group_ownership_in_script() -> None:
    text = FIRSTBOOT_SCRIPT.read_text()
    assert "chown " in text and "root:" in text
    for grp in ("metal-ui", "ocp-bastion-intake"):
        assert grp in text


# ---------------------------------------------------------------- B2 TLS / httpd
def test_b2_firstboot_generates_ca_and_server_certs(tmp_path: Path) -> None:
    target, state = run_firstboot(tmp_path)
    certs = target / "certs"
    for f in ("ca.crt", "ca.key", "ui.crt", "ui.key", "ui-ca.crt"):
        assert (certs / f).is_file(), f
    if shutil.which("openssl"):
        v = subprocess.run(["openssl", "verify", "-CAfile", str(certs / "ui-ca.crt"), str(certs / "ui.crt")],
                           capture_output=True, text=True, check=False)
        assert v.returncode == 0, v.stdout + v.stderr
        san = subprocess.run(["openssl", "x509", "-in", str(certs / "ui.crt"), "-noout", "-ext", "subjectAltName"],
                             capture_output=True, text=True, check=False).stdout
        assert "DNS:bastion.example.internal" in san
    assert (state / "quay" / "config" / "ssl.cert").is_file()
    assert (state / "quay" / "config" / "ssl.key").is_file()


def test_b2_firstboot_is_idempotent_for_certs(tmp_path: Path) -> None:
    target, state = run_firstboot(tmp_path)
    before = (target / "certs" / "ui.crt").read_bytes()
    res = _rerun(target, state)
    assert res.returncode == 0, res.stderr
    assert (target / "certs" / "ui.crt").read_bytes() == before


def test_b2_httpd_waits_for_certs_and_firstboot_runs_before_httpd(repo_root: Path) -> None:
    dropin = parse_systemd_multimap(
        repo_root / ROOTFS / "usr/lib/systemd/system/httpd.service.d/10-ocp-bastion-certs.conf")
    conds = dropin["Unit"].get("ConditionPathExists", [])
    assert "/etc/ocp-bastion/certs/ui.crt" in conds
    assert "/etc/ocp-bastion/certs/ui.key" in conds
    assert "ocp-bastion-firstboot.service" in " ".join(dropin["Unit"].get("After", []))
    fb = parse_systemd_multimap(repo_root / ROOTFS / "usr/lib/systemd/system/ocp-bastion-firstboot.service")
    assert "httpd.service" in " ".join(fb["Unit"].get("Before", []))
    assert fb["Service"]["Type"] == ["oneshot"]


def test_b2_ui_and_collector_gated_on_tls_and_tokens(quadlet_dir: Path) -> None:
    ui = parse_systemd_multimap(quadlet_dir / "ocp-metal-ui.container")["Unit"]["ConditionPathExists"]
    assert "/etc/ocp-bastion/certs/ui.key" in ui
    col = parse_systemd_multimap(quadlet_dir / "hw-collector.container")["Unit"]["ConditionPathExists"]
    assert "/etc/ocp-bastion/certs/ui-ca.crt" in col
    assert "/etc/ocp-bastion/tokens/discovery-intake.token" in col


def _bind_sources(quadlet_dir: Path) -> list[tuple[str, str]]:
    out = []
    for path in sorted(quadlet_dir.glob("*.container")):
        for vol in parse_systemd_multimap(path)["Container"].get("Volume", []):
            src = vol.split(":", 1)[0]
            if src.startswith("/"):
                out.append((path.name, src))
    return out


def test_every_bind_mount_source_is_shipped_or_created_at_first_boot(
    quadlet_dir: Path, repo_root: Path, tmp_path: Path
) -> None:
    target, state = run_firstboot(tmp_path)
    declared = {r[1] for r in tmpfiles_lines(repo_root) if r[0] == "d"}
    missing = []
    for unit, src in _bind_sources(quadlet_dir):
        if src.startswith("/etc/ocp-bastion"):
            local = target / Path(src).relative_to("/etc/ocp-bastion")
            ok = local.exists() or src in declared or (repo_root / ROOTFS / src.lstrip("/")).exists()
            # pxe.conf is intentionally absent until the operator configures PXE; the unit is gated on it.
            if src == "/etc/ocp-bastion/pxe":
                ok = True
        elif src.startswith("/var/lib/ocp-bastion"):
            ok = (state / Path(src).relative_to("/var/lib/ocp-bastion")).exists()
        else:
            ok = src in declared
        if not ok:
            missing.append(f"{unit}: {src}")
    assert not missing, "bind sources neither shipped nor created: " + ", ".join(missing)


# ---------------------------------------------------------------- B3 runner workspace
def test_b3_ui_mounts_runner_workspace(quadlet_dir: Path, env_template_dir: Path) -> None:
    vols = parse_systemd_multimap(quadlet_dir / "ocp-metal-ui.container")["Container"]["Volume"]
    assert "/var/lib/ocp-metal-ui/ansible-workspace:/ansible:z" in vols
    assert "ANSIBLE_WORKING_DIR=/ansible" in (env_template_dir / "metal-ui.env.example").read_text()


def test_b3_runner_units_and_workspace_layout(repo_root: Path) -> None:
    sysd = repo_root / ROOTFS / "usr/lib/systemd/system"
    path_unit = parse_systemd_multimap(sysd / "ocp-install-runner.path")
    assert path_unit["Path"]["PathChanged"] == ["/var/lib/ocp-metal-ui/ansible-workspace/ocp-install-requests"]
    assert path_unit["Path"]["Unit"] == ["ocp-install-runner.service"]
    svc = parse_systemd_multimap(sysd / "ocp-install-runner.service")
    assert svc["Service"]["ExecStart"] == ["/usr/local/sbin/ocp-install-runner"]
    assert "Install" not in svc, "runner service is started by the path unit or an operator only"
    assert "/usr/local/sbin/ocp-install-runner" in svc["Unit"]["ConditionPathExists"]
    assert "OCP_INSTALL_ENABLED=0" in (repo_root / ROOTFS / "etc/sysconfig/ocp-install-runner").read_text()
    declared = {r[1] for r in tmpfiles_lines(repo_root) if r[0] == "d"}
    for d in (
        "/var/lib/ocp-metal-ui/ansible-workspace",
        "/var/lib/ocp-metal-ui/ansible-workspace/ocp-install-requests",
        "/var/lib/ocp-metal-ui/ansible-workspace/ocp-install-runner/status",
        "/var/lib/ocp-metal-ui/ansible-workspace/ocp-install-runner/logs",
    ):
        assert d in declared, d
    cf = (repo_root / "Containerfile").read_text()
    enabled = [ln for ln in cf.splitlines() if "systemctl enable" in ln and not ln.strip().startswith("#")]
    assert all("ocp-install-runner" not in ln for ln in enabled)


# ---------------------------------------------------------------- B4 PXE gating
def test_b4_pxe_requires_active_config_and_ships_no_active_config(quadlet_dir: Path, repo_root: Path) -> None:
    pxe = parse_systemd_multimap(quadlet_dir / "pxe-services.container")
    assert "/etc/ocp-bastion/pxe/pxe.conf" in pxe["Unit"]["ConditionPathExists"]
    assert "/etc/ocp-bastion/pxe:/etc/dnsmasq.d:ro,z" in pxe["Container"]["Volume"]
    pxe_dir = repo_root / ROOTFS / "etc/ocp-bastion/pxe"
    assert (pxe_dir / "pxe.conf.example").is_file()
    assert not list(pxe_dir.glob("*.conf")), "no active dnsmasq config may ship in the image"
    assert not (repo_root / ROOTFS / "etc/ocp-bastion/dnsmasq").exists()


# ---------------------------------------------------------------- S1/S2/S3
def test_s1_quay_config_rendered_with_generated_passwords(tmp_path: Path, quadlet_dir: Path) -> None:
    target, state = run_firstboot(tmp_path)
    cfg = (state / "quay" / "config" / "config.yaml").read_text()
    db_pw = [ln.split("=", 1)[1] for ln in (target / "quay-postgres.env").read_text().splitlines()
             if ln.startswith("POSTGRESQL_PASSWORD=")][0]
    vk_pw = [ln.split("=", 1)[1] for ln in (target / "quay-valkey.env").read_text().splitlines()
             if ln.startswith("VALKEY_PASSWORD=")][0]
    assert f"postgresql://quay:{db_pw}@quay-postgres:5432/quay" in cfg
    assert f"password: {vk_pw}" in cfg
    assert "REPLACE_WITH" not in cfg
    assert f"requirepass {vk_pw}" in (target / "valkey" / "valkey.conf").read_text()
    quay = parse_systemd_multimap(quadlet_dir / "quay.container")
    assert any(v.startswith("/var/lib/ocp-bastion/quay/config:/conf/stack") for v in quay["Container"]["Volume"])
    assert "/var/lib/ocp-bastion/quay/config/config.yaml" in quay["Unit"]["ConditionPathExists"]


def test_n5_valkey_password_not_on_command_line(quadlet_dir: Path) -> None:
    raw = (quadlet_dir / "quay-valkey.container").read_text()
    assert "--requirepass" not in raw and " -a " not in raw
    assert "Exec=valkey-server /etc/valkey/valkey.conf" in raw


def test_s2_collector_uses_tmpfiles_prepared_directory(quadlet_dir: Path, repo_root: Path) -> None:
    vols = parse_systemd_multimap(quadlet_dir / "hw-collector.container")["Container"]["Volume"]
    assert "/var/lib/hardware-inventory:/var/lib/hardware-inventory:Z" in vols
    rows = {(r[0], r[1]): r for r in tmpfiles_lines(repo_root)}
    assert tuple(rows[("d", "/var/lib/hardware-inventory")][2:5]) == ("0750", "hw-collector", "hw-collector")


def test_s3_shared_paths_use_shared_selinux_label(quadlet_dir: Path) -> None:
    consumers: dict[str, set[str]] = {}
    for unit, src in _bind_sources(quadlet_dir):
        consumers.setdefault(src, set()).add(unit)
    shared = {s for s, u in consumers.items() if len(u) > 1} | {
        "/etc/ocp-bastion/certs", "/etc/ocp-bastion/tokens", "/etc/ocp-bastion/pxe", "/var/lib/tftpboot",
        "/var/lib/ocp-metal-ui/ansible-workspace",
    }
    for path in quadlet_dir.glob("*.container"):
        for vol in parse_systemd_multimap(path)["Container"].get("Volume", []):
            parts = vol.split(":")
            if parts[0] in shared and len(parts) >= 3:
                opts = parts[2].split(",")
                assert "Z" not in opts, f"{path.name}: {vol} is shared and must not use private :Z"
                assert "z" in opts, f"{path.name}: {vol} should use shared :z"


# ---------------------------------------------------------------- S6 desync
def _pw_db(target: Path) -> str:
    return [ln.split("=", 1)[1] for ln in (target / "metal-ui-db.env").read_text().splitlines()
            if ln.startswith("POSTGRESQL_PASSWORD=")][0]


def _pw_ui(target: Path) -> str:
    url = [ln.split("=", 1)[1] for ln in (target / "metal-ui.env").read_text().splitlines()
           if ln.startswith("DATABASE_URL=")][0]
    return url.split("://", 1)[1].split("@", 1)[0].split(":", 1)[1]


def _rerun(target: Path, state: Path) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        [str(FIRSTBOOT_SCRIPT), "--template-dir", str(ENV_TEMPLATE_DIR),
         "--target-dir", str(target), "--state-dir", str(state)],
        capture_output=True, text=True, check=False)


def test_s6_missing_db_env_reuses_password_from_existing_ui_env(tmp_path: Path) -> None:
    target, state = run_firstboot(tmp_path)
    ui_pw = _pw_ui(target)
    (target / "metal-ui-db.env").unlink()
    res = _rerun(target, state)
    assert res.returncode == 0, res.stderr
    assert _pw_db(target) == ui_pw


def test_s6_missing_ui_env_reuses_password_from_existing_db_env(tmp_path: Path) -> None:
    target, state = run_firstboot(tmp_path)
    db_pw = _pw_db(target)
    (target / "metal-ui.env").unlink()
    assert _rerun(target, state).returncode == 0
    assert _pw_ui(target) == db_pw


def test_s6_mismatched_passwords_fail_loudly(tmp_path: Path) -> None:
    target, state = run_firstboot(tmp_path)
    db = target / "metal-ui-db.env"
    db.write_text(db.read_text().replace(f"POSTGRESQL_PASSWORD={_pw_db(target)}", "POSTGRESQL_PASSWORD=different"))
    res = _rerun(target, state)
    assert res.returncode != 0
    assert "does not match" in res.stderr


# ---------------------------------------------------------------- docs honesty (B5)
def test_b5_readme_states_unbuilt_unbooted_and_has_no_signed_claim(repo_root: Path) -> None:
    readme = (repo_root / "README.md").read_text()
    assert "not been built or booted" in readme
    assert "untested" in readme.lower()
    assert "signed OCI" not in readme
    assert "Troubleshooting" in readme
