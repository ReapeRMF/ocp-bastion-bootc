#!/usr/bin/env bash
# Package the bootc bastion image and all Quadlet workload images into a
# self-contained offline OCI transfer bundle with SHA256SUMS, an image manifest,
# and a load helper that restores the exact image names the Quadlets reference.
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd -- "${SCRIPT_DIR}/.." && pwd)"
QUADLET_DIR="${REPO_ROOT}/rootfs/usr/share/containers/systemd"

BASTION_IMAGE="localhost/ocp-bastion-bootc:1.0.0"
OUTPUT_DIR="${REPO_ROOT}/output/offline-bundle"
DRY_RUN=false

usage() {
  cat <<'EOF'
Usage: bundle-offline.sh [OPTIONS]

Export the bootc bastion image and every Image= referenced in Quadlet .container
units into an air-gap transfer bundle (OCI archives + images.tsv manifest +
SHA256SUMS + load-bundle.sh).

Options:
  --bastion-image IMAGE  Bastion bootc OCI image tag
                         (default: localhost/ocp-bastion-bootc:1.0.0)
  --output-dir DIR       Destination bundle directory (default: ./output/offline-bundle)
  --dry-run              Print planned export actions without running skopeo
  -h, --help             Show this help message
EOF
}

need_value() {
  if [[ "$2" -lt 2 ]]; then
    echo "Error: $1 requires a value" >&2
    usage >&2
    exit 2
  fi
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --bastion-image)
      need_value "$1" "$#"
      BASTION_IMAGE="$2"
      shift 2
      ;;
    --output-dir)
      need_value "$1" "$#"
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
  echo "[dry-run] Would write ${OUTPUT_DIR}/images.tsv, ${OUTPUT_DIR}/load-bundle.sh and ${OUTPUT_DIR}/SHA256SUMS"
  exit 0
fi

if ! command -v skopeo >/dev/null 2>&1; then
  echo "Error: skopeo is required to create offline OCI archives" >&2
  exit 1
fi

mkdir -p "${OUTPUT_DIR}/images"

# images.tsv: <archive path> <TAB> <exact image name:tag the bastion must have>
: > "${OUTPUT_DIR}/images.tsv"
printf 'images/bastion.oci.tar\t%s\n' "${BASTION_IMAGE}" >> "${OUTPUT_DIR}/images.tsv"
skopeo copy "containers-storage:${BASTION_IMAGE}" "oci-archive:${OUTPUT_DIR}/images/bastion.oci.tar:${BASTION_IMAGE}"

for img in "${WORKLOAD_IMAGES[@]}"; do
  fname="$(sanitize_name "${img}").oci.tar"
  printf 'images/%s\t%s\n' "${fname}" "${img}" >> "${OUTPUT_DIR}/images.tsv"
  skopeo copy "containers-storage:${img}" "oci-archive:${OUTPUT_DIR}/images/${fname}:${img}"
done

cat > "${OUTPUT_DIR}/load-bundle.sh" <<'LOADER'
#!/usr/bin/env bash
# Load an ocp-bastion offline bundle into rootful container storage on the bastion.
# podman load does not reliably restore repository names from OCI archives, so each
# archive is copied with skopeo straight to the exact name recorded in images.tsv,
# then verified. Run as root.
set -euo pipefail
BUNDLE_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
(cd "${BUNDLE_DIR}" && sha256sum -c SHA256SUMS)

if ! command -v skopeo >/dev/null 2>&1; then
  echo "Error: skopeo is required to load the bundle with preserved image names" >&2
  exit 1
fi

BASTION_IMAGE=""
while IFS=$'\t' read -r archive name; do
  [[ -z "${archive}" || "${archive}" == \#* ]] && continue
  echo "Loading ${archive} as ${name}..."
  skopeo copy "oci-archive:${BUNDLE_DIR}/${archive}" "containers-storage:${name}"
  if ! podman image exists "${name}"; then
    echo "Error: ${name} is not present after loading ${archive}" >&2
    exit 1
  fi
  if [[ "${archive}" == "images/bastion.oci.tar" ]]; then
    BASTION_IMAGE="${name}"
  fi
done < "${BUNDLE_DIR}/images.tsv"

echo "All air-gapped OCI images loaded into local container storage."
if [[ -n "${BASTION_IMAGE}" ]] && command -v bootc >/dev/null 2>&1; then
  cat <<EOF

To update this bootc host to the bundled bastion image (no registry needed):
  bootc switch --transport containers-storage ${BASTION_IMAGE}
  systemctl reboot
Or push it to the local mirror registry and point bootc at that registry instead.
EOF
fi
LOADER
chmod 0755 "${OUTPUT_DIR}/load-bundle.sh"

(
  cd "${OUTPUT_DIR}"
  sha256sum images/*.oci.tar images.tsv load-bundle.sh > SHA256SUMS
)

echo "Offline bundle created in ${OUTPUT_DIR}"
