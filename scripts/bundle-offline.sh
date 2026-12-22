#!/usr/bin/env bash
# Package the bootc bastion image and all Quadlet workload images into a
# self-contained offline OCI transfer bundle with SHA256SUMS and load helper.
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd -- "${SCRIPT_DIR}/.." && pwd)"
QUADLET_DIR="${REPO_ROOT}/rootfs/etc/containers/systemd"

BASTION_IMAGE="localhost/ocp-bastion-bootc:latest"
OUTPUT_DIR="${REPO_ROOT}/output/offline-bundle"
DRY_RUN=false

usage() {
  cat <<'EOF'
Usage: bundle-offline.sh [OPTIONS]

Export the bootc bastion image and every Image= referenced in Quadlet .container
units into an air-gap transfer bundle (OCI archives + SHA256SUMS + load-bundle.sh).

Options:
  --bastion-image IMAGE  Bastion bootc OCI image tag
                         (default: localhost/ocp-bastion-bootc:latest)
  --output-dir DIR       Destination bundle directory (default: ./output/offline-bundle)
  --dry-run              Print planned export actions without running skopeo
  -h, --help             Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --bastion-image)
      BASTION_IMAGE="$2"
      shift 2
      ;;
    --output-dir)
      OUTPUT_DIR="$2"
      shift 2
      ;;
    --dry-run)
      DRY_RUN=true
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "Error: unknown argument: $1" >&2
      usage >&2
      exit 2
      ;;
  esac
done

# Collect unique Image= references from Quadlet .container files
mapfile -t WORKLOAD_IMAGES < <(
  awk -F= '/^Image=/{print $2}' "${QUADLET_DIR}"/*.container | sort -u
)

sanitize_name() {
  printf '%s' "$1" | tr '/:@' '___'
}

if [[ "${DRY_RUN}" == "true" ]]; then
  echo "[dry-run] Output directory: ${OUTPUT_DIR}"
  echo "[dry-run] Would export bastion image: ${BASTION_IMAGE} -> ${OUTPUT_DIR}/images/bastion.oci.tar"
  for img in "${WORKLOAD_IMAGES[@]}"; do
    fname="$(sanitize_name "${img}").oci.tar"
    echo "[dry-run] Would export workload image: ${img} -> ${OUTPUT_DIR}/images/${fname}"
  done
  echo "[dry-run] Would write ${OUTPUT_DIR}/load-bundle.sh and ${OUTPUT_DIR}/SHA256SUMS"
  exit 0
fi

if ! command -v skopeo >/dev/null 2>&1; then
  echo "Error: skopeo is required to create offline OCI archives" >&2
  exit 1
fi

mkdir -p "${OUTPUT_DIR}/images"

skopeo copy "containers-storage:${BASTION_IMAGE}" "oci-archive:${OUTPUT_DIR}/images/bastion.oci.tar:${BASTION_IMAGE}"

for img in "${WORKLOAD_IMAGES[@]}"; do
  fname="$(sanitize_name "${img}").oci.tar"
  skopeo copy "containers-storage:${img}" "oci-archive:${OUTPUT_DIR}/images/${fname}:${img}"
done

cat > "${OUTPUT_DIR}/load-bundle.sh" <<'LOADER'
#!/usr/bin/env bash
set -euo pipefail
BUNDLE_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
(cd "${BUNDLE_DIR}" && sha256sum -c SHA256SUMS)
for archive in "${BUNDLE_DIR}"/images/*.oci.tar; do
  echo "Loading ${archive}..."
  podman load -i "${archive}"
done
echo "All air-gapped OCI images loaded into local container storage."
LOADER
chmod 0755 "${OUTPUT_DIR}/load-bundle.sh"

(
  cd "${OUTPUT_DIR}"
  sha256sum images/*.oci.tar load-bundle.sh > SHA256SUMS
)

echo "Offline bundle created in ${OUTPUT_DIR}"
