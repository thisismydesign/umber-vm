#!/usr/bin/env bash
# Inside the VM: put the release on stdin into service. A release is a tar of
#   umber         the binary that prepares the database, and serves unless there is a
#   server        an application's own binary built on the library
#   migrations/   the application's, optional
#   functions/    its functions in TypeScript, optional, with their config.toml beside it; the VM needs Deno
# and holds no links: root would follow them out of it.
# One that does not answer gives way to the last one that did; its migrations stay.
set -euo pipefail
umask 022
cd /opt/umber
exec 9>.lock && flock 9
OLD=$(readlink current || true)
NEW=releases/$(date -u +%Y%m%dT%H%M%S.%3N)
trap 'for RELEASE in releases/*; do [ "$RELEASE" = "$(readlink current)" ] || rm -rf "$RELEASE"; done' EXIT

mkdir -p "$NEW"
tar -xmf - -C "$NEW" --no-same-owner --no-same-permissions
[ -z "$(find "$NEW" ! -type f ! -type d)" ] || { echo "a release holds files and directories only" >&2; exit 1; }
chmod -R go+rX "$NEW"
[ -e "$NEW/server" ] || ln -s umber "$NEW/server"
chmod 755 "$NEW/umber" "$NEW/server"
if command -v deno >/dev/null; then
  mkdir -p "$NEW/functions"
elif [ -d "$NEW/functions" ]; then
  echo "functions/ needs Deno, which /opt/umber-vm/deno.sh installs in this VM" >&2
  exit 1
fi
grep -q '^UMBER_JWT_SECRET=' /etc/umber/env || runuser -u nobody -- "$NEW/umber" keys >> /etc/umber/env

MIGRATIONS=()
[ ! -d "$NEW/migrations" ] || MIGRATIONS=("$PWD/$NEW/migrations")
runuser -u postgres -- env \
  ADMIN_DATABASE_URL=postgres://postgres@%2Frun%2Fpostgresql/postgres \
  DATABASE_URL=postgres://authenticator@%2Frun%2Fpostgresql/postgres \
  "$PWD/$NEW/umber" migrate "${MIGRATIONS[@]}"

# Synced, or a power cut or a snapshot in the next seconds brings back the release before.
serve() { ln -sfn "$1" current && sync && systemctl restart umber; }
answers() {
  for _ in {1..100}; do
    curl -fs -m 2 -o /dev/null http://127.0.0.1:8000/healthz && return
    sleep 0.1
  done
  return 1
}
if serve "$NEW" && answers; then
  echo "serving $NEW"
  exit
fi
LOG=$(journalctl -u umber -n 20 --no-pager)
if [ -n "$OLD" ]; then serve "$OLD"; else systemctl stop umber && rm current; fi
printf '%s\n' "$LOG" "$NEW does not answer; ${OLD:+back to }${OLD:-nothing is served}" >&2
answers || true
exit 1
