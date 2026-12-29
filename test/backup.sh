#!/usr/bin/env bash
# In umber-test. The backup remote is a local directory.
set -euo pipefail
cd /opt/umber-vm
ROOT=/run/backup-test
DEST=$ROOT/project/postgres
install -o postgres -m 700 -d "$ROOT" "$ROOT/project"
install -d /run/systemd/system/umber-backup.service.d
cat > /run/systemd/system/umber-backup.service.d/test.conf <<EOF
[Service]
ReadWritePaths=$ROOT
ExecStopPost=/bin/sh -c 'cat /sys/fs/cgroup/system.slice/umber-backup.service/memory.peak > $ROOT/peak'
EOF
printf '[backup]\ntype = alias\nremote = %s\n' "$ROOT" > "$ROOT/remote"
configure() { ./enable-backup.sh project "$RECIPIENT" "$1" < "$ROOT/remote"; }
save() { systemctl start umber-backup; }
sql() { runuser -u postgres -- psql -XAtq -v ON_ERROR_STOP=1 "$@"; }
count() { find "$DEST" -maxdepth 1 -name '*.dump.age' | wc -l; }

if systemctl is-enabled --quiet umber-backup.timer 2>/dev/null; then exit 1; fi
size() { dpkg-query -W -f='${Installed-Size}\n' | awk '{sum+=$1} END {print sum}'; }
BEFORE=$(size)
apt-get -qq update
apt-get -y -qq --no-install-recommends install age >/dev/null
age-keygen -o "$ROOT/key" 2>/dev/null
RECIPIENT=$(age-keygen -y "$ROOT/key")
for BAD in 0 -1 0d 1h 5dd; do
  if configure "$BAD"; then exit 1; fi
done
configure 2
echo "Backup packages: $(( $(size) - BEFORE )) KiB"
systemctl is-enabled --quiet umber-backup.timer
systemctl is-active --quiet umber-backup.timer
systemctl stop umber-backup.timer
[ "$(stat -c %a /etc/umber/backup.rclone)" = 600 ]
sql -c "create table public.probe as select 'first' as value"
save
echo "Backup peak: $(cat "$ROOT/peak") bytes"
touch "$DEST/keep-me"
sql -c "update public.probe set value = 'second'"
save
[ "$(count)" = 2 ]
OLDEST=$(find "$DEST" -name '*.dump.age' | sort | head -1)
save
[ "$(count)" = 2 ]
[ ! -e "$OLDEST" ]

configure 1d
systemctl stop umber-backup.timer
OLD=$DEST/20000101T000000.000000000Z.dump.age
touch "$OLD"
chmod 500 "$DEST"
if save 2>/dev/null; then exit 1; fi
systemctl reset-failed umber-backup
[ -e "$OLD" ]
chmod 700 "$DEST"
save
[ "$(count)" = 3 ]
[ ! -e "$OLD" ]
[ -e "$DEST/keep-me" ]
LATEST=$(find "$DEST" -name '*.dump.age' | sort | tail -1)
runuser -u postgres -- createdb -T template0 recovered
age -d -i "$ROOT/key" "$LATEST" | runuser -u postgres -- pg_restore -e -d recovered
[ "$(sql -d recovered -c 'select value from public.probe')" = second ]
