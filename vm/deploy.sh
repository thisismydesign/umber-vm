#!/usr/bin/env bash
# Inside the VM: put the release on stdin into service. A release is a tar of
#   ferrumbase    the binary that prepares the database, and serves unless there is a
#   server        an application's own binary built on the library
#   migrations/   the application's, optional
# One that does not answer gives way to the last one that did; its migrations stay.
set -euo pipefail
umask 022
cd /opt/ferrumbase
exec 9>.lock && flock 9
OLD=$(readlink current || true)
NEW=releases/$(date -u +%Y%m%dT%H%M%S.%3N)
DROP=$NEW
trap 'rm -rf "$DROP"' EXIT

mkdir -p "$NEW"
tar -xmf - -C "$NEW" --no-same-owner --no-same-permissions
[ -e "$NEW/server" ] || ln -s ferrumbase "$NEW/server"
chmod 755 "$NEW/ferrumbase" "$NEW/server"
grep -q '^FERRUMBASE_JWT_SECRET=' /etc/ferrumbase/env || "$NEW/ferrumbase" keys >> /etc/ferrumbase/env

MIGRATIONS=()
[ ! -d "$NEW/migrations" ] || MIGRATIONS=("$PWD/$NEW/migrations")
runuser -u postgres -- env \
  ADMIN_DATABASE_URL=postgres://postgres@%2Frun%2Fpostgresql/postgres \
  DATABASE_URL=postgres://authenticator@%2Frun%2Fpostgresql/postgres \
  "$PWD/$NEW/ferrumbase" migrate "${MIGRATIONS[@]}"

# Synced, or a power cut or a snapshot in the next seconds brings back the release before.
serve() { ln -sfn "$1" current && sync && systemctl restart ferrumbase; }
answers() {
  for _ in {1..100}; do
    curl -fs -m 2 -o /dev/null http://127.0.0.1:8000/healthz && return
    sleep 0.1
  done
  return 1
}
if serve "$NEW" && answers; then
  DROP=$OLD
  echo "serving $NEW"
  exit
fi
LOG=$(journalctl -u ferrumbase -n 20 --no-pager)
if [ -n "$OLD" ]; then serve "$OLD"; else systemctl stop ferrumbase && rm current; fi
printf '%s\n' "$LOG" "$NEW does not answer; ${OLD:+back to }${OLD:-nothing is served}" >&2
answers || true
exit 1
