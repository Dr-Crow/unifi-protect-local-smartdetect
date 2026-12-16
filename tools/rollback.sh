#!/usr/bin/env bash
# Roll back the local Smart Detection patch. Run ON THE CONSOLE as root.
#
#   ./rollback.sh [BACKUP_DIR]              restore stock code only (default: /data/protect-local/latest)
#   ./rollback.sh [BACKUP_DIR] --settings   also restore the Protect DB from protect-db.dump (asks first)
#
# Code rollback puts the stock service.js / swai-7.3.31.js back and restarts Protect. Settings saved
# while patched (e.g. the local Smart Detection agreement) stay in the DB unless --settings is used,
# or a Protect backup is restored from the UI (Settings > System > Backups > Restore), which is the
# preferred way to restore settings when a Protect backup file exists in BACKUP_DIR/settings.
set -euo pipefail

STOCK_BE=5e843ae59c7ad921666364e693a288694ed5deb2077b06bc5508874c7484c9d0
STOCK_FE=c0dcd25e21476525a387639a04fce76ed6e3fa6ee4952850489e8b495d37aea3
UNIT=unifi-protect

B=/data/protect-local/latest SETTINGS=0
for a in "$@"; do
  case "$a" in
    --settings) SETTINGS=1 ;;
    -*) echo "unknown arg: $a" >&2; exit 2 ;;
    *) B=$a ;;
  esac
done
B=$(readlink -f "$B")

log() { printf '[%s] %s\n' "$(date +%H:%M:%S)" "$*"; }
die() { log "ABORT: $*"; exit 1; }
sha() { sha256sum "$1" | cut -d' ' -f1; }

[ "$(id -u)" = 0 ] || die "run as root"
[ -f "$B/code/paths.env" ] || die "$B is not a protect-local backup"
[ ! -e "$B/INCOMPLETE" ] || die "$B is an incomplete backup"
(cd "$B" && sha256sum -c --quiet MANIFEST.sha256) || die "backup manifest check failed; backup may be damaged"
# shellcheck disable=SC1091
. "$B/code/paths.env"
[ "$(sha "$B/code/service.js")" = "$STOCK_BE" ] || die "backup service.js is not stock"
[ "$(sha "$B/code/swai-7.3.31.js")" = "$STOCK_FE" ] || die "backup swai is not stock"

if [ "$SETTINGS" = 1 ]; then
  [ -s "$B/settings/protect-db.dump" ] || die "no DB dump in $B/settings (restore the Protect backup file from the UI instead)"
  echo "This REPLACES the Protect database with the dump taken $(stat -c %y "$B/settings/protect-db.dump")."
  echo "Any settings, cameras or events added since then are lost. Recordings on disk are not touched."
  read -r -p "Type RESTORE to continue: " ans
  [ "$ans" = RESTORE ] || die "cancelled"
fi

restore() { # backup_file target meta
  local uid gid mode; IFS=: read -r uid gid mode <<<"$3"
  install -o "$uid" -g "$gid" -m "$mode" "$1" "$2.protect-local.new"
  mv -f "$2.protect-local.new" "$2"
}

log "Stopping $UNIT"
systemctl stop "$UNIT"
restore "$B/code/service.js" "$BE" "$BE_META"
restore "$B/code/swai-7.3.31.js" "$FE" "$FE_META"
[ "$(sha "$BE")" = "$STOCK_BE" ] && [ "$(sha "$FE")" = "$STOCK_FE" ] || die "restored files do not match stock hashes; Protect left STOPPED"
log "Stock code restored"

if [ "$SETTINGS" = 1 ]; then
  read -r -a PG <"$B/settings/pg_args"
  db=${PG[${#PG[@]}-1]}; conn=("${PG[@]:0:${#PG[@]}-1}")
  log "Restoring DB $db from dump"
  pg_restore "${conn[@]}" --clean --if-exists --no-owner -d "$db" "$B/settings/protect-db.dump" \
    || log "pg_restore reported errors (some are normal with --clean); check Protect after start"
fi

log "Starting $UNIT"
systemctl start "$UNIT"
for _ in $(seq 1 24); do sleep 5; systemctl is-active --quiet "$UNIT" && break; done
systemctl is-active --quiet "$UNIT" || die "$UNIT did not start; see: journalctl -u $UNIT"
log "Rollback complete. Hard-refresh the browser."
