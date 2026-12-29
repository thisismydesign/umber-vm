#!/usr/bin/env bash
# Usage: enable-backup.sh <bucket> <age recipient> <count or days> < rclone.conf
set -euo pipefail
cd /opt/umber-vm
BUCKET=${1:?bucket}
RECIPIENT=${2:?age recipient}
KEEP=${3:?count or days}
[[ $BUCKET =~ ^[a-z0-9][a-z0-9-]{1,61}[a-z0-9]$ ]] || { echo "invalid bucket" >&2; exit 1; }
[[ $RECIPIENT =~ ^age1[a-z0-9]+$ ]] || { echo "expected an age public key" >&2; exit 1; }
[[ $KEEP =~ ^[1-9][0-9]{0,7}d?$ ]] || { echo "expected a count or days, e.g. 5 or 30d" >&2; exit 1; }

CONFIG=$(mktemp /etc/umber/backup.XXXXXXXX)
trap 'rm -f "$CONFIG"' EXIT
cat > "$CONFIG"
grep -Fxq '[backup]' "$CONFIG" || { echo "missing [backup] remote" >&2; exit 1; }
if ! command -v age >/dev/null || ! command -v rclone >/dev/null; then
  export DEBIAN_FRONTEND=noninteractive
  apt-get -qq update
  apt-get -y -qq --no-install-recommends install age rclone >/dev/null
  apt-get clean
  rm -rf /var/lib/apt/lists/*
fi
age -r "$RECIPIENT" </dev/null >/dev/null
rclone --config "$CONFIG" lsf --max-depth 1 "backup:$BUCKET" >/dev/null

mv "$CONFIG" /etc/umber/backup.rclone
printf 'BUCKET=%s\nRECIPIENT=%s\nKEEP=%s\n' "$BUCKET" "$RECIPIENT" "$KEEP" > /etc/umber/backup.conf
install -m 644 umber-backup.service umber-backup.timer /etc/systemd/system/
systemctl daemon-reload
systemctl enable --now umber-backup.timer
