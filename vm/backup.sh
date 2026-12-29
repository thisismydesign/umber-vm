#!/usr/bin/env bash
set -euo pipefail
export LC_ALL=C
[[ $KEEP =~ ^[1-9][0-9]{0,7}d?$ ]] || { echo "expected a count or days, e.g. 5 or 30d" >&2; exit 1; }

remote() { rclone --config "$CREDENTIALS_DIRECTORY/rclone.conf" "$@"; }
DEST="backup:${BUCKET:?}/postgres"
WORK=$(mktemp -d /var/tmp/umber-backup.XXXXXXXX)
trap 'rm -rf "$WORK"' EXIT
NOW=$(date -u +%Y%m%dT%H%M%S.%NZ)
NAME=$NOW.dump.age
pg_dump -Fc -d postgres | age -r "${RECIPIENT:?}" > "$WORK/$NAME"
remote copyto --ignore-times "$WORK/$NAME" "$DEST/incoming"
remote cat "$DEST/incoming" | cmp - "$WORK/$NAME"
remote moveto --immutable "$DEST/incoming" "$DEST/$NAME"
echo "saved $NAME"

remote lsf --files-only "$DEST" | sort -r > "$WORK/list"
grep -Fxq "$NAME" "$WORK/list"
if [[ $KEEP == *d ]]; then
  CUTOFF=$(date -u -d "${KEEP%d} days ago" +%Y%m%dT%H%M%S.%NZ)
fi
COUNT=1
while IFS= read -r FILE; do
  [[ $FILE =~ ^[0-9]{8}T[0-9]{6}\.[0-9]{9}Z\.dump\.age$ ]] || continue
  [[ $FILE < $NAME ]] || continue
  if [[ $KEEP == *d ]]; then
    [[ $FILE < $CUTOFF ]] || continue
  elif (( COUNT < KEEP )); then
    COUNT=$((COUNT + 1))
    continue
  fi
  remote deletefile "$DEST/$FILE"
  echo "removed $FILE"
done < "$WORK/list"
