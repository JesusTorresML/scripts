#!/usr/bin/env bash

set -Eeuo pipefail

info() {
  echo "[INFO] $*"
}

warn() {
  echo "[WARN] $*" >&2
}

error() {
  echo "[ERROR] $*" >&2
}

require_command() {
  if ! command -v "$1" >/dev/null 2>&1; then
    error "Required command not found: $1"
    exit 1
  fi
}

run_mkcert() {
  if [[ -n "${SUDO_USER:-}" && "${SUDO_USER}" != "root" ]]; then
    sudo -u "${SUDO_USER}" -H mkcert "$@"
    return
  fi

  mkcert "$@"
}

cleanup_existing_domain_state() {
  local domain="$1"
  local http_conf="$2"
  local ssl_conf="$3"
  local ssl_dir="$4"

  if [[ -f "${http_conf}" || -f "${ssl_conf}" || -f "${ssl_dir}/${domain}.pem" || -f "${ssl_dir}/${domain}-key.pem" ]]; then
    info "Existing configuration detected for ${domain}. Replacing generated files."
  fi

  sudo rm -f "${http_conf}" "${ssl_conf}"
  sudo rm -f "${ssl_dir}/${domain}.pem" "${ssl_dir}/${domain}-key.pem"
}

trim() {
  awk '{$1=$1; print}' <<< "$1"
}

detect_lan_ip() {
  local ip_addr

  ip_addr="$(hostname -I 2>/dev/null | awk '{print $1}')"
  if [[ -n "${ip_addr}" ]]; then
    echo "${ip_addr}"
    return 0
  fi

  ip_addr="$(ip route get 1.1.1.1 2>/dev/null | awk '/src/ {for (i=1; i<=NF; i++) if ($i=="src") print $(i+1)}' | head -n1)"
  if [[ -n "${ip_addr}" ]]; then
    echo "${ip_addr}"
    return 0
  fi

  return 1
}

remove_domain_from_hosts() {
  local domain="$1"
  local tmp_file="$2"

  awk -v domain="$domain" '
    {
      keep = 1
      for (i = 2; i <= NF; i++) {
        if ($i == domain) {
          keep = 0
        }
      }
      if (keep) print
    }
  ' "$tmp_file" > "${tmp_file}.clean"

  mv "${tmp_file}.clean" "$tmp_file"
}

echo "=========================================="
echo " Local Domain + SSL VirtualHost Generator"
echo "=========================================="
echo

read -rp "Enter domain or subdomain (example: your.domain.com): " DOMAIN
read -rp "Enter backend port for ProxyPass (example: 3000): " BACKEND_PORT
read -rp "Enter ServerAdmin email (example: admin@example.com): " SERVER_ADMIN
read -rp "Choose web server [apache2/httpd]: " WEB_SERVER

DOMAIN="$(trim "${DOMAIN:-}")"
BACKEND_PORT="$(trim "${BACKEND_PORT:-}")"
SERVER_ADMIN="$(trim "${SERVER_ADMIN:-}")"
WEB_SERVER="$(trim "$(echo "${WEB_SERVER:-}" | tr '[:upper:]' '[:lower:]')")"

if [[ -z "$DOMAIN" || -z "$BACKEND_PORT" || -z "$SERVER_ADMIN" || -z "$WEB_SERVER" ]]; then
  error "All fields are required."
  exit 1
fi

if ! [[ "$BACKEND_PORT" =~ ^[0-9]+$ ]] || (( BACKEND_PORT < 1 || BACKEND_PORT > 65535 )); then
  error "Backend port must be between 1 and 65535."
  exit 1
fi

if [[ "$WEB_SERVER" != "apache2" && "$WEB_SERVER" != "httpd" ]]; then
  error "Web server must be either 'apache2' or 'httpd'."
  exit 1
fi

if [[ "${EUID}" -eq 0 && -z "${SUDO_USER:-}" ]]; then
  error "Run this script as your normal user, not directly as root."
  error "Otherwise mkcert creates a different CA under /root and Firefox will not trust it."
  exit 1
fi

require_command mkcert
require_command sudo
require_command awk
require_command sed
require_command grep
require_command hostname
require_command ip

LAN_IP="$(detect_lan_ip || true)"
if [[ -z "$LAN_IP" ]]; then
  warn "Could not detect LAN IP automatically. Remote devices will need a manual hosts or DNS entry."
fi

SSL_NAME="${DOMAIN%%.*}"
SSL_DIR="/etc/ssl/${SSL_NAME}"

if [[ "$WEB_SERVER" == "apache2" ]]; then
  SITES_DIR="/etc/apache2/sites-available"
  HTTP_CONF="${SITES_DIR}/${DOMAIN}.conf"
  SSL_CONF="${SITES_DIR}/${DOMAIN}-ssl.conf"
  LOG_DIR_EXPR='${APACHE_LOG_DIR}'
  SERVICE_NAME="apache2"
else
  if [[ -d /etc/httpd/conf.d ]]; then
    SITES_DIR="/etc/httpd/conf.d"
  else
    SITES_DIR="/etc/httpd/conf"
  fi
  HTTP_CONF="${SITES_DIR}/${DOMAIN}.conf"
  SSL_CONF="${SITES_DIR}/${DOMAIN}-ssl.conf"
  LOG_DIR_EXPR="/var/log/httpd"
  SERVICE_NAME="httpd"
fi

cleanup_existing_domain_state "${DOMAIN}" "${HTTP_CONF}" "${SSL_CONF}" "${SSL_DIR}"

info "Installing mkcert local CA if needed..."
run_mkcert -install || true

info "Generating certificate for ${DOMAIN}..."
TMP_CERT_DIR="$(mktemp -d)"
trap 'rm -rf "${TMP_CERT_DIR}"' EXIT
run_mkcert -cert-file "${TMP_CERT_DIR}/${DOMAIN}.pem" -key-file "${TMP_CERT_DIR}/${DOMAIN}-key.pem" "${DOMAIN}"

info "Creating SSL directory: ${SSL_DIR}"
sudo mkdir -p "${SSL_DIR}"

info "Moving certificate files..."
sudo mv -f "${TMP_CERT_DIR}/${DOMAIN}.pem" "${SSL_DIR}/${DOMAIN}.pem"
sudo mv -f "${TMP_CERT_DIR}/${DOMAIN}-key.pem" "${SSL_DIR}/${DOMAIN}-key.pem"

info "Writing HTTP redirect virtual host: ${HTTP_CONF}"
sudo tee "${HTTP_CONF}" > /dev/null <<EOF
<VirtualHost *:80>
    ServerAdmin ${SERVER_ADMIN}
    ServerName ${DOMAIN}

    RewriteEngine On
    RewriteRule ^/?(.*)$ https://${DOMAIN}/\$1 [R=301,L]

    ErrorLog ${LOG_DIR_EXPR}/${SSL_NAME}_http_error.log
    CustomLog ${LOG_DIR_EXPR}/${SSL_NAME}_http_access.log combined
</VirtualHost>
EOF

info "Writing SSL virtual host: ${SSL_CONF}"
sudo tee "${SSL_CONF}" > /dev/null <<EOF
<VirtualHost *:443>
    ServerAdmin ${SERVER_ADMIN}
    ServerName ${DOMAIN}

#    DocumentRoot /var/www/mylocalhost

    SSLEngine on
    SSLCertificateFile ${SSL_DIR}/${DOMAIN}.pem
    SSLCertificateKeyFile ${SSL_DIR}/${DOMAIN}-key.pem

    # Reverse Proxy for the Express Gateway
    ProxyPreserveHost On
    ProxyAddHeaders On
    RequestHeader set X-Forwarded-Proto "https"
    RequestHeader set X-Forwarded-Port "443"
    RequestHeader set X-Forwarded-Host "${DOMAIN}"
    RequestHeader set X-Forwarded-SSL "on"
    ProxyPass "/" "http://localhost:${BACKEND_PORT}/"
    ProxyPassReverse "/" "http://localhost:${BACKEND_PORT}/"

    ErrorLog ${LOG_DIR_EXPR}/${SSL_NAME}_error.log
    CustomLog ${LOG_DIR_EXPR}/${SSL_NAME}_access.log combined
</VirtualHost>
EOF

info "Updating /etc/hosts..."
TMP_HOSTS="$(mktemp)"
cp /etc/hosts "${TMP_HOSTS}"
remove_domain_from_hosts "${DOMAIN}" "${TMP_HOSTS}"

{
  echo
  echo "# ${DOMAIN}"
  echo "127.0.0.1 ${DOMAIN}"
} >> "${TMP_HOSTS}"

sudo cp "${TMP_HOSTS}" /etc/hosts
rm -f "${TMP_HOSTS}"

if [[ "$WEB_SERVER" == "apache2" ]]; then
  info "Enabling required Apache modules..."
  sudo a2enmod ssl proxy proxy_http rewrite headers >/dev/null

  info "Setting global ServerName..."
  echo "ServerName localhost" | sudo tee /etc/apache2/conf-available/servername.conf >/dev/null
  sudo a2enconf servername >/dev/null

  info "Enabling HTTP site..."
  sudo a2ensite "$(basename "${HTTP_CONF}")" >/dev/null

  info "Enabling SSL site..."
  sudo a2ensite "$(basename "${SSL_CONF}")" >/dev/null

  info "Validating Apache configuration..."
  sudo apache2ctl configtest

  info "Reloading Apache..."
  sudo systemctl reload apache2
else
  info "Validating httpd configuration..."
  sudo httpd -t

  info "Reloading httpd..."
  sudo systemctl reload httpd
fi

echo
echo "=========================================="
echo " Done"
echo "=========================================="
echo "HTTP config : ${HTTP_CONF}"
echo "SSL config  : ${SSL_CONF}"
echo "Certificate : ${SSL_DIR}/${DOMAIN}.pem"
echo "Private key : ${SSL_DIR}/${DOMAIN}-key.pem"
echo "Service     : ${SERVICE_NAME}"
echo
echo "The following entries were added to /etc/hosts:"
echo "127.0.0.1 ${DOMAIN}"
if [[ -n "${LAN_IP}" ]]; then
  echo
  echo "Remote devices on your LAN still need this mapping on their own hosts file or DNS:"
  echo "${LAN_IP} ${DOMAIN}"
fi
echo
echo "If the app still renders links for a different hostname,"
echo "fix the backend base URL/origin configuration as well."
echo
echo "Open this URL:"
echo "https://${DOMAIN}"
