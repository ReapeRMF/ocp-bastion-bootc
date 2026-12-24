# ocp-bastion-bootc — Image Mode (bootc) Air-Gapped OpenShift Bastion

A self-contained, public-safe prototype of an immutable **Image Mode for RHEL (`bootc`)** air-gapped OpenShift bastion host with declarative **Podman Quadlets**.

> **Public-safe prototype:** All addresses use RFC 5737 documentation space (`192.0.2.0/24`), hostnames use `example.internal`, and all credentials/keys are generated on the bastion at first boot or shown as explicit `REPLACE_WITH_...` placeholders. **Zero secrets** are baked into the image.

## New to Git or Linux? Start here

You do not need to know Git, and you do not need to be a Linux expert, to look at and check this project. Follow these steps in order.

### Step 1: Download the files

**Without Git (easiest):**
1. On this GitHub page, click the green **Code** button near the top right of the file list.
2. Click **Download ZIP**.
3. Unzip the file on your computer or on the Linux bastion host. On Linux, open a terminal in the folder where the ZIP was saved and run:
   ```bash
   unzip ocp-bastion-bootc-main.zip && cd ocp-bastion-bootc-main
   ```

**With Git (optional):**
```bash
git clone https://github.com/ReapeRMF/ocp-bastion-bootc.git
cd ocp-bastion-bootc
```

### Step 2: Check what you need

- To **check** the files (`make test`): any Linux machine with `make`, `python3`, `pytest`, `shellcheck`, and `openssl`. Nothing is built or changed on the machine.
- To **build** the bastion image: a **RHEL 9 or CentOS Stream 9** host (or a close relative) with `podman`, `skopeo`, and `bootc` installed, plus internet access to download base images. Building disk images also needs `bootc-image-builder`, which `scripts/build-disk.sh` runs as a container.
- Install the Python test tools if missing, for example: `python3 -m pip install --user pytest`.

**Working iLO or not, both paths work.** The pipeline can boot cluster nodes automatically through working iLO/iDRAC Redfish BMCs.
Without them, leave the BMC fields blank and boot the nodes through PXE/iPXE or a USB stick written from `agent.x86_64.iso` (see the [Field Handbook](https://github.com/ReapeRMF/ocp-airgap/blob/v1.0.0/docs/FIELD_HANDBOOK.md#no-working-ilo--idrac-manual--pxe-only-path)).

### Step 3: Review the placeholders

Nothing secret is stored in this repo. Look at these files and replace example values with your own **only on the machine where you build**, never by committing real secrets back to GitHub:
- `bib/config.toml` and `bib/config-usb.toml`: replace the placeholder SSH public key for the `example-admin` user.
- `rootfs/usr/local/share/ocp-bastion/env-templates/site.env.example`: the example bastion name and address (`bastion.example.internal`, `192.0.2.10`).
- The other `*.env.example` templates use `REPLACE_WITH_...` placeholders. On the bastion, `ocp-bastion-firstboot.service` fills them with random values automatically.

### Step 4: Run the checks

```bash
make lint
make test
```

All tests should pass. They check the files are consistent and safe; they do **not** prove the bastion boots (see the status notice above).

### Step 5: Build (on a podman/bootc-capable RHEL 9 / CentOS Stream 9 host)

```bash
make build-image     # build the bootc bastion image (add BASE_IMAGE=registry.redhat.io/rhel9/rhel-bootc:9.5 for RHEL 9)
make build-qcow2     # optional: build a VM disk image to test booting
```

Preview any build command without running it by calling the script directly with `--dry-run`, for example `./scripts/build-image.sh --dry-run`. See **Build & Offline Workflow** below for ISO/raw images and the offline bundle.

---

## How these repos fit together

| Repository | What it does |
| --- | --- |
| [ReapeRMF/btb-public](https://github.com/ReapeRMF/btb-public) | Public, sanitized bastion/builder Ansible automation (site-overlay architecture): builds the offline bastion media and runs the OpenShift installer roles. |
| [ReapeRMF/ocp-airgap](https://github.com/ReapeRMF/ocp-airgap) | PXE discovery, hardware collector, preflight/status (`reapermf.ocp_discovery` Ansible collection) and the beginner Field Handbook (`docs/FIELD_HANDBOOK.md`) |
| [ReapeRMF/ocp-metal-ui](https://github.com/ReapeRMF/ocp-metal-ui) | Web UI and PostgreSQL single source of truth for discovered hardware and install jobs |
| [ReapeRMF/ocp-bastion-bootc](https://github.com/ReapeRMF/ocp-bastion-bootc) | **This repo:** Image Mode (`bootc`) + Podman Quadlets air-gapped bastion prototype |
| [ReapeRMF/ocp-virtual-metal-lab](https://github.com/ReapeRMF/ocp-virtual-metal-lab) | Virtual Bare-Metal Lab-in-a-Box (QEMU/KVM + `sushy-tools` Redfish + isolated PXE bridge) for testing without physical servers |

---

## Status: unbuilt and unbooted prototype

- This prototype has **not been built or booted**. Neither the bootc image, nor an ISO/QCOW2/raw disk, nor `bootc container lint` has been run yet, because the development box has no `podman`/`bootc`.
- The PXE/DHCP/TFTP boot path (`pxe-services.container`, `pxe.conf.example`) is **untested**. Before it is treated as done it needs a real BIOS VM boot and a UEFI VM boot through this dnsmasq config until the kernel or iPXE loads.
- The automated tests are static/file-level checks plus functional tests of the first-boot script. Treat every runtime claim below as unverified until an image is built and booted on a `podman`/`bootc`-capable host.
- Images are not signed by this repo.

---

## Why Image Mode (`bootc`) + Quadlets?

Traditional air-gapped bastions rely on long Kickstart files plus multi-role Ansible runs to mutate a live OS. Over time, imperative changes cause configuration drift, partial upgrades, and painful rebuilds.

With **Image Mode (`bootc`)** and **Podman Quadlets**:
- **Immutable OS layer:** Host packages, firewalld service definitions, `sysusers.d`, `tmpfiles.d`, systemd units, and Quadlet unit files are built once into an OCI container image (`Containerfile`).
- **Atomic upgrades & instant rollbacks:** Updating the bastion is a single `bootc upgrade` (or offline `bootc switch`); if anything breaks, `bootc rollback` restores the previous bootable deployment while preserving `/var` and `/etc` data.
- **Declarative services:** Quadlets under `/usr/share/containers/systemd/` are translated by the Podman Quadlet generator into native systemd units at boot, with `Pull=never` for strict air-gap safety.
- **Unified PostgreSQL pipeline:** Aligns with the unified `ocp-metal-ui-db` PostgreSQL (`127.0.0.1:5433`) architecture: **zero Semaphore, zero MariaDB**.

---

## Architecture

```text
                     Air-Gapped Provisioning Network (192.0.2.0/24)
                                           |
                       +-------------------+-------------------+
                       |      Bastion Host (192.0.2.10)        |
                       |   Immutable bootc OS + Quadlets       |
                       |   ocp-bastion-firstboot.service       |
                       |   (secrets, TLS, Quay config)         |
                       |                                       |
  PXE / DNS / DHCP --->| [pxe-services.container] (host net)   |
  UDP 67/69, 53        |   only if /etc/ocp-bastion/pxe/pxe.conf
                       |                                       |
  IPA Discovery ------>| [hw-collector.container] (:5000)      |
  POST /api/inventory  |   writes /var/lib/hardware-inventory  |
                       |   optional HTTPS forward (Bearer tok) |
                       |                  |                    |
  Operator HTTPS ----->| [httpd TLS proxy] (:443, TLS only)    |
                       |        |                              |
                       |        v                              |
                       | [ocp-metal-ui.container] (host net)   |
                       |   127.0.0.1:9443, uid 10001           |
                       |   ONLY holder of DATABASE_URL         |
                       |    |                    |             |
                       |    v 127.0.0.1:5433     v /ansible    |
                       | [ocp-metal-ui-db]   [ansible-workspace]
                       |   PostgreSQL 15      ^ requests/status|
                       |                      | redacted logs  |
                       | [ocp-install-runner.path -> .service] |
                       |   root, allowlisted jobs 01-05        |
                       |                                       |
  OCP Nodes Pull ----->| [quay.container] (:8443)              |
                       |   + [quay-postgres] + [quay-valkey]   |
                       +---------------------------------------+
```

### Ownership & Security Boundaries
- **Single DB credential holder:** Only `ocp-metal-ui` receives `DATABASE_URL` (from `/etc/ocp-bastion/metal-ui.env`, mode `0600 root:root`). `hw-collector` never holds DB credentials.
- **Standalone discovery:** `hw-collector.container` uses `Wants=ocp-metal-ui.service` (not `Requires=`) so local JSON collection under `/var/lib/hardware-inventory` continues even if `ocp-metal-ui` is down.
- **Air-gap safe:** Every `.container` Quadlet specifies `Pull=never`.
- **Hardened containers:** `NoNewPrivileges=true` on all containers, `ReadOnly=true` with scoped `Tmpfs=` where supported, unprivileged UIDs (`10001` / `10002`), and minimal capabilities on `pxe-services`.

### File permissions (who can read what)

| Path | Mode / owner | Readable by |
| --- | --- | --- |
| `/etc/ocp-bastion` | `0751 root:root` | traversable by all, not listable |
| `/etc/ocp-bastion/certs` | `0755 root:metal-ui` | UI, httpd (`apache` is in group `metal-ui`), collector |
| `/etc/ocp-bastion/certs/ui.key` | `0640 root:metal-ui` | UI (uid 10001) and httpd only |
| `/etc/ocp-bastion/certs/ui.crt`, `ui-ca.crt` | `0644 root:root` | everyone (public certificates) |
| `/etc/ocp-bastion/certs/ca.key` | `0600 root:root` | root only |
| `/etc/ocp-bastion/tokens` | `0750 root:ocp-bastion-intake` | UI and collector (both in group `ocp-bastion-intake`, gid 10003) |
| `/etc/ocp-bastion/tokens/admin-api.token` | `0640 root:metal-ui` | UI only |
| `/etc/ocp-bastion/tokens/discovery-intake.token` | `0640 root:ocp-bastion-intake` | UI and collector |
| `/etc/ocp-bastion/*.env` | `0600 root:root` | root (passed into containers by systemd via `EnvironmentFile=`) |

The containers get the supplementary group through `GroupAdd=10003`. SELinux labels on paths shared by more than one consumer (`certs/`, `tokens/`, the runner workspace, PXE paths) use the shared `:z`; private data mounts keep `:Z`.

---

## Components and optionality

| Component | Unit | Required? | Starts when | Disable by |
| --- | --- | --- | --- | --- |
| First-boot initializer | `ocp-bastion-firstboot.service` | yes | every boot (idempotent) | n/a |
| Unified DB | `ocp-metal-ui-db.container` | yes | `metal-ui-db.env` exists | n/a |
| UI | `ocp-metal-ui.container` | yes | `metal-ui.env`, `ui.key`, `admin-api.token` exist | n/a |
| TLS proxy | `httpd.service` | yes | `ui.crt` and `ui.key` exist (drop-in) | n/a |
| Collector | `hw-collector.container` | optional | env, token, CA exist and no disable marker | `touch /etc/ocp-bastion/disabled/hw-collector` |
| Quay mirror | `quay*.container` | optional | Quay env/config exist and no disable marker | `touch /etc/ocp-bastion/disabled/quay` |
| PXE | `pxe-services.container` | optional | `/etc/ocp-bastion/pxe/pxe.conf` exists and no disable marker | `touch /etc/ocp-bastion/disabled/pxe` |
| Job runner | `ocp-install-runner.path` / `.service` | optional | runner binary installed; path unit enabled by operator; `OCP_INSTALL_ENABLED=1` | leave disabled (default) |

After adding or removing a disable marker run `systemctl daemon-reload` and restart the unit. Units whose prerequisites are missing are skipped (condition), not failed, so a fresh boot before images are loaded does not crash-loop.

---

## Swapping CentOS Stream 9 -> RHEL 9 Image Mode

The `Containerfile` defaults to `quay.io/centos-bootc/centos-bootc:stream9` so anyone can build without Red Hat registry credentials. To build on **RHEL 9 Image Mode**:

```bash
podman login registry.redhat.io
./scripts/build-image.sh --rhel --tag localhost/ocp-bastion-bootc:1.0.0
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
2. **Build the `bootc` OCI image and the workload images (connected build host):** `make build-image`, plus the images listed in `images/README.md`.
3. **Generate bootable media via `bootc-image-builder`:** replace the placeholder SSH public key in `bib/config.toml` or `bib/config-usb.toml` first.
   ```bash
   make build-iso    # Installer ISO (bib/config.toml)
   make build-qcow2  # Virtual machine disk (bib/config.toml)
   make build-raw    # Portable USB / bare-metal raw disk (bib/config-usb.toml)
   ```
   `build-disk.sh` defaults to `--pull=missing` and a version-pinned builder image, so an offline build host never contacts a registry; use `--pull=never` to require the builder image locally.
4. **Create the air-gapped offline OCI transfer bundle:** `make bundle-offline`. Transfer `output/offline-bundle/` and run `sudo ./load-bundle.sh`. It verifies `SHA256SUMS`, copies each archive with `skopeo` to the exact name in `images.tsv`, checks `podman image exists <name>`, and prints the `bootc switch --transport containers-storage <bastion image>` command for updating the host without a registry.

---

## First Boot, Secrets, and TLS

`ocp-bastion-firstboot.service` runs `init-firstboot-env.sh` before `httpd` and the Quadlet services. It creates, only when missing:
- `/etc/ocp-bastion/*.env` with random credentials, and the two bearer tokens with the permissions above.
- A **local CA** and a server certificate for `BASTION_FQDN` / `BASTION_IP` from `/etc/ocp-bastion/site.env` (`ui.crt`, `ui.key`, `ui-ca.crt`), plus the Quay TLS pair.
- `/etc/ocp-bastion/valkey/valkey.conf` and `/var/lib/ocp-bastion/quay/config/config.yaml` with the generated Quay DB and Valkey passwords.

To use a **site CA** certificate instead, put your `ui.crt` (full chain) and `ui.key` in `/etc/ocp-bastion/certs/`, your CA in `ui-ca.crt`, fix permissions as in the table (`chgrp metal-ui ui.key && chmod 0640 ui.key`), and restart `httpd` and `ocp-metal-ui`. Existing files are never overwritten.

To enable PXE, copy `/etc/ocp-bastion/pxe/pxe.conf.example` to `/etc/ocp-bastion/pxe/pxe.conf`, edit it for the site, and restart `pxe-services.service`.

**Changing the UI database password later:** PostgreSQL applies `POSTGRESQL_PASSWORD` only when its data directory is first initialized. Change it with `ALTER ROLE ocp_metal_ui PASSWORD ...`, then update both `metal-ui-db.env` and `DATABASE_URL` in `metal-ui.env`. The first-boot script reuses whichever of the two files exists, and fails loudly if both exist but disagree.

## Site values

Site identity lives in `/etc/ocp-bastion/site.env` (used for certificate SANs). The example hostname `bastion.example.internal` in the httpd vhost and the collector `AddHost=` can be overridden without editing image content: put a drop-in at `/etc/containers/systemd/hw-collector.container.d/site.conf`, and edit `/etc/httpd/conf.d/ocp-bastion-ui.conf` `ServerName`. Vendor Quadlets are under `/usr/share/containers/systemd/`, so `/etc/containers/systemd/` is free for operator drop-ins and always wins.

---

## Runner workspace and job runner

`ocp-metal-ui.container` mounts `/var/lib/ocp-metal-ui/ansible-workspace` at `/ansible` (`ANSIBLE_WORKING_DIR=/ansible`). The UI writes `ocp-install-requests/<id>.json`; the root runner writes `ocp-install-runner/status/<id>.json` and the redacted log `ocp-install-runner/logs/<id>.redacted.log` (0644) that the UI ingests into PostgreSQL. The runner units are shipped **disabled**; the runner binary itself comes from the bastion payload and is not part of this prototype, so the units stay inert (`ConditionPathExists=/usr/local/sbin/ocp-install-runner`) until it is installed.

---

## Atomic Upgrades & Rollbacks

```bash
sudo bootc upgrade          # from a registry
sudo bootc switch --transport containers-storage localhost/ocp-bastion-bootc:1.0.0   # offline bundle
sudo systemctl reboot
sudo bootc status
sudo bootc rollback
```

---

## Troubleshooting

- **A container did not start:** `systemctl status <name>.service`. If it shows "skipped due to unmet condition", a prerequisite file from the components table is missing; run `sudo /usr/local/share/ocp-bastion/scripts/init-firstboot-env.sh` and check `podman image exists <Image=>`.
- **httpd inactive:** check `/etc/ocp-bastion/certs/ui.crt` and `ui.key` exist and `journalctl -u ocp-bastion-firstboot`.
- **UI cannot reach the database:** confirm both env files carry the same password (see above) and `ss -ltn | grep 5433`.
- **Permission denied on a token:** re-run the first-boot script (it re-applies modes) or `systemd-tmpfiles --create`.

---

## Repository Layout

This repository contains **text files only** (no binaries, archives, or disk images).


- `Containerfile`: parameterized `bootc` image definition (`stream9` default, RHEL 9 swap documented)
- `rootfs/usr/share/containers/systemd/`: vendor Podman Quadlets (`.network`, `.volume`, `.container`)
- `rootfs/usr/lib/{sysusers.d,tmpfiles.d,systemd/system}/`: users/groups, directory layout and permissions, first-boot unit, httpd drop-in, runner units
- `rootfs/usr/local/share/ocp-bastion/`: env/config templates, `httpd` config, first-boot initializer
- `images/`: Containerfiles and assumptions for the custom workload images
- `bib/`: `bootc-image-builder` configs for ISO/QCOW2 and raw USB
- `scripts/`: strict-mode build and offline bundling scripts (all support `--dry-run`)
- `tests/`: `pytest` validation suite
