#!/usr/bin/env bash
# Remove the local Smart Detection patch and its update-survival layer, and restore stock.
# Run ON THE CONSOLE as root.  ./uninstall.sh [BACKUP_DIR] [--keep-backups]
set -euo pipefail
ROOT=/data/protect-local
UNIT_DIR=/etc/systemd/system
HERE=$(cd "$(dirname "$0")" && pwd)

B="" KEEP=0
for a in "$@"; do
  case "$a" in
    --keep-backups) KEEP=1 ;;
    -*) echo "unknown arg: $a" >&2; exit 2 ;;
    *) B=$a ;;
  esac
done
log() { printf '[%s] %s\n' "$(date +%H:%M:%S)" "$*"; }
[ "$(id -u)" = 0 ] || { echo "run as root"; exit 1; }

log "Disabling the kill-switch so systemd units stop no-op'ing, then removing them"
touch "$ROOT/DISABLED" 2>/dev/null || true   # make sure no watch fires mid-uninstall
for u in unifi-protect-local-smartdetect.path \
         unifi-protect-local-smartdetect-watch.service \
         unifi-protect-local-smartdetect.service; do
  systemctl disable --now "$u" >/dev/null 2>&1 || true
  rm -f "$UNIT_DIR/$u"
done
systemctl daemon-reload || true

# Restore stock code from the newest good backup (or the one given).
if [ -z "$B" ]; then
  B=$(find "$ROOT" -maxdepth 1 -type d \( -name 'backup-*' -o -name 'auto-*' \) \
        ! -exec test -e '{}/INCOMPLETE' ';' -print 2>/dev/null | sort | tail -1)
fi
if [ -n "$B" ] && [ -f "$HERE/rollback.sh" ]; then
  log "Restoring stock code via rollback.sh from $B"
  rm -f "$ROOT/DISABLED"
  "$HERE/rollback.sh" "$B"
else
  log "WARN: no backup or rollback.sh found; restore stock manually, then:"
  log "      systemctl restart unifi-protect"
fi

rm -f "$ROOT/DISABLED"
rm -rf "$ROOT/tools"
if [ "$KEEP" = 0 ]; then
  log "Removing backups under $ROOT (pass --keep-backups to keep them)"
  find "$ROOT" -maxdepth 1 -type d \( -name 'backup-*' -o -name 'auto-*' \) -exec rm -rf {} + 2>/dev/null || true
fi
log "Uninstalled."
