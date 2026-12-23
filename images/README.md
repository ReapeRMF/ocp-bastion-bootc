# Workload images referenced by the Quadlets

The Quadlets reference images by exact name. With `Pull=never`, every image must be present in
rootful container storage under exactly that name before its unit starts (`load-bundle.sh` does this).

| Image (Quadlet `Image=`) | Built from | Assumptions the Quadlet relies on |
| --- | --- | --- |
| `localhost/ocp-bastion/ocp-metal-ui:1.0.0` | the ocp-metal-ui repo, `Containerfile.airgap` (UBI 9 minimal, runs as uid 10001) | Listens on `HOST`/`PORT` (set to `127.0.0.1:9443`), TLS via `TLS_CERT_FILE`/`TLS_KEY_FILE`, needs `DATABASE_URL`, workspace from `ANSIBLE_WORKING_DIR` (`/ansible`), health endpoint `/api/v1/health`, `curl` available for the health check (add it to the image if missing) |
| `localhost/ocp-bastion/hw-collector:1.0.0` | `images/hw-collector/Containerfile` + ocp-airgap `v1.0.0` `roles/hw_collector/files/collector_app.py` | Runs as uid 10002, serves port 5000, writes `COLLECTOR_INVENTORY_DIR`, `curl` for `/healthz` |
| `localhost/ocp-bastion/dnsmasq-pxe:1.0.0` | `images/dnsmasq-pxe/Containerfile` | `dnsmasq` and `pgrep` (procps-ng) present |
| `registry.redhat.io/rhel9/postgresql-15:9.5` | Red Hat (needs registry access or a mirror on the build side) | Reads `POSTGRESQL_USER/PASSWORD/DATABASE`, `pg_isready` present |
| `quay.io/valkey/valkey:8.0` | upstream Valkey | `valkey-server <config>`, `valkey-cli` present |
| `quay.io/projectquay/quay:v3.13.0` | upstream Quay | Reads `/conf/stack/config.yaml`, serves TLS on 8443 with `/conf/stack/ssl.cert`/`ssl.key`, `curl` present |

Pin every image by digest in the air-gap manifest you build from; tags above are version tags, never `:latest`.

Build the collector from the `v1.0.0` release of ocp-airgap (check it out first with
`git clone --branch v1.0.0 https://github.com/ReapeRMF/ocp-airgap.git /path/to/ocp-airgap`),
using the named context:
```bash
podman build -t localhost/ocp-bastion/hw-collector:1.0.0 \
  --build-context collector=/path/to/ocp-airgap/roles/hw_collector/files images/hw-collector
```
