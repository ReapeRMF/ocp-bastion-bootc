#!/usr/bin/env bash
# Build bootable ISO, QCOW2, or raw USB/bare-metal disk images via bootc-image-builder.
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd -- "${SCRIPT_DIR}/.." && pwd)"

DISK_TYPE="qcow2"
IMAGE_TAG="localhost/ocp-bastion-bootc:latest"
CONFIG_FILE=""
OUTPUT_DIR="${REPO_ROOT}/output"
ROOTFS="xfs"
BIB_IMAGE="${BIB_IMAGE:-quay.io/centos-bootc/bootc-image-builder:latest}"
DRY_RUN=false

usage() {
  cat <<'EOF'
Usage: build-disk.sh [OPTIONS]

Build a bootable disk artifact from a bootc OCI image using bootc-image-builder.

Options:
  --type TYPE          Output artifact type: iso | qcow2 | raw (default: qcow2)
  --image TAG          Source bootc OCI image (default: localhost/ocp-bastion-bootc:latest)
  --config PATH        Path to bootc-image-builder TOML config
                       (default: bib/config-usb.toml for raw, bib/config.toml otherwise)
  --output-dir DIR     Output directory for built artifact (default: ./output)
  --rootfs FS          Root filesystem: xfs | ext4 (default: xfs)
  --bib-image IMAGE    Override bootc-image-builder container image
  --dry-run            Print the podman command without executing it
  -h, --help           Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --type)
      DISK_TYPE="$2"
      shift 2
      ;;
    --image)
      IMAGE_TAG="$2"
      shift 2
      ;;
    --config)
      CONFIG_FILE="$2"
      shift 2
      ;;
    --output-dir)
      OUTPUT_DIR="$2"
      shift 2
      ;;
    --rootfs)
      ROOTFS="$2"
      shift 2
      ;;
    --bib-image)
      BIB_IMAGE="$2"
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

case "${DISK_TYPE}" in
  iso|qcow2|raw) ;;
  *)
    echo "Error: invalid --type '${DISK_TYPE}' (expected iso|qcow2|raw)" >&2
    exit 2
    ;;
esac

case "${ROOTFS}" in
  xfs|ext4) ;;
  *)
    echo "Error: invalid --rootfs '${ROOTFS}' (expected xfs|ext4)" >&2
    exit 2
    ;;
esac

if [[ -z "${CONFIG_FILE}" ]]; then
  if [[ "${DISK_TYPE}" == "raw" ]]; then
    CONFIG_FILE="${REPO_ROOT}/bib/config-usb.toml"
  else
    CONFIG_FILE="${REPO_ROOT}/bib/config.toml"
  fi
fi

if [[ ! -f "${CONFIG_FILE}" ]]; then
  echo "Error: config file not found: ${CONFIG_FILE}" >&2
  exit 1
fi

CONFIG_ABS="$(cd -- "$(dirname -- "${CONFIG_FILE}")" && pwd)/$(basename -- "${CONFIG_FILE}")"

CMD=(
  podman run
  --rm
  --privileged
  --pull=newer
  --security-opt label=type:unconfined_t
  -v "${CONFIG_ABS}:/config.toml:ro"
  -v "${OUTPUT_DIR}:/output"
  -v /var/lib/containers/storage:/var/lib/containers/storage
  "${BIB_IMAGE}"
  --type "${DISK_TYPE}"
  --rootfs "${ROOTFS}"
  --local
  "${IMAGE_TAG}"
)

if [[ "${DRY_RUN}" == "true" ]]; then
  printf '[dry-run]'
  printf ' %q' "${CMD[@]}"
  printf '\n'
  exit 0
fi

if ! command -v podman >/dev/null 2>&1; then
  echo "Error: podman is required to run bootc-image-builder" >&2
  exit 1
fi

mkdir -p "${OUTPUT_DIR}"
exec "${CMD[@]}"
