#!/usr/bin/env bash
# First-boot initializer for the ocp-bastion Image Mode host (run by
# ocp-bastion-firstboot.service before httpd and the Quadlet services).
#
# Creates, only when missing (idempotent, never overwrites existing files):
#   /etc/ocp-bastion/site.env                     site identity (BASTION_FQDN, BASTION_IP, REGISTRY_FQDN)
#   /etc/ocp-bastion/*.env                        service credentials (0600 root:root)
#   /etc/ocp-bastion/tokens/admin-api.token       0640 root:metal-ui
#   /etc/ocp-bastion/tokens/discovery-intake.token 0640 root:ocp-bastion-intake
#   /etc/ocp-bastion/certs/{ca.crt,ca.key}        local CA (ca.key 0600 root:root)
#   /etc/ocp-bastion/certs/{ui.crt,ui.key,ui-ca.crt}  UI/proxy TLS (ui.key 0640 root:metal-ui)
#   /etc/ocp-bastion/valkey/valkey.conf           Valkey config with requirepass
#   /var/lib/ocp-bastion/quay/config/{config.yaml,ssl.cert,ssl.key}  Quay configuration
#
# Ownership is applied only when running as root and the group exists, so the
# script can also be exercised unprivileged in tests.
set -euo pipefail

SHARE_DIR="${SHARE_DIR:-/usr/local/share/ocp-bastion}"
TEMPLATE_DIR="${TEMPLATE_DIR:-${SHARE_DIR}/env-templates}"
TARGET_DIR="${TARGET_DIR:-/etc/ocp-bastion}"
STATE_DIR="${STATE_DIR:-/var/lib/ocp-bastion}"
DRY_RUN=false

usage() {
  cat <<'EOF'
Usage: init-firstboot-env.sh [--target-dir DIR] [--state-dir DIR] [--template-dir DIR] [--dry-run]

Generates missing runtime configuration under /etc/ocp-bastion (env files, tokens,
local CA and TLS certificates, Valkey config) and the Quay configuration under
/var/lib/ocp-bastion/quay/config. Existing files are never overwritten.
EOF
}

need_value() {
  # need_value OPTION COUNT
  if [[ "$2" -lt 2 ]]; then
    echo "Error: $1 requires a value" >&2
    usage >&2
    exit 2
  fi
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --target-dir)
      need_value "$1" "$#"
      TARGET_DIR="$2"
      shift 2
      ;;
    --state-dir)
      need_value "$1" "$#"
      STATE_DIR="$2"
      shift 2
      ;;
    --template-dir)
      need_value "$1" "$#"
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

CERT_DIR="${TARGET_DIR}/certs"
TOKEN_DIR="${TARGET_DIR}/tokens"
VALKEY_DIR="${TARGET_DIR}/valkey"
QUAY_CONFIG_DIR="${STATE_DIR}/quay/config"

if [[ "${DRY_RUN}" == "true" ]]; then
  echo "[dry-run] Would initialize env files in ${TARGET_DIR} from ${TEMPLATE_DIR}"
  echo "[dry-run] Would ensure token files exist in ${TOKEN_DIR}"
  echo "[dry-run] Would ensure a local CA and server certificates exist in ${CERT_DIR}"
  echo "[dry-run] Would ensure Valkey config exists in ${VALKEY_DIR}"
  echo "[dry-run] Would ensure Quay config exists in ${QUAY_CONFIG_DIR}"
  exit 0
fi

IS_ROOT=false
if [[ "$(id -u)" -eq 0 ]]; then
  IS_ROOT=true
fi

gen_secret() {
  python3 -c 'import secrets; print(secrets.token_urlsafe(32))'
}

group_exists() {
  getent group "$1" >/dev/null 2>&1
}

# set_perms PATH MODE [GROUP]
set_perms() {
  local path="$1" mode="$2" group="${3:-}"
  chmod "${mode}" "${path}"
  if [[ "${IS_ROOT}" == "true" ]]; then
    if [[ -n "${group}" ]] && group_exists "${group}"; then
      chown "root:${group}" "${path}"
    else
      chown "root:root" "${path}"
    fi
  fi
}

make_dir() {
  # make_dir PATH MODE [GROUP]
  local path="$1" mode="$2" group="${3:-}"
  install -d -m "${mode}" "${path}"
  set_perms "${path}" "${mode}" "${group}"
}

env_value() {
  # env_value FILE KEY -> value (last assignment wins)
  awk -F= -v k="$2" '$1 == k {sub(/^[^=]*=/, ""); print}' "$1" | tail -n1
}

url_password() {
  # Extract and percent-decode the password from a postgresql:// URL.
  python3 - "$1" <<'PY'
import sys
from urllib.parse import unquote, urlparse
print(unquote(urlparse(sys.argv[1]).password or ""))
PY
}

render_if_missing() {
  local src="$1" dst="$2" mode="$3" group="$4"
  shift 4
  if [[ -f "${dst}" ]]; then
    echo "Keeping existing ${dst}"
  else
    local content
    content="$(cat "${src}")"
    while [[ $# -gt 0 ]]; do
      local key="$1" val="$2"
      shift 2
      content="${content//"${key}"/"${val}"}"
    done
    (umask 0177; printf '%s\n' "${content}" > "${dst}")
    echo "Created ${dst}"
  fi
  set_perms "${dst}" "${mode}" "${group}"
}

make_dir "${TARGET_DIR}" 0751
make_dir "${CERT_DIR}" 0755 metal-ui
make_dir "${TOKEN_DIR}" 0750 ocp-bastion-intake
make_dir "${VALKEY_DIR}" 0750
make_dir "${TARGET_DIR}/pxe" 0755
make_dir "${TARGET_DIR}/disabled" 0755
make_dir "${STATE_DIR}" 0750
make_dir "${STATE_DIR}/quay" 0750
make_dir "${QUAY_CONFIG_DIR}" 0750

render_if_missing "${TEMPLATE_DIR}/site.env.example" "${TARGET_DIR}/site.env" 0644 ""
BASTION_FQDN="$(env_value "${TARGET_DIR}/site.env" BASTION_FQDN)"
BASTION_IP="$(env_value "${TARGET_DIR}/site.env" BASTION_IP)"
REGISTRY_FQDN="$(env_value "${TARGET_DIR}/site.env" REGISTRY_FQDN)"
BASTION_FQDN="${BASTION_FQDN:-bastion.example.internal}"
REGISTRY_FQDN="${REGISTRY_FQDN:-registry.example.internal}"

# --- Database credentials, kept consistent across env files (S6) ---------------
DB_ENV="${TARGET_DIR}/metal-ui-db.env"
UI_ENV="${TARGET_DIR}/metal-ui.env"
METAL_DB_PW=""
UI_DB_PW=""
if [[ -f "${DB_ENV}" ]]; then
  METAL_DB_PW="$(env_value "${DB_ENV}" POSTGRESQL_PASSWORD)"
fi
if [[ -f "${UI_ENV}" ]]; then
  UI_DB_PW="$(url_password "$(env_value "${UI_ENV}" DATABASE_URL)")"
fi
if [[ -n "${METAL_DB_PW}" && -n "${UI_DB_PW}" && "${METAL_DB_PW}" != "${UI_DB_PW}" ]]; then
  echo "Error: POSTGRESQL_PASSWORD in ${DB_ENV} does not match the password in DATABASE_URL in ${UI_ENV}." >&2
  echo "Fix one of them by hand (and ALTER ROLE in PostgreSQL if the database was already initialized)." >&2
  exit 1
fi
if [[ -z "${METAL_DB_PW}" ]]; then
  METAL_DB_PW="${UI_DB_PW}"
fi
if [[ -z "${METAL_DB_PW}" ]]; then
  METAL_DB_PW="$(gen_secret)"
fi

render_if_missing "${TEMPLATE_DIR}/metal-ui-db.env.example" "${DB_ENV}" 0600 "" \
  "REPLACE_WITH_STRONG_METAL_UI_DB_PASSWORD" "${METAL_DB_PW}" \
  "REPLACE_WITH_STRONG_METAL_UI_DB_ADMIN_PASSWORD" "$(gen_secret)"
render_if_missing "${TEMPLATE_DIR}/metal-ui.env.example" "${UI_ENV}" 0600 "" \
  "REPLACE_WITH_STRONG_METAL_UI_DB_PASSWORD" "${METAL_DB_PW}"

# --- Quay credentials -----------------------------------------------------------
QUAY_DB_ENV="${TARGET_DIR}/quay-postgres.env"
QUAY_VALKEY_ENV="${TARGET_DIR}/quay-valkey.env"
render_if_missing "${TEMPLATE_DIR}/quay-postgres.env.example" "${QUAY_DB_ENV}" 0600 "" \
  "REPLACE_WITH_STRONG_QUAY_DB_PASSWORD" "$(gen_secret)" \
  "REPLACE_WITH_STRONG_QUAY_DB_ADMIN_PASSWORD" "$(gen_secret)"
render_if_missing "${TEMPLATE_DIR}/quay-valkey.env.example" "${QUAY_VALKEY_ENV}" 0600 "" \
  "REPLACE_WITH_STRONG_VALKEY_PASSWORD" "$(gen_secret)"
render_if_missing "${TEMPLATE_DIR}/hw-collector.env.example" "${TARGET_DIR}/hw-collector.env" 0600 ""

QUAY_DB_PW="$(env_value "${QUAY_DB_ENV}" POSTGRESQL_PASSWORD)"
VALKEY_PW="$(env_value "${QUAY_VALKEY_ENV}" VALKEY_PASSWORD)"

render_if_missing "${TEMPLATE_DIR}/valkey.conf.example" "${VALKEY_DIR}/valkey.conf" 0640 "" \
  "REPLACE_WITH_STRONG_VALKEY_PASSWORD" "${VALKEY_PW}"

# --- Bearer tokens --------------------------------------------------------------
make_token() {
  # make_token NAME GROUP
  local path="${TOKEN_DIR}/$1"
  if [[ ! -f "${path}" ]]; then
    (umask 0177; gen_secret > "${path}")
    echo "Created ${path}"
  else
    echo "Keeping existing ${path}"
  fi
  set_perms "${path}" 0640 "$2"
}
make_token admin-api.token metal-ui
make_token discovery-intake.token ocp-bastion-intake

# --- Local CA and TLS certificates ----------------------------------------------
CA_KEY="${CERT_DIR}/ca.key"
CA_CRT="${CERT_DIR}/ca.crt"

issue_cert() {
  # issue_cert NAME DNS_SAN [IP_SAN]  -> CERT_DIR/NAME.crt + NAME.key (signed by local CA)
  local name="$1" dns="$2" ip="${3:-}"
  local ext
  ext="$(mktemp)"
  {
    echo "basicConstraints=CA:FALSE"
    echo "keyUsage=digitalSignature,keyEncipherment"
    echo "extendedKeyUsage=serverAuth"
    if [[ -n "${ip}" ]]; then
      echo "subjectAltName=DNS:${dns},IP:${ip}"
    else
      echo "subjectAltName=DNS:${dns}"
    fi
  } > "${ext}"
  openssl req -new -newkey rsa:3072 -nodes -subj "/CN=${dns}" \
    -keyout "${CERT_DIR}/${name}.key" -out "${CERT_DIR}/${name}.csr" 2>/dev/null
  openssl x509 -req -in "${CERT_DIR}/${name}.csr" -CA "${CA_CRT}" -CAkey "${CA_KEY}" \
    -CAcreateserial -days 825 -extfile "${ext}" -out "${CERT_DIR}/${name}.crt" 2>/dev/null
  rm -f "${CERT_DIR}/${name}.csr" "${ext}"
}

if [[ ! -f "${CA_CRT}" || ! -f "${CA_KEY}" ]]; then
  openssl req -x509 -newkey rsa:3072 -nodes -days 3650 \
    -subj "/CN=ocp-bastion local CA (${BASTION_FQDN})" \
    -addext "basicConstraints=critical,CA:TRUE" -addext "keyUsage=critical,keyCertSign,cRLSign" \
    -keyout "${CA_KEY}" -out "${CA_CRT}" 2>/dev/null
  echo "Created local CA in ${CERT_DIR}"
fi
set_perms "${CA_KEY}" 0600
set_perms "${CA_CRT}" 0644

if [[ ! -f "${CERT_DIR}/ui.crt" || ! -f "${CERT_DIR}/ui.key" ]]; then
  issue_cert ui "${BASTION_FQDN}" "${BASTION_IP}"
  echo "Created ${CERT_DIR}/ui.crt and ui.key"
fi
set_perms "${CERT_DIR}/ui.key" 0640 metal-ui
set_perms "${CERT_DIR}/ui.crt" 0644
if [[ ! -f "${CERT_DIR}/ui-ca.crt" ]]; then
  cp "${CA_CRT}" "${CERT_DIR}/ui-ca.crt"
  echo "Created ${CERT_DIR}/ui-ca.crt"
fi
set_perms "${CERT_DIR}/ui-ca.crt" 0644

# --- Quay configuration ---------------------------------------------------------
if [[ ! -f "${CERT_DIR}/quay.crt" || ! -f "${CERT_DIR}/quay.key" ]]; then
  issue_cert quay "${REGISTRY_FQDN}" "${BASTION_IP}"
fi
if [[ ! -f "${QUAY_CONFIG_DIR}/ssl.cert" ]]; then
  cat "${CERT_DIR}/quay.crt" "${CA_CRT}" > "${QUAY_CONFIG_DIR}/ssl.cert"
fi
if [[ ! -f "${QUAY_CONFIG_DIR}/ssl.key" ]]; then
  cp "${CERT_DIR}/quay.key" "${QUAY_CONFIG_DIR}/ssl.key"
fi
rm -f "${CERT_DIR}/quay.crt" "${CERT_DIR}/quay.key" "${CERT_DIR}/ca.srl"
chmod 0644 "${QUAY_CONFIG_DIR}/ssl.cert"
chmod 0600 "${QUAY_CONFIG_DIR}/ssl.key"

render_if_missing "${TEMPLATE_DIR}/quay-config.yaml.example" "${QUAY_CONFIG_DIR}/config.yaml" 0600 "" \
  "REPLACE_WITH_STRONG_QUAY_DB_PASSWORD" "${QUAY_DB_PW}" \
  "REPLACE_WITH_STRONG_VALKEY_PASSWORD" "${VALKEY_PW}" \
  "REPLACE_WITH_QUAY_DATABASE_SECRET_KEY" "$(gen_secret)" \
  "REPLACE_WITH_QUAY_SECRET_KEY" "$(gen_secret)"

echo "ocp-bastion first-boot configuration is in place."
