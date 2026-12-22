"""Comprehensive validation for Podman Quadlets (.network, .volume, .container)."""

from __future__ import annotations

import re
from pathlib import Path
import pytest

from conftest import assert_configparser_valid, parse_systemd_multimap

EXPECTED_NETWORKS = {"ocp-bastion.network"}
EXPECTED_VOLUMES = {
    "quay-postgres-data.volume",
    "quay-storage.volume",
    "quay-config.volume",
    "ocp-metal-ui-db-data.volume",
    "hw-collector-data.volume",
}
EXPECTED_CONTAINERS = {
    "quay-postgres.container",
    "quay-valkey.container",
    "quay.container",
    "ocp-metal-ui-db.container",
    "ocp-metal-ui.container",
    "hw-collector.container",
    "pxe-services.container",
}


def test_expected_quadlet_files_present(quadlet_dir: Path) -> None:
    actual_networks = {p.name for p in quadlet_dir.glob("*.network")}
    actual_volumes = {p.name for p in quadlet_dir.glob("*.volume")}
    actual_containers = {p.name for p in quadlet_dir.glob("*.container")}

    assert actual_networks == EXPECTED_NETWORKS
    assert actual_volumes == EXPECTED_VOLUMES
    assert actual_containers == EXPECTED_CONTAINERS


def test_all_quadlets_parse_with_configparser(quadlet_dir: Path) -> None:
    files = list(quadlet_dir.glob("*.network")) + list(quadlet_dir.glob("*.volume")) + list(quadlet_dir.glob("*.container"))
    assert files
    for path in files:
        parser = assert_configparser_valid(path)
        assert "Unit" in parser.sections(), f"{path.name} missing [Unit] section"


@pytest.mark.parametrize("filename", sorted(EXPECTED_CONTAINERS))
def test_container_quadlet_required_sections_and_airgap_hardening(
    quadlet_dir: Path, filename: str
) -> None:
    path = quadlet_dir / filename
    data = parse_systemd_multimap(path)

    for section in ("Unit", "Container", "Service", "Install"):
        assert section in data, f"{filename} missing [{section}]"

    container = data["Container"]
    assert container.get("Pull") == ["never"], f"{filename} must set Pull=never for air-gapped operation"
    assert container.get("NoNewPrivileges") == ["true"], f"{filename} must set NoNewPrivileges=true"
    assert container.get("HealthCmd"), f"{filename} must define HealthCmd="

    images = container.get("Image", [])
    assert len(images) == 1, f"{filename} must define exactly one Image="
    assert not images[0].endswith(":latest"), f"{filename} must pin Image= tag/digest, not :latest"

    # Ensure zero hardcoded secrets in Quadlet files
    raw = path.read_text(encoding="utf-8")
    assert not re.search(
        r"^Environment=.*(PASSWORD|SECRET|TOKEN|DATABASE_URL)=", raw, re.MULTILINE | re.IGNORECASE
    ), f"{filename} must not hardcode credentials in Environment="


def test_quadlet_cross_references_are_consistent(quadlet_dir: Path) -> None:
    existing_networks = {p.name for p in quadlet_dir.glob("*.network")}
    existing_volumes = {p.name for p in quadlet_dir.glob("*.volume")}
    existing_services = {f"{p.stem}.service" for p in quadlet_dir.glob("*.container")} | {
        f"{p.stem}-network.service" for p in quadlet_dir.glob("*.network")
    }

    published_host_ports: dict[str, str] = {}

    for path in sorted(quadlet_dir.glob("*.container")):
        data = parse_systemd_multimap(path)
        container = data["Container"]
        unit = data["Unit"]

        for net in container.get("Network", []):
            if net.endswith(".network"):
                assert net in existing_networks, f"{path.name} references unknown network {net}"

        for vol in container.get("Volume", []):
            src = vol.split(":", 1)[0]
            if src.endswith(".volume"):
                assert src in existing_volumes, f"{path.name} references unknown volume {src}"

        for dep_key in ("After", "Requires", "Wants"):
            for entry in unit.get(dep_key, []):
                for token in entry.split():
                    if token.endswith(".service") and not token.startswith("systemd-"):
                        assert token in existing_services, (
                            f"{path.name} {dep_key}= references unknown service {token}"
                        )

        for port in container.get("PublishPort", []):
            parts = port.split(":")
            host_key = ":".join(parts[:-1]) if len(parts) >= 2 else parts[0]
            assert host_key not in published_host_ports, (
                f"Port collision on {host_key} between {published_host_ports[host_key]} and {path.name}"
            )
            published_host_ports[host_key] = path.name


def test_unified_postgres_architecture_alignment(
    quadlet_dir: Path, env_template_dir: Path
) -> None:
    db = parse_systemd_multimap(quadlet_dir / "ocp-metal-ui-db.container")
    ui = parse_systemd_multimap(quadlet_dir / "ocp-metal-ui.container")
    collector = parse_systemd_multimap(quadlet_dir / "hw-collector.container")

    # ocp-metal-ui-db binds loopback 127.0.0.1:5433 -> 5432
    assert "127.0.0.1:5433:5432" in db["Container"].get("PublishPort", [])

    # ocp-metal-ui depends on ocp-metal-ui-db and loads metal-ui.env
    ui_after = " ".join(ui["Unit"].get("After", []))
    ui_requires = " ".join(ui["Unit"].get("Requires", []))
    assert "ocp-metal-ui-db.service" in ui_after
    assert "ocp-metal-ui-db.service" in ui_requires
    assert "-/etc/ocp-bastion/metal-ui.env" in ui["Container"].get("EnvironmentFile", [])

    # metal-ui.env.example wires DATABASE_URL to 127.0.0.1:5433/ocp_metal_ui
    ui_env = (env_template_dir / "metal-ui.env.example").read_text(encoding="utf-8")
    assert "@127.0.0.1:5433/ocp_metal_ui" in ui_env
    assert "REPLACE_WITH_STRONG_METAL_UI_DB_PASSWORD" in ui_env

    # hw-collector operates standalone (Wants, not Requires) and never gets DB credentials
    collector_requires = " ".join(collector["Unit"].get("Requires", []))
    collector_wants = " ".join(collector["Unit"].get("Wants", []))
    assert "ocp-metal-ui.service" not in collector_requires
    assert "ocp-metal-ui.service" in collector_wants

    collector_env = (env_template_dir / "hw-collector.env.example").read_text(encoding="utf-8")
    assert "DATABASE_URL" not in collector_env
    assert "POSTGRES" not in collector_env
    assert "/api/v1/inspections" in collector_env


def test_no_semaphore_or_mariadb_units(quadlet_dir: Path) -> None:
    for path in quadlet_dir.iterdir():
        text = path.read_text(encoding="utf-8").lower()
        assert "semaphore" not in path.name.lower() and "semaphore" not in text
        assert "mariadb" not in path.name.lower() and "mariadb" not in text
