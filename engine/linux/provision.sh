#!/bin/bash
# TAK Easy Server: install OpenTAKServer inside the private WSL environment.
#
# Unattended version of the upstream Ubuntu installer
# (https://github.com/brian7704/OpenTAKServer-Installer, GPL-3.0), with
# pinned and hash-checked downloads, no prompts, no ZeroTier or Mumble, and
# the hardening from docs/security-review.md.
#
# Usage: provision.sh OTS_VERSION UI_VERSION MEDIAMTX_VERSION UI_SHA256 MEDIAMTX_SHA256
# Run as the service user (not root) from the folder holding ./upstream.
# Safe to run again: it repairs and upgrades in place.
set -euo pipefail

OTS_VERSION="${1:?OpenTAKServer version required}"
UI_VERSION="${2:?web UI version required}"
MEDIAMTX_VERSION="${3:?MediaMTX version required}"
UI_SHA256="${4:?web UI SHA-256 required}"
MEDIAMTX_SHA256="${5:?MediaMTX SHA-256 required}"

HERE="$(pwd)"
UPSTREAM="$HERE/upstream"
OTS_DIR="$HOME/ots"
VENV="$HOME/.opentakserver_venv"
CONFIG="$OTS_DIR/config.yml"
CERT="$OTS_DIR/ca/certs/opentakserver/opentakserver.pem"
KEY="$OTS_DIR/ca/certs/opentakserver/opentakserver.nopass.key"
CA="$OTS_DIR/ca/ca.pem"

export DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=a

step() { echo "TES-STEP $1"; }

download() {
  # download URL FILE SHA256: fetch over HTTPS and refuse anything that does
  # not match the pinned hash (security review F8).
  curl -fsSL --proto '=https' --tlsv1.2 -o "$2" "$1"
  if ! echo "$3  $2" | sha256sum --check --status; then
    echo "Checksum mismatch for $1" >&2
    exit 1
  fi
}

if [ "$(id -u)" -eq 0 ]; then
  echo "Run provision.sh as the service user, not root." >&2
  exit 1
fi
for needed in "$UPSTREAM" "$HERE/nginx" "$HERE/systemd" "$HERE/requirements.lock"; do
  if [ ! -e "$needed" ]; then
    echo "Missing $needed" >&2
    exit 1
  fi
done

step "Waiting for system services"
sudo systemctl is-system-running --wait >/dev/null 2>&1 || true

step "Installing system packages"
sudo apt-get update
sudo -E apt-get install -y \
  curl python3 python3-pip python3-venv python3-dev rabbitmq-server openssl \
  nginx libnginx-mod-stream ffmpeg postgresql-postgis unzip gnupg

step "Installing OpenTAKServer $OTS_VERSION"
mkdir -p "$OTS_DIR/logs"
chmod 700 "$OTS_DIR"
# A plain venv: system Python packages (such as a partial zope namespace)
# can shadow OpenTAKServer's own dependencies.
if [ -f "$VENV/pyvenv.cfg" ] && grep -q "include-system-site-packages = true" "$VENV/pyvenv.cfg"; then
  rm -rf "$VENV"
fi
if [ ! -x "$VENV/bin/python3" ]; then
  python3 -m venv "$VENV"
fi
# Every package, including dependencies, is pinned and hash-checked.
if ! grep -q "^opentakserver==$OTS_VERSION " "$HERE/requirements.lock"; then
  echo "requirements.lock does not pin opentakserver==$OTS_VERSION" >&2
  exit 1
fi
"$VENV/bin/python3" -m pip install --quiet --require-hashes --no-deps -r "$HERE/requirements.lock"
"$VENV/bin/python3" -m pip check

PY="$VENV/bin/python3"
OTS_PKG="$("$PY" -c 'import os, opentakserver; print(os.path.dirname(opentakserver.__file__))')"
ots_flask() { (cd "$OTS_PKG" && "$VENV/bin/flask" "$@"); }
config() { "$PY" "$HERE/tes_config.py" "$CONFIG" "$@"; }

step "Writing the server configuration"
ots_flask ots generate-config
chmod 600 "$CONFIG"
# Browsers send the sign-in cookie only to this server, only over HTTPS
# (security review F15). No plain TCP listener (F1).
config set SESSION_COOKIE_SAMESITE=Strict SESSION_COOKIE_SECURE=true \
  REMEMBER_COOKIE_SAMESITE=Strict REMEMBER_COOKIE_SECURE=true \
  OTS_ENABLE_TCP_STREAMING_PORT=false
# A certificate-authority password of this install's own, set before the CA
# exists (F7). Connection packages carry it to devices.
if [ ! -f "$CA" ]; then
  config set-if-default OTS_CA_PASSWORD atakatak "$(openssl rand -hex 16)" >/dev/null
fi

step "Setting up the database"
sudo systemctl enable --now postgresql
pg() { (cd /tmp && sudo -u postgres psql "$@"); }
DB_PASSWORD="$(openssl rand -hex 16)"
if [ "$(pg -tXAc "SELECT 1 FROM pg_roles WHERE rolname='ots'")" = "1" ]; then
  pg -qc "ALTER ROLE ots WITH LOGIN PASSWORD '$DB_PASSWORD';"
else
  pg -qc "CREATE ROLE ots WITH LOGIN PASSWORD '$DB_PASSWORD';"
fi
if [ "$(pg -tXAc "SELECT 1 FROM pg_database WHERE datname='ots'")" != "1" ]; then
  pg -qc "CREATE DATABASE ots OWNER ots;"
fi
pg -qc 'GRANT ALL PRIVILEGES ON DATABASE "ots" TO ots;'
pg -d ots -qc 'GRANT ALL ON SCHEMA public TO ots;'
pg -d ots -qc 'CREATE EXTENSION IF NOT EXISTS postgis;'

# Point config.yml at the database with the current password. On a first
# install it holds the POSTGRESQL_PASSWORD placeholder; on a rerun it holds
# the previous password, which was just replaced.
sed -i -E "s#(postgresql(\+psycopg)?://ots:)[^@]*@#\1${DB_PASSWORD}@#" "$CONFIG"
sed -i "s/POSTGRESQL_PASSWORD/${DB_PASSWORD}/g" "$CONFIG"
ots_flask db upgrade

# The administrator gets a random password before the server's first start,
# so the well-known default never exists (F3). The app asks for a real one.
echo '{"action": "ensure-admin"}' | "$PY" "$HERE/tes_admin.py" | grep '^TES-JSON' | grep -q '"success": true'

step "Creating the certificate authority"
mkdir -p "$OTS_DIR/ca"
ots_flask ots create-ca
if [ ! -f "$CERT" ] || [ ! -f "$KEY" ] || [ ! -f "$CA" ]; then
  echo "Certificate authority files are missing after create-ca." >&2
  exit 1
fi
chmod -R go-rwx "$OTS_DIR/ca"

fill() {
  # Copy a template and fill in this machine's paths.
  sudo cp "$1" "$2"
  sudo sed -i \
    -e "s~SERVER_CERT_FILE~${CERT}~g" \
    -e "s~SERVER_KEY_FILE~${KEY}~g" \
    -e "s~CA_CERT_FILE~${CA}~g" \
    -e "s~OTS_FOLDER~${OTS_DIR}~g" \
    "$2"
}

step "Installing MediaMTX $MEDIAMTX_VERSION"
mkdir -p "$OTS_DIR/mediamtx/recordings"
if [ ! -x "$OTS_DIR/mediamtx/mediamtx" ] || ! "$OTS_DIR/mediamtx/mediamtx" --version 2>/dev/null | grep -q "v$MEDIAMTX_VERSION"; then
  TMP="$(mktemp -d)"
  download "https://github.com/bluenviron/mediamtx/releases/download/v${MEDIAMTX_VERSION}/mediamtx_v${MEDIAMTX_VERSION}_linux_amd64.tar.gz" \
    "$TMP/mediamtx.tar.gz" "$MEDIAMTX_SHA256"
  tar -xzf "$TMP/mediamtx.tar.gz" -C "$OTS_DIR/mediamtx" mediamtx
  rm -rf "$TMP"
fi
fill "$UPSTREAM/mediamtx.yml" "$OTS_DIR/mediamtx/mediamtx.yml"
sudo chown "$(id -un):$(id -gn)" "$OTS_DIR/mediamtx/mediamtx.yml"
# Every MediaMTX listener on this machine only: the web map reaches video
# through nginx on 443, and nothing else is opened in the firewall.
sed -i -E 's/^([A-Za-z]+Address): :([0-9]+)$/\1: 127.0.0.1:\2/' "$OTS_DIR/mediamtx/mediamtx.yml"
# Errors also go to the service log, so a failed start shows up in diagnostics.
sed -i 's/^logDestinations: \[file\]$/logDestinations: [stdout, file]/' "$OTS_DIR/mediamtx/mediamtx.yml"
if grep -qE '^[A-Za-z]+Address: :[0-9]+$' "$OTS_DIR/mediamtx/mediamtx.yml"; then
  echo "A MediaMTX listener is still open to the network." >&2
  exit 1
fi

step "Installing the web interface $UI_VERSION"
TMP="$(mktemp -d)"
download "https://github.com/brian7704/OpenTAKServer-UI/releases/download/${UI_VERSION}/OpenTAKServer-UI-${UI_VERSION}.zip" \
  "$TMP/ui.zip" "$UI_SHA256"
sudo rm -rf /var/www/html/opentakserver
sudo unzip -q "$TMP/ui.zip" -d /var/www/html
rm -rf "$TMP"
if [ ! -f /var/www/html/opentakserver/index.html ]; then
  echo "The web interface archive did not contain opentakserver/index.html." >&2
  exit 1
fi
# Folder for device connection packages, served at http://<address>:8080/tes/
# and emptied of anything older than 15 minutes (F5).
sudo mkdir -p /var/www/html/opentakserver/tes
sudo chown "$(id -un):$(id -gn)" /var/www/html/opentakserver/tes
chmod 755 /var/www/html/opentakserver/tes

step "Setting up nginx"
if ! sudo grep -q "streams-enabled" /etc/nginx/nginx.conf; then
  printf '\nstream {\n        include /etc/nginx/streams-enabled/*;\n}\n' | sudo tee -a /etc/nginx/nginx.conf >/dev/null
fi
sudo mkdir -p /etc/nginx/streams-available /etc/nginx/streams-enabled /etc/nginx/snippets
sudo rm -f /etc/nginx/sites-enabled/* /etc/nginx/streams-enabled/*
sudo cp "$HERE/nginx/tes-limits.conf" /etc/nginx/conf.d/tes-limits.conf
sudo cp "$HERE/nginx/tes-login.conf" /etc/nginx/snippets/tes-login.conf
sudo cp "$HERE/nginx/tes-headers.conf" /etc/nginx/snippets/tes-headers.conf
# Plain HTTP serves only connection packages (F4).
sudo cp "$HERE/nginx/tes_http" /etc/nginx/sites-available/tes_http
sudo ln -sf /etc/nginx/sites-available/tes_http /etc/nginx/sites-enabled/tes_http
for site in ots_https ots_certificate_enrollment; do
  fill "$UPSTREAM/nginx/$site" "/etc/nginx/sites-available/$site"
  sudo ln -sf "/etc/nginx/sites-available/$site" "/etc/nginx/sites-enabled/$site"
done
# Rate limits on web sign-in and certificate enrollment (F6).
sudo sed -i '/server_name opentakserver_443;/a\        include snippets/tes-login.conf;\n        include snippets/tes-headers.conf;' /etc/nginx/sites-available/ots_https
sudo sed -i '/server_name opentakserver_8446;/a\    limit_req zone=tes_enroll burst=10 nodelay;' /etc/nginx/sites-available/ots_certificate_enrollment
sudo grep -q 'tes-login.conf' /etc/nginx/sites-available/ots_https
sudo grep -q 'tes-headers.conf' /etc/nginx/sites-available/ots_https
sudo grep -q 'zone=tes_enroll' /etc/nginx/sites-available/ots_certificate_enrollment
# The upstream TLS fronts for video (8322, 1936) and MQTT (8883) are not
# enabled: the firewall does not open them, so they would only widen what
# listens on the network.
sudo nginx -t

step "Configuring RabbitMQ"
# The message broker serves only this machine.
sudo cp "$UPSTREAM/rabbitmq.conf" /etc/rabbitmq/rabbitmq.conf
sudo sed -i 's/^mqtt.listeners.tcp.default = 1883$/mqtt.listeners.tcp.default = 127.0.0.1:1883/' /etc/rabbitmq/rabbitmq.conf
printf '\nlisteners.tcp.default = 127.0.0.1:5672\ndistribution.listener.interface = 127.0.0.1\n' | sudo tee -a /etc/rabbitmq/rabbitmq.conf >/dev/null
sudo grep -q '^mqtt.listeners.tcp.default = 127.0.0.1:1883$' /etc/rabbitmq/rabbitmq.conf
# RabbitMQ starts its own Erlang port mapper on loopback; the system-wide
# epmd socket would listen on every interface, so it is switched off.
# The node is named after localhost so it finds that port mapper on loopback.
printf 'NODENAME=rabbit@localhost\nERL_EPMD_ADDRESS=127.0.0.1\n' | sudo tee /etc/rabbitmq/rabbitmq-env.conf >/dev/null
sudo rm -rf /etc/systemd/system/epmd.socket.d
sudo rabbitmq-plugins enable --offline rabbitmq_mqtt rabbitmq_auth_backend_http >/dev/null

step "Creating system services"
USER_NAME="$(id -un)"
service_unit() {
  # name, command, extra [Unit] lines
  sudo tee "/etc/systemd/system/$1.service" >/dev/null <<EOF
[Unit]
Wants=network.target rabbitmq-server.service
After=network.target rabbitmq-server.service postgresql.service
$3
[Service]
User=${USER_NAME}
WorkingDirectory=${OTS_DIR}
ExecStart=$2
Restart=always
RestartSec=5s
StandardOutput=append:${OTS_DIR}/logs/opentakserver.log
StandardError=append:${OTS_DIR}/logs/opentakserver.log
[Install]
WantedBy=multi-user.target
EOF
}
# No eud_handler.service: OpenTAKServer's plain TCP listener (port 8088) has
# no authentication, so it is never installed or started (F1).
if [ -f /etc/systemd/system/eud_handler.service ]; then
  sudo systemctl disable --now eud_handler >/dev/null 2>&1 || true
  sudo rm -f /etc/systemd/system/eud_handler.service
fi
service_unit opentakserver "${VENV}/bin/opentakserver" "Requires=eud_handler_ssl.service cot_parser.service"
service_unit cot_parser "${VENV}/bin/cot_parser" "PartOf=opentakserver.service"
service_unit eud_handler_ssl "${VENV}/bin/eud_handler --ssl" "PartOf=opentakserver.service"
service_unit mediamtx "${OTS_DIR}/mediamtx/mediamtx ${OTS_DIR}/mediamtx/mediamtx.yml" ""
sudo cp "$HERE/systemd/tes-package-cleanup.service" "$HERE/systemd/tes-package-cleanup.timer" /etc/systemd/system/

step "Starting services"
sudo systemctl daemon-reload
sudo systemctl enable --quiet rabbitmq-server postgresql nginx mediamtx opentakserver cot_parser eud_handler_ssl tes-package-cleanup.timer
sudo systemctl stop rabbitmq-server
sudo systemctl disable --now epmd.socket epmd.service >/dev/null 2>&1 || true
sudo systemctl mask epmd.socket epmd.service >/dev/null 2>&1 || true
sudo pkill -x epmd || true
sudo systemctl start rabbitmq-server
sudo systemctl restart nginx mediamtx opentakserver
sudo systemctl start tes-package-cleanup.timer

# Record what was installed, for the engine's status command.
cat > "$OTS_DIR/tes-installed.txt" <<EOF
opentakserver=$OTS_VERSION
ui=$UI_VERSION
mediamtx=$MEDIAMTX_VERSION
EOF

echo "TES-STEP-OK provision"
