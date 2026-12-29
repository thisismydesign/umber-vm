#!/usr/bin/env bash
# Creates a VM as the README says, tries what it promises and removes it. Usage: test/vm.sh [release]
# Without a release it is the latest Umber.
set -euo pipefail
cd "$(dirname "$0")/.."
VM=umber-test
DENO_VM=umber-test-deno
NEIGHBOUR=umber-test-neighbour
for TAKEN in "$VM" "$DENO_VM" "$NEIGHBOUR"; do
  ! sudo incus info "$TAKEN" </dev/null >/dev/null 2>&1 || { echo "$TAKEN exists; another test may be using it" >&2; exit 1; }
done
WORK=$(mktemp -d)
RELEASE=${1:-$WORK/release}
finish() {
  STATUS=$?
  [ $STATUS = 0 ] || in_vm journalctl _SYSTEMD_UNIT=umber.service + SYSLOG_IDENTIFIER=postgres + UNIT=umber.service -n 40 --no-pager || true
  wait
  sudo incus delete -f "$VM" </dev/null || true
  sudo incus delete -f "$DENO_VM" </dev/null 2>/dev/null || true
  sudo incus delete -f "$NEIGHBOUR" </dev/null 2>/dev/null || true
  rm -rf "$WORK" ~/.ssh/"$VM"-ci{,.pub} ~/.ssh/"$DENO_VM"-ci{,.pub}
  exit $STATUS
}
trap finish EXIT

in_vm() { sudo incus exec "$VM" -- "$@" </dev/null; }
in_neighbour() { sudo incus exec "$NEIGHBOUR" -- "$@" </dev/null; }
addresses() { sudo incus query "/1.0/instances/$1/state" </dev/null | jq -r '.network[].addresses[] | select(.scope == "global").address'; }
sql() { in_vm runuser -u postgres -- psql -XAtc "$1"; }
answers() {
  for _ in {1..60}; do
    in_vm curl -fs -m 2 -o /dev/null http://127.0.0.1:8000/healthz && return
    sleep 1
  done
  fail "nothing answers"
}
greeting() { sudo incus exec "$1" -- curl -fsS -m 60 "http://127.0.0.1:8000/functions/v1/greet${2:-}" </dev/null; }
current() { in_vm readlink /opt/umber/current; }
check() { echo "== $1"; }
fail() { echo "FAILED: $1" >&2; exit 1; }
refused() { if "$@" >"$WORK/output" 2>&1; then cat "$WORK/output"; fail "not refused: $*"; fi; }

if [ $# = 0 ]; then
  cp -R test/release "$RELEASE"
  curl -fsSL https://github.com/thisismydesign/umber/releases/latest/download/umber-x86_64-linux.tar.gz | tar -xz -C "$RELEASE"
fi

check "a host that lacks something is told"
mkdir "$WORK/bin"
printf '#!/bin/sh\necho "dd (uutils coreutils)"\n' > "$WORK/bin/dd"
printf '#!/bin/sh\nexit 1\n' > "$WORK/bin/tailscale"
chmod +x "$WORK"/bin/*
refused env PATH="$WORK/bin:$PATH" host/create-vm.sh "$VM" http://localhost:3000
[ "$(grep -cE '^- (GNU dd|Tailscale)' "$WORK/output")" = 2 ] || { cat "$WORK/output"; fail "not told what is missing"; }

check "a VM from nothing"
host/create-vm.sh "$VM" http://localhost:3000
host/create-vm.sh --deno "$DENO_VM" http://localhost:3000 >"$WORK/deno" 2>&1 &
CREATION=$!

check "a release"
host/deploy.sh "$VM" "$RELEASE"
answers
SERVING=$(current)

check "a release that does not answer gives way to the last"
cp -R "$RELEASE" "$WORK/broken"
printf '#!/bin/sh\nexit 1\n' > "$WORK/broken/server"
refused host/deploy.sh "$VM" "$WORK/broken"
answers
[ "$(current)" = "$SERVING" ] || fail "serving $(current), not $SERVING"

check "a release with a link in it is refused"
cp -R "$RELEASE" "$WORK/linked"
ln -sf /etc/umber/env "$WORK/linked/server"
refused host/deploy.sh "$VM" "$WORK/linked"
[ "$(in_vm stat -c %a /etc/umber/env)" = 600 ] || fail "the link was followed"
[ "$(current)" = "$SERVING" ] || fail "serving $(current), not $SERVING"

check "a deploy killed as the release starts leaves one that serves"
cp -R "$RELEASE" "$WORK/slow"
rm -f "$WORK/slow/server"
printf '#!/bin/sh\nsleep 5\nexec /opt/umber/current/umber serve\n' > "$WORK/slow/server"
host/deploy.sh "$VM" "$WORK/slow" >"$WORK/output" 2>&1 &
until [ "$(current)" != "$SERVING" ]; do sleep 0.2; done
in_vm pkill -TERM -f /opt/umber-vm/deploy.sh
refused wait $!
in_vm systemctl restart umber
answers
SERVING=$(current)

check "a migration that fails switches nothing"
cp -R "$RELEASE" "$WORK/unmigrated"
mkdir -p "$WORK/unmigrated/migrations"
echo "select nonsense;" > "$WORK/unmigrated/migrations/20991231000000_broken.sql"
refused host/deploy.sh "$VM" "$WORK/unmigrated"
answers
[ "$(current)" = "$SERVING" ] || fail "serving $(current), not $SERVING"

check "CI's key deploys and does nothing else"
IP=$(addresses "$VM" | grep -F .)
AS_CI=(ssh -i ~/.ssh/"$VM"-ci -o BatchMode=yes -o IdentitiesOnly=yes -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR "root@$IP")
cp -R "$RELEASE" "$WORK/private"
chmod -R go= "$WORK/private"
tar -cf - -C "$WORK/private" . | "${AS_CI[@]}"
[ "$(current)" != "$SERVING" ] || fail "nothing new is served"
refused "${AS_CI[@]}" touch /root/reached </dev/null
in_vm test ! -e /root/reached || fail "the key ran a command"
answers

check "the VM reaches the internet and nothing nearer; only the host reaches the VM"
sudo incus launch images:debian/13 "$NEIGHBOUR" --vm -c limits.memory=512MiB </dev/null
for _ in {1..60}; do
  NEAR=$(addresses "$NEIGHBOUR")
  [[ $NEAR == *.* && $NEAR == *:* ]] && in_neighbour true 2>/dev/null && break
  sleep 1
done
in_neighbour systemd-run -q systemd-socket-activate --accept -l 22 cat
in_vm timeout 5 bash -c "</dev/tcp/deb.debian.org/443"
for ADDRESS in $(hostname -I) $NEAR; do
  timeout 5 bash -c "</dev/tcp/$ADDRESS/22" || fail "nothing to reach at $ADDRESS"
  refused in_vm timeout 5 bash -c "</dev/tcp/$ADDRESS/22"
done
for ADDRESS in $(addresses "$VM"); do
  timeout 5 bash -c "</dev/tcp/$ADDRESS/22" || fail "the host does not reach $ADDRESS"
  refused in_neighbour timeout 5 bash -c "</dev/tcp/$ADDRESS/22"
done

check "a VM cannot take its neighbour's address"
THEIRS=$(grep -F . <<<"$NEAR")
GATEWAY=$(in_vm ip -j route show default | jq -r '.[0].gateway')
in_vm ip address add "$THEIRS/32" dev enp5s0
in_vm ip neigh flush dev enp5s0
refused in_vm curl -s -m 2 --interface "$THEIRS" "http://$GATEWAY"
[[ $(ip neigh show "$THEIRS") != *$(in_vm cat /sys/class/net/enp5s0/address)* ]] || fail "the host takes the VM for its neighbour"
in_vm ip address delete "$THEIRS/32" dev enp5s0

check "PostgreSQL is there for the service alone"
[ -z "$(in_vm ss -Hltn 'sport = :5432')" ] || fail "PostgreSQL listens on the network"
refused in_vm runuser -u umber -- psql -U postgres -d postgres -c "select 1"
refused in_vm runuser -u nobody -- psql -U authenticator -d postgres -c "select 1"

check "functions in TypeScript are refused without Deno, and run once it is there"
SERVING=$(current)
cp -R "$RELEASE" "$WORK/greeting"
cp -R test/functions "$WORK/greeting/functions"
printf '[functions.greet]\nverify_jwt = false\n' > "$WORK/greeting/config.toml"
refused host/deploy.sh "$VM" "$WORK/greeting"
grep -q "needs Deno" "$WORK/output" || fail "not told that Deno is missing"
[ "$(current)" = "$SERVING" ] || fail "serving $(current), not $SERVING"
in_vm /opt/umber-vm/deno.sh
in_vm sh -c 'echo NAME=reader > /etc/umber/functions.env'
in_vm systemctl restart umber
answers
host/deploy.sh "$VM" "$WORK/greeting"
[ "$(greeting "$VM")" = "hello reader" ] || fail "no greeting"

check "functions go back with a release that does not answer"
cp -R "$WORK/greeting" "$WORK/rude"
printf '#!/bin/sh\nexit 1\n' > "$WORK/rude/server"
echo 'Deno.serve(() => new Response("go away"));' > "$WORK/rude/functions/greet/index.ts"
refused host/deploy.sh "$VM" "$WORK/rude"
[ "$(greeting "$VM")" = "hello reader" ] || fail "no greeting"

check "a function finishes while the server restarts"
greeting "$VM" "?after=3000" > "$WORK/slow-greeting" &
SLOW=$!
sleep 1
in_vm systemctl restart umber
wait $SLOW
[ "$(cat "$WORK/slow-greeting")" = "hello reader" ] || fail "it was cut off"

check "a function that takes too much memory goes alone"
STARTED=$(in_vm systemctl show umber -p MainPID)
refused greeting "$VM" "?mebibytes=4096"
[ "$(greeting "$VM")" = "hello reader" ] || fail "no greeting"
[ "$(in_vm systemctl show umber -p MainPID)" = "$STARTED" ] || fail "the server went with it"

check "a VM made with --deno runs functions"
wait $CREATION || { cat "$WORK/deno"; fail "no VM"; }
host/deploy.sh "$DENO_VM" "$WORK/greeting"
[ "$(greeting "$DENO_VM")" = "hello stranger" ] || fail "no greeting"

check "a snapshot brings back the data"
sql "create table public.snapshot as select 'before' as value" >/dev/null
sudo incus snapshot create "$VM" before-test </dev/null
sql "update public.snapshot set value = 'after'" >/dev/null
sudo incus snapshot restore "$VM" before-test </dev/null
until in_vm true 2>/dev/null; do sleep 1; done
answers
[ "$(sql 'select value from public.snapshot')" = before ] || fail "the data is not from before"

check "daily encrypted backups, retention and recovery"
sudo incus file push -q test/backup.sh "$VM/root/test-backup.sh"
in_vm bash /root/test-backup.sh || { in_vm journalctl -u umber-backup -n 20 --no-pager; fail "backup"; }

echo "all as promised"
