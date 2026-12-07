#!/bin/bash
# TAK Easy Server: first-boot setup of the private WSL environment.
# Runs as root. Creates the service user, allows it passwordless sudo,
# and turns on systemd. Safe to run more than once.
set -euo pipefail

SERVICE_USER="${1:-ots}"
export DEBIAN_FRONTEND=noninteractive

apt-get update
apt-get install -y --no-install-recommends curl wget ca-certificates sudo unzip

if ! id "$SERVICE_USER" >/dev/null 2>&1; then
  useradd --create-home --shell /bin/bash --groups sudo "$SERVICE_USER"
fi

echo "$SERVICE_USER ALL=(ALL) NOPASSWD:ALL" > "/etc/sudoers.d/$SERVICE_USER"
chmod 440 "/etc/sudoers.d/$SERVICE_USER"

# systemd and the default user only take effect after the distro restarts.
cat > /etc/wsl.conf <<EOF
[boot]
systemd=true

[user]
default=$SERVICE_USER
EOF

echo "TES-STEP-OK setup-root"
