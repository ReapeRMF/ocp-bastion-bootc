#!/usr/bin/env bash
# Build the ocp-bastion-bootc Image Mode OCI container image.
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd -- "${SCRIPT_DIR}/.." && pwd)"

BASE_IMAGE="quay.io/centos-bootc/centos-bootc:stream9"
RHEL_BASE_IMAGE="registry.redhat.io/rhel9/rhel-bootc:9.5"
IMAGE_TAG="localhost/ocp-bastion-bootc:1.0.0"
PULL_POLICY="missing"
DRY_RUN=false

usage() {
  cat <<'EOF'
Usage: build-image.sh [OPTIONS]

Build the bootc bastion OCI image from Containerfile.

Options:
  --base-image IMAGE   Override BASE_IMAGE build arg
                       (default: quay.io/centos-bootc/centos-bootc:stream9)
  --rhel               Shorthand for --base-image registry.redhat.io/rhel9/rhel-bootc:9.5
  --tag TAG            Output OCI image tag (default: localhost/ocp-bastion-bootc:1.0.0)
  --pull POLICY        Podman pull policy: missing|always|never (default: missing)
  --dry-run            Print the podman build command without executing it
  -h, --help           Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --base-image)
      if [[ $# -lt 2 ]]; then echo "Error: --base-image requires a value" >&2; exit 2; fi
      BASE_IMAGE="$2"
      shift 2
      ;;
    --rhel)
      BASE_IMAGE="${RHEL_BASE_IMAGE}"
      shift
      ;;
    --tag)
      if [[ $# -lt 2 ]]; then echo "Error: --tag requires a value" >&2; exit 2; fi
      IMAGE_TAG="$2"
      shift 2
      ;;
    --pull)
      if [[ $# -lt 2 ]]; then echo "Error: --pull requires a value" >&2; exit 2; fi
      PULL_POLICY="$2"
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

case "${PULL_POLICY}" in
  missing|always|never) ;;
  *)
    echo "Error: invalid --pull policy '${PULL_POLICY}' (expected missing|always|never)" >&2
    exit 2
    ;;
esac

CMD=(
  podman build
  --pull="${PULL_POLICY}"
  --build-arg "BASE_IMAGE=${BASE_IMAGE}"
  --file "${REPO_ROOT}/Containerfile"
  --tag "${IMAGE_TAG}"
  "${REPO_ROOT}"
)

if [[ "${DRY_RUN}" == "true" ]]; then
  printf '[dry-run]'
  printf ' %q' "${CMD[@]}"
  printf '\n'
  exit 0
fi

if ! command -v podman >/dev/null 2>&1; then
  echo "Error: podman is required to build the bootc image" >&2
  exit 1
fi

exec "${CMD[@]}"
