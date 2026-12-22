# ocp-bastion-bootc — Image Mode (bootc) Air-Gapped OpenShift Bastion

A clean, self-contained, public-safe prototype of an immutable **Image Mode for RHEL (`bootc`)** air-gapped OpenShift bastion host with declarative **Podman Quadlets**.

> **Public-safe prototype:** All addresses use RFC 5737 documentation space (`192.0.2.0/24`), hostnames use `example.internal`, and all credentials/keys are explicit `REPLACE_WITH_...` placeholders. **Zero secrets** are baked into the image.

---

## Why Image Mode (`bootc`) + Quadlets?

Traditional air-gapped bastions rely on long Kickstart files plus multi-role Ansible runs to mutate a live OS. Over time, imperative changes cause configuration drift, partial upgrades, and painful rebuilds.

With **Image Mode (`bootc`)** and **Podman Quadlets**:
- **Immutable OS layer:** Host packages, firewalld service definitions, `sysusers.d`, `tmpfiles.d`, and Quadlet unit files are built once into a signed OCI container image (`Containerfile`).
- **Atomic upgrades & instant rollbacks:** Updating the bastion is a single `bootc upgrade` (or offline `bootc switch`) against a local registry; if anything breaks, `bootc rollback` restores the previous bootable deployment cleanly while preserving `/var` data.
- **Declarative services:** `/etc/containers/systemd/*.container`, `*.network`, and `*.volume` are translated by `podman-system-generator` into native systemd units at boot — with `Pull=never` for strict air-gap safety.
- **Unified PostgreSQL pipeline:** Aligns 100% with the unified `ocp-metal-ui-db` PostgreSQL (`127.0.0.1:5433`) architecture — **zero Semaphore, zero MariaDB**.

---

## Architecture

```text
                     Air-Gapped Provisioning Network (192.0.2.0/24)
                                           |
                       +-------------------+-------------------+
                       |      Bastion Host (192.0.2.10)        |
                       |   Immutable bootc OS + Quadlets       |
                       |                                       |
  PXE / DNS / DHCP --->| [pxe-services.container] (host net)   |
  UDP 67/69, 53        |   dnsmasq + /var/lib/tftpboot         |
                       |                                       |
  IPA Discovery ------>| [hw-collector.container] (:5000)      |
  POST /api/inventory  |   writes /var/lib/hardware-inventory  |
                       |   optional HTTPS forward (Bearer tok) |
                       |                  |                    |
                       |                  v                    |
  Operator HTTPS ----->| [httpd TLS proxy] (:443)              |
                       |        |                              |
                       |        v                              |
                       | [ocp-metal-ui.container] (host net)   |
                       |   127.0.0.1:9443, uid 10001           |
                       |   ONLY holder of DATABASE_URL         |
                       |        |                              |
                       |        v  127.0.0.1:5433              |
                       | [ocp-metal-ui-db.container]           |
                       |   PostgreSQL 15 (ocp_metal_ui)        |
                       |   nodes, discovery, jobs, logs        |
                       |                                       |
  OCP Nodes Pull ----->| [quay.container] (:8443)              |
  Mirror Registry      |   + [quay-postgres.container]         |
                       |   + [quay-valkey.container]           |
                       |   (isolated on ocp-bastion.network)   |
                       +---------------------------------------+
```

### Ownership & Security Boundaries
- **Single DB credential holder:** Only `ocp-metal-ui` receives `DATABASE_URL` (from `/etc/ocp-bastion/metal-ui.env`, mode `0600`). `hw-collector` never holds DB credentials.
- **Standalone discovery:** `hw-collector.container` uses `Wants=ocp-metal-ui.service` (not `Requires=`) so local JSON collection under `/var/lib/hardware-inventory` continues even if `ocp-metal-ui` is down.
- **Air-gap safe:** Every `.container` Quadlet specifies `Pull=never` so systemd never attempts outbound registry pulls in a disconnected enclave.
- **Hardened containers:** `NoNewPrivileges=true` on all containers, `ReadOnly=true` with scoped `Tmpfs=` where supported, unprivileged UIDs (`10001` / `10002`), and minimal capabilities (`DropCapability=ALL` + `NET_ADMIN NET_BIND_SERVICE NET_RAW`) on `pxe-services`.

---

## Swapping CentOS Stream 9 -> RHEL 9 Image Mode

The `Containerfile` defaults to `quay.io/centos-bootc/centos-bootc:stream9` so anyone can build and test without Red Hat registry credentials. To build on **RHEL 9 Image Mode**:

```bash
podman login registry.redhat.io
./scripts/build-image.sh --rhel --tag localhost/ocp-bastion-bootc:9.5
# Or explicitly:
make build-image BASE_IMAGE=registry.redhat.io/rhel9/rhel-bootc:9.5
```

---

## Build & Offline Workflow

1. **Validate locally (no root or registry required):**
   ```bash
   make lint
   make test
   ```
2. **Build the `bootc` OCI image (connected build host):**
   ```bash
   make build-image
   ```
3. **Generate bootable media via `bootc-image-builder`:**
   - Replace the placeholder SSH public key in `bib/config.toml` or `bib/config-usb.toml` first.
   ```bash
   make build-iso    # Installer ISO (bib/config.toml)
   make build-qcow2  # Virtual machine disk (bib/config.toml)
   make build-raw    # Portable USB / bare-metal raw disk (bib/config-usb.toml)
   ```
4. **Create the air-gapped offline OCI transfer bundle:**
   ```bash
   make bundle-offline
   ```
   Transfer `output/offline-bundle/` across the air gap and run `./load-bundle.sh` on the bastion to verify `SHA256SUMS` and load all images into local Podman storage.

---

## First-Boot Secrets Injection

No secrets are baked into the image. On first boot:
1. Copy or generate runtime environment files and bearer tokens under `/etc/ocp-bastion/`:
   ```bash
   sudo /usr/local/share/ocp-bastion/scripts/init-firstboot-env.sh
   ```
   Templates live in `/usr/local/share/ocp-bastion/env-templates/*.env.example`.
2. Place TLS certificates (`ui.crt`, `ui.key`, `ui-ca.crt`) in `/etc/ocp-bastion/certs/` and copy `/etc/ocp-bastion/dnsmasq/pxe.conf.example` to `pxe.conf` with your site subnet.
3. Reload systemd and start the Quadlet units:
   ```bash
   sudo systemctl daemon-reload
   sudo systemctl restart quay-postgres quay-valkey quay ocp-metal-ui-db ocp-metal-ui hw-collector pxe-services
   ```

---

## Atomic Upgrades & Rollbacks

When a new bastion image is mirrored into the local air-gapped registry:

```bash
sudo bootc upgrade          # Stages the new immutable OS image alongside the current one
sudo systemctl reboot       # Boots into the new deployment; /var volumes remain intact
sudo bootc status           # Inspect active and rollback deployments
sudo bootc rollback         # Instant atomic revert if an upgrade misbehaves
```

---

## Repository Layout

- `Containerfile` — Parameterized `bootc` image definition (`stream9` default, RHEL 9 swap documented)
- `rootfs/etc/containers/systemd/` — Declarative Podman Quadlets (`.network`, `.volume`, `.container`)
- `rootfs/usr/lib/{sysusers.d,tmpfiles.d}/` — Image Mode-safe system users and mutable `/var` layout
- `rootfs/usr/local/share/ocp-bastion/` — Env templates, `httpd` proxy config, and first-boot initializer
- `bib/config.toml`, `bib/config-usb.toml` — `bootc-image-builder` configs for ISO/QCOW2 and raw USB
- `scripts/` — Strict-mode build and offline bundling scripts (all support `--dry-run`)
- `tests/` — Comprehensive `pytest` validation suite
