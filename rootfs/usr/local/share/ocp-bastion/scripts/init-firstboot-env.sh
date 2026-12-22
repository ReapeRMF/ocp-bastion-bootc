#!/usr/bin/env bash
# First-boot helper: populates /etc/ocp-bastion/*.env from templates with generated
# random credentials if they do not already exist. Idempotent and safe to re-run.
set -euo pipefail

TEMPLATE_DIR="${TEMPLATE_DIR:-/usr/local/share/ocp-bastion/env-templates}"
TARGET_DIR="${TARGET_DIR:-/etc/ocp-bastion}"
TOKEN_DIR="${TARGET_DIR}/tokens"
DRY_RUN=false

usage() {
  cat <<'EOF'
Usage: init-firstboot-env.sh [--target-dir DIR] [--template-dir DIR] [--dry-run]

Generates missing /etc/ocp-bastion/*.env files and bearer token files with random
credentials and strict 0600/0640 permissions. Existing files are never overwritten.
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --target-dir)
      TARGET_DIR="$2"
      TOKEN_DIR="${TARGET_DIR}/tokens"
      shift 2
      ;;
    --template-dir)
      TEMPLATE_DIR="$2"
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
      echo "Unknown argument: $1" >&2
      usage >&2
      exit 2
      ;;
  esac
done

gen_secret() {
  python3 -c 'import secrets; print(secrets.token_urlsafe(32))'
}

if [[ "${DRY_RUN}" == "true" ]]; then
  echo "[dry-run] Would initialize env files in ${TARGET_DIR} from ${TEMPLATE_DIR}"
  echo "[dry-run] Would ensure token files exist in ${TOKEN_DIR}"
  exit 0
fi

install -d -m 0750 "${TARGET_DIR}" "${TOKEN_DIR}"

QUAY_DB_PW="$(gen_secret)"
QUAY_DB_ADMIN_PW="$(gen_secret)"
VALKEY_PW="$(gen_secret)"
METAL_DB_PW="$(gen_secret)"
METAL_DB_ADMIN_PW="$(gen_secret)"

render_if_missing() {
  local src="$1"
  local dst="$2"
  shift 2
  if [[ -f "${dst}" ]]; then
    echo "Keeping existing ${dst}"
    return 0
  fi
  local content
  content="$(cat "${src}")"
  while [[ $# -gt 0 ]]; do
    local key="$1"
    local val="$2"
    shift 2
    content="${content//${key}/${val}}"
  done
  umask 0177
  printf '%s
' "${content}" > "${dst}"
  chmod 0600 "${dst}"
  echo "Created ${dst}"
}

render_if_missing "${TEMPLATE_DIR}/quay-postgres.env.example" "${TARGET_DIR}/quay-postgres.env" \
  "REPLACE_WITH_STRONG_QUAY_DB_PASSWORD" "${QUAY_DB_PW}" \
  "REPLACE_WITH_STRONG_QUAY_DB_ADMIN_PASSWORD" "${QUAY_DB_ADMIN_PW}"

render_if_missing "${TEMPLATE_DIR}/quay-valkey.env.example" "${TARGET_DIR}/quay-valkey.env" \
  "REPLACE_WITH_STRONG_VALKEY_PASSWORD" "${VALKEY_PW}"

render_if_missing "${TEMPLATE_DIR}/metal-ui-db.env.example" "${TARGET_DIR}/metal-ui-db.env" \
  "REPLACE_WITH_STRONG_METAL_UI_DB_PASSWORD" "${METAL_DB_PW}" \
  "REPLACE_WITH_STRONG_METAL_UI_DB_ADMIN_PASSWORD" "${METAL_DB_ADMIN_PW}"

# Reuse existing metal-ui-db password if metal-ui-db.env already existed
if [[ -f "${TARGET_DIR}/metal-ui-db.env" ]]; then
  EXISTING_PW="$(awk -F= '/^POSTGRESQL_PASSWORD=/{print $2}' "${TARGET_DIR}/metal-ui-db.env" | tail -n1)"
  if [[ -n "${EXISTING_PW}" ]]; then
    METAL_DB_PW="${EXISTING_PW}"
  fi
fi

render_if_missing "${TEMPLATE_DIR}/metal-ui.env.example" "${TARGET_DIR}/metal-ui.env" \
  "REPLACE_WITH_STRONG_METAL_UI_DB_PASSWORD" "${METAL_DB_PW}"

render_if_missing "${TEMPLATE_DIR}/hw-collector.env.example" "${TARGET_DIR}/hw-collector.env"

for tok in admin-api.token discovery-intake.token; do
  if [[ ! -f "${TOKEN_DIR}/${tok}" ]]; then
    umask 0177
    gen_secret > "${TOKEN_DIR}/${tok}"
    chmod 0640 "${TOKEN_DIR}/${tok}"
    echo "Created ${TOKEN_DIR}/${tok}"
  else
    echo "Keeping existing ${TOKEN_DIR}/${tok}"
  fi
done
