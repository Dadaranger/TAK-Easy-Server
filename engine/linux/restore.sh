#!/bin/bash
# TAK Easy Server: restore a backup made by backup.sh.
#
# Usage: restore.sh BACKUP_FILE     (a Linux path, or a Windows path such as C:\...)
# Reads the passphrase from the first line of standard input.
#
# Replaces the current users, devices, data and certificates. A wrong
# passphrase or a changed file is refused before anything is touched, and
# only an allowlist of settings is taken from the backup (security review F13).
# Run as the service user.
set -euo pipefail

IN="${1:?backup file required}"
case "$IN" in
  [A-Za-z]:\\*|[A-Za-z]:/*) IN="$(wslpath -u "$IN")" ;;
esac
IFS= read -r PASSPHRASE || true

HERE="$(pwd)"
OTS_DIR="$HOME/ots"
CONFIG="$OTS_DIR/config.yml"
PY="$HOME/.opentakserver_venv/bin/python3"
WORK="$(mktemp -d)"
chmod 700 "$WORK"
PGWORK=""
cleanup() { rm -rf "$WORK"; if [ -n "$PGWORK" ]; then sudo rm -rf "$PGWORK"; fi; }
trap cleanup EXIT
pg() { (cd /tmp && sudo -u postgres "$@"); }
fail() { echo "TES-JSON {\"success\": false, \"error\": \"$1\"}"; exit 1; }

# Settings that belong to the backed-up server: its secrets must match the
# restored password hashes, sessions and certificate authority.
SETTINGS_FROM_BACKUP=(SECRET_KEY SECURITY_PASSWORD_SALT SECURITY_TOTP_SECRETS OTS_CA_PASSWORD OTS_NODE_ID)

echo "TES-STEP Checking the backup"
export GNUPGHOME="$WORK/gnupg"
mkdir -m 700 "$GNUPGHOME"
# OpenPGP's integrity check makes gpg fail on a wrong passphrase or any change to the file.
if ! printf '%s' "$PASSPHRASE" | gpg --batch --quiet --pinentry-mode loopback --passphrase-fd 0 \
     --decrypt --output "$WORK/backup.tar" "$IN" 2>"$WORK/gpg.err"; then
  cat "$WORK/gpg.err" >&2
  fail "Wrong passphrase, or this is not a TAK Easy Server backup."
fi
tar -C "$WORK" -xf "$WORK/backup.tar" db.dump ots.tar.gz tes-backup-format.txt 2>/dev/null \
  || fail "This is not a TAK Easy Server backup."
[ "$(cat "$WORK/tes-backup-format.txt")" = "2" ] || fail "This backup was made by a different version of TAK Easy Server."
mkdir -p "$WORK/files"
tar -C "$WORK/files" --no-same-owner -xzf "$WORK/ots.tar.gz"
[ -f "$WORK/files/ots/config.yml" ] && [ -f "$WORK/files/ots/ca/ca.pem" ] || fail "The backup is missing the server's settings or certificates."

echo "TES-STEP Stopping the server"
sudo systemctl stop opentakserver cot_parser eud_handler_ssl mediamtx

echo "TES-STEP Restoring the database"
pg psql -qc "SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE datname='ots' AND pid <> pg_backend_pid();" >/dev/null
pg dropdb --if-exists ots
pg createdb --owner=ots ots
pg psql -d ots -qc 'GRANT ALL ON SCHEMA public TO ots;'
# Extensions need a superuser: create PostGIS here and leave it (and its
# built-in spatial_ref_sys rows) out of the restore, which runs as the ots
# role so ots owns every restored object.
pg psql -d ots -qc 'CREATE EXTENSION IF NOT EXISTS postgis;'
# The postgres user cannot open files in this script's private folder, so
# hand it a copy in a folder of its own.
PGWORK="$(cd /tmp && sudo -u postgres mktemp -d)"
sudo install -o postgres -m 600 "$WORK/db.dump" "$PGWORK/db.dump"
pg pg_restore --list "$PGWORK/db.dump" | grep -v -E ' EXTENSION | COMMENT - EXTENSION | TABLE DATA public spatial_ref_sys ' | sudo -u postgres tee "$PGWORK/restore.list" >/dev/null
if ! pg pg_restore --no-owner --role=ots --exit-on-error --single-transaction \
     --use-list="$PGWORK/restore.list" --dbname=ots "$PGWORK/db.dump" 2> "$WORK/restore.err"; then
  cat "$WORK/restore.err" >&2
  fail "The database could not be restored. The server was left stopped; see the log."
fi

echo "TES-STEP Restoring the server files"
for item in "$WORK/files/ots/"*; do
  name="$(basename "$item")"
  case "$name" in
    # This installation keeps its own settings file, logs and programs.
    config.yml|logs|mediamtx|tes-installed.txt) continue ;;
  esac
  rm -rf "${OTS_DIR:?}/$name"
  cp -a "$item" "$OTS_DIR/$name"
done
chmod -R go-rwx "$OTS_DIR/ca"
"$PY" "$HERE/tes_config.py" "$CONFIG" copy-from "$WORK/files/ots/config.yml" "${SETTINGS_FROM_BACKUP[@]}"

echo "TES-STEP Starting the server"
sudo systemctl restart nginx
sudo systemctl start mediamtx opentakserver
echo "TES-JSON {\"success\": true}"
