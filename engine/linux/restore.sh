#!/bin/bash
# TAK Easy Server: restore a backup made by backup.sh.
# Usage: restore.sh BACKUP_FILE   (a Linux path, or a Windows path such as C:\...)
# Run as the service user. Replaces the current users, devices, data and
# certificates. Keeps this installation's database password.
set -euo pipefail

IN="${1:?backup file required}"
case "$IN" in
  [A-Za-z]:\\*|[A-Za-z]:/*) IN="$(wslpath -u "$IN")" ;;
esac

OTS_DIR="$HOME/ots"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
pg() { (cd /tmp && sudo -u postgres "$@"); }

echo "TES-STEP Checking the backup"
tar -C "$WORK" -xzf "$IN"
if [ ! -f "$WORK/db.dump" ] || [ ! -f "$WORK/ots.tar.gz" ] || [ ! -f "$WORK/tes-backup-format.txt" ]; then
  echo "TES-JSON {\"success\": false, \"error\": \"This is not a TAK Easy Server backup.\"}"
  exit 1
fi

DB_LINE="$(grep -E '^SQLALCHEMY_DATABASE_URI' "$OTS_DIR/config.yml")"

echo "TES-STEP Stopping the server"
sudo systemctl stop opentakserver cot_parser eud_handler eud_handler_ssl mediamtx

echo "TES-STEP Restoring the database"
pg psql -qc "SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE datname='ots' AND pid <> pg_backend_pid();" >/dev/null
pg dropdb --if-exists ots
pg createdb --owner=ots ots
pg psql -d ots -qc 'GRANT ALL ON SCHEMA public TO ots;'
# Extensions need a superuser: create PostGIS here and leave it (and its
# built-in spatial_ref_sys rows) out of the
# restore, which runs as the ots role so ots owns every restored object.
pg psql -d ots -qc 'CREATE EXTENSION IF NOT EXISTS postgis;'
# The postgres user cannot open files in this script's private folder, so
# hand it a copy in a folder of its own.
PGWORK="$(cd /tmp && sudo -u postgres mktemp -d)"
trap 'rm -rf "$WORK"; sudo rm -rf "$PGWORK"' EXIT
sudo install -o postgres -m 600 "$WORK/db.dump" "$PGWORK/db.dump"
pg pg_restore --list "$PGWORK/db.dump" | grep -v -E ' EXTENSION | COMMENT - EXTENSION | TABLE DATA public spatial_ref_sys ' | sudo -u postgres tee "$PGWORK/restore.list" >/dev/null
if ! pg pg_restore --no-owner --role=ots --exit-on-error --single-transaction \
     --use-list="$PGWORK/restore.list" --dbname=ots "$PGWORK/db.dump" 2> "$WORK/restore.err"; then
  cat "$WORK/restore.err" >&2
  echo "TES-JSON {\"success\": false, \"error\": \"The database could not be restored. The server was left stopped; see the log.\"}"
  exit 1
fi

echo "TES-STEP Restoring the server files"
mkdir -p "$WORK/files"
tar -C "$WORK/files" -xzf "$WORK/ots.tar.gz"
for item in "$WORK/files/ots/"*; do
  name="$(basename "$item")"
  case "$name" in
    logs|mediamtx) continue ;;
  esac
  rm -rf "${OTS_DIR:?}/$name"
  cp -a "$item" "$OTS_DIR/$name"
done
# The restored config.yml holds the old installation's database password.
sed -i "s#^SQLALCHEMY_DATABASE_URI.*#${DB_LINE//&/\\&}#" "$OTS_DIR/config.yml"

echo "TES-STEP Starting the server"
sudo systemctl restart nginx
sudo systemctl start mediamtx opentakserver
echo "TES-JSON {\"success\": true}"
