#!/bin/bash
# TAK Easy Server: back up the server's database and data folder.
#
# Usage: backup.sh OUTPUT_FILE      (a Linux path, or a Windows path such as C:\...)
# Reads the passphrase from the first line of standard input.
#
# The backup is encrypted and authenticated with the passphrase (OpenPGP
# symmetric encryption, AES-256), because it holds the CA private key,
# password hashes and the team's full history (security review F7, F13).
# Run as the service user.
set -euo pipefail

OUT="${1:?output file required}"
case "$OUT" in
  [A-Za-z]:\\*|[A-Za-z]:/*) OUT="$(wslpath -u "$OUT")" ;;
esac

IFS= read -r PASSPHRASE || true
if [ "${#PASSPHRASE}" -lt 10 ]; then
  echo "TES-JSON {\"success\": false, \"error\": \"The backup passphrase needs at least 10 characters.\"}"
  exit 1
fi

OTS_DIR="$HOME/ots"
WORK="$(mktemp -d)"
chmod 700 "$WORK"
trap 'rm -rf "$WORK"' EXIT

echo "TES-STEP Saving the database"
(cd /tmp && sudo -u postgres pg_dump --format=custom --dbname=ots) > "$WORK/db.dump"

echo "TES-STEP Saving the server files"
cp "$OTS_DIR/tes-installed.txt" "$WORK/" 2>/dev/null || touch "$WORK/tes-installed.txt"
date -u +%Y-%m-%dT%H:%M:%SZ > "$WORK/created.txt"
echo "2" > "$WORK/tes-backup-format.txt"
tar -C "$HOME" \
  --exclude='ots/logs' \
  --exclude='ots/mediamtx/mediamtx' \
  --exclude='ots/mediamtx/recordings' \
  -czf "$WORK/ots.tar.gz" ots
tar -C "$WORK" -cf "$WORK/backup.tar" db.dump ots.tar.gz created.txt tes-backup-format.txt tes-installed.txt

echo "TES-STEP Encrypting the backup"
mkdir -p "$(dirname "$OUT")"
export GNUPGHOME="$WORK/gnupg"
mkdir -m 700 "$GNUPGHOME"
printf '%s' "$PASSPHRASE" | gpg --batch --quiet --yes --pinentry-mode loopback --passphrase-fd 0 \
  --symmetric --cipher-algo AES256 --s2k-mode 3 --s2k-digest-algo SHA512 --s2k-count 65011712 \
  --compress-algo none --output "$OUT" "$WORK/backup.tar"
echo "TES-JSON {\"success\": true, \"bytes\": $(stat -c %s "$OUT")}"
