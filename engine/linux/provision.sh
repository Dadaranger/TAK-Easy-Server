#!/bin/bash
# TAK Easy Server: install OpenTAKServer inside the private WSL environment.
#
# Unattended version of the upstream Ubuntu installer
# (https://github.com/brian7704/OpenTAKServer-Installer, GPL-3.0), with
# pinned versions, no prompts, and no ZeroTier or Mumble.
#
# Usage: provision.sh OTS_VERSION UI_VERSION MEDIAMTX_VERSION
# Run as the service user (not root) from the folder holding ./upstream.
# Safe to run again: it repairs and upgrades in place.
set -euo pipefail

OTS_VERSION="${1:?OpenTAKServer version required}"
UI_VERSION="${2:?web UI version required}"
MEDIAMTX_VERSION="${3:?MediaMTX version required}"

HERE="$(pwd)"
UPSTREAM="$HERE/upstream"
OTS_DIR="$HOME/ots"
VENV="$HOME/.opentakserver_venv"
CERT="$OTS_DIR/ca/certs/opentakserver/opentakserver.pem"
KEY="$OTS_DIR/ca/certs/opentakserver/opentakserver.nopass.key"
CA="$OTS_DIR/ca/ca.pem"

export DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=a

step() { echo "TES-STEP $1"; }

if [ "$(id -u)" -eq 0 ]; then
  echo "Run provision.sh as the service user, not root." >&2
  exit 1
fi
if [ ! -d "$UPSTREAM" ]; then
  echo "Missing $UPSTREAM" >&2
  exit 1
fi

step "Waiting for system services"
sudo systemctl is-system-running --wait >/dev/null 2>&1 || true

step "Installing system packages"
sudo apt-get update
sudo -E apt-get install -y \
  curl python3 python3-pip python3-venv python3-dev rabbitmq-server openssl \
  nginx libnginx-mod-stream ffmpeg postgresql-postgis unzip

step "Installing OpenTAKServer $OTS_VERSION"
mkdir -p "$OTS_DIR/logs"
# A plain venv: system Python packages (such as a partial zope namespace)
# can shadow OpenTAKServer's own dependencies.
if [ -f "$VENV/pyvenv.cfg" ] && grep -q "include-system-site-packages = true" "$VENV/pyvenv.cfg"; then
  rm -rf "$VENV"
fi
if [ ! -x "$VENV/bin/python3" ]; then
  python3 -m venv "$VENV"
fi
"$VENV/bin/python3" -m pip install --quiet --upgrade pip setuptools wheel
"$VENV/bin/python3" -m pip install --quiet "opentakserver==$OTS_VERSION"

OTS_PKG="$("$VENV/bin/python3" -c 'import os, opentakserver; print(os.path.dirname(opentakserver.__file__))')"
ots_flask() { (cd "$OTS_PKG" && "$VENV/bin/flask" "$@"); }

step "Writing the server configuration"
ots_flask ots generate-config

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
sed -i -E "s#(postgresql(\+psycopg)?://ots:)[^@]*@#\1${DB_PASSWORD}@#" "$OTS_DIR/config.yml"
sed -i "s/POSTGRESQL_PASSWORD/${DB_PASSWORD}/g" "$OTS_DIR/config.yml"
ots_flask db upgrade

step "Creating the certificate authority"
mkdir -p "$OTS_DIR/ca"
ots_flask ots create-ca
if [ ! -f "$CERT" ] || [ ! -f "$KEY" ] || [ ! -f "$CA" ]; then
  echo "Certificate authority files are missing after create-ca." >&2
  exit 1
fi

fill() {
  # Copy an upstream template and fill in this machine's paths.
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
  curl -fsSL -o "$TMP/mediamtx.tar.gz" \
    "https://github.com/bluenviron/mediamtx/releases/download/v${MEDIAMTX_VERSION}/mediamtx_v${MEDIAMTX_VERSION}_linux_amd64.tar.gz"
  tar -xzf "$TMP/mediamtx.tar.gz" -C "$OTS_DIR/mediamtx" mediamtx
  rm -rf "$TMP"
fi
fill "$UPSTREAM/mediamtx.yml" "$OTS_DIR/mediamtx/mediamtx.yml"
sudo chown "$(id -un):$(id -gn)" "$OTS_DIR/mediamtx/mediamtx.yml"

step "Setting up nginx"
if ! sudo grep -q "streams-enabled" /etc/nginx/nginx.conf; then
  printf '\nstream {\n        include /etc/nginx/streams-enabled/*;\n}\n' | sudo tee -a /etc/nginx/nginx.conf >/dev/null
fi
sudo mkdir -p /etc/nginx/streams-available /etc/nginx/streams-enabled
sudo rm -f /etc/nginx/sites-enabled/* /etc/nginx/streams-enabled/*
for site in ots_http ots_https ots_certificate_enrollment; do
  fill "$UPSTREAM/nginx/$site" "/etc/nginx/sites-available/$site"
  sudo ln -sf "/etc/nginx/sites-available/$site" "/etc/nginx/sites-enabled/$site"
done
for stream in rabbitmq mediamtx; do
  fill "$UPSTREAM/nginx/$stream" "/etc/nginx/streams-available/$stream"
  sudo ln -sf "/etc/nginx/streams-available/$stream" "/etc/nginx/streams-enabled/$stream"
done
sudo nginx -t

step "Installing the web interface $UI_VERSION"
TMP="$(mktemp -d)"
curl -fsSL -o "$TMP/ui.zip" \
  "https://github.com/brian7704/OpenTAKServer-UI/releases/download/${UI_VERSION}/OpenTAKServer-UI-${UI_VERSION}.zip"
sudo rm -rf /var/www/html/opentakserver
sudo unzip -q "$TMP/ui.zip" -d /var/www/html
rm -rf "$TMP"
if [ ! -f /var/www/html/opentakserver/index.html ]; then
  echo "The web interface archive did not contain opentakserver/index.html." >&2
  exit 1
fi
# Folder for device connection packages, served at http://<address>:8080/tes/
sudo mkdir -p /var/www/html/opentakserver/tes
sudo chown "$(id -un):$(id -gn)" /var/www/html/opentakserver/tes

step "Configuring RabbitMQ"
sudo cp "$UPSTREAM/rabbitmq.conf" /etc/rabbitmq/rabbitmq.conf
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
service_unit opentakserver "${VENV}/bin/opentakserver" "Requires=eud_handler.service eud_handler_ssl.service cot_parser.service"
service_unit cot_parser "${VENV}/bin/cot_parser" "PartOf=opentakserver.service"
service_unit eud_handler "${VENV}/bin/eud_handler" "PartOf=opentakserver.service"
service_unit eud_handler_ssl "${VENV}/bin/eud_handler --ssl" "PartOf=opentakserver.service"
service_unit mediamtx "${OTS_DIR}/mediamtx/mediamtx ${OTS_DIR}/mediamtx/mediamtx.yml" ""

step "Starting services"
sudo systemctl daemon-reload
sudo systemctl enable --quiet rabbitmq-server postgresql nginx mediamtx opentakserver cot_parser eud_handler eud_handler_ssl
sudo systemctl restart rabbitmq-server
sudo systemctl restart nginx mediamtx opentakserver

# Record what was installed, for the engine's status command.
cat > "$OTS_DIR/tes-installed.txt" <<EOF
opentakserver=$OTS_VERSION
ui=$UI_VERSION
mediamtx=$MEDIAMTX_VERSION
EOF

echo "TES-STEP-OK provision"
