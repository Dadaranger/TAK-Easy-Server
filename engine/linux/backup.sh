#!/bin/bash
# TAK Easy Server: back up the server's database and data folder.
# Usage: backup.sh OUTPUT_FILE   (a Linux path, or a Windows path such as C:\...)
# Run as the service user.
set -euo pipefail

OUT="${1:?output file required}"
case "$OUT" in
  [A-Za-z]:\\*|[A-Za-z]:/*) OUT="$(wslpath -u "$OUT")" ;;
esac

OTS_DIR="$HOME/ots"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

echo "TES-STEP Saving the database"
(cd /tmp && sudo -u postgres pg_dump --format=custom --dbname=ots) > "$WORK/db.dump"

echo "TES-STEP Saving the server files"
cp "$OTS_DIR/tes-installed.txt" "$WORK/" 2>/dev/null || touch "$WORK/tes-installed.txt"
date -u +%Y-%m-%dT%H:%M:%SZ > "$WORK/created.txt"
echo "1" > "$WORK/tes-backup-format.txt"
tar -C "$HOME" \
  --exclude='ots/logs' \
  --exclude='ots/mediamtx/mediamtx' \
  --exclude='ots/mediamtx/recordings' \
  -czf "$WORK/ots.tar.gz" ots

mkdir -p "$(dirname "$OUT")"
tar -C "$WORK" -czf "$OUT" db.dump ots.tar.gz created.txt tes-backup-format.txt tes-installed.txt
echo "TES-JSON {\"success\": true, \"bytes\": $(stat -c %s "$OUT")}"
