#!/usr/bin/env bash
# Install the local Smart Detection patch on UniFi Protect 7.3.74 / UI 7.3.31.
# Run ON THE CONSOLE as root, from the bundle dir containing:
#   service.js  swai-7.3.31.js  SHA256SUMS  install.sh  rollback.sh
#
#   ./install.sh [--ui-backup /path/to/protect-backup.zip] [--dry-run]
#
# Nothing is changed until a verified backup exists:
#   1. both stock files copied and hash-checked, AND
#   2. at least one settings backup: a pg_dump of the Protect DB, Protect's newest own backup file,
#      or a UI-exported backup passed with --ui-backup.
# If Protect does not come back healthy after the restart, the code is rolled back automatically.
set -euo pipefail
umask 077

APP=/usr/share/unifi-protect/app
BE="$APP/service.js"
FE="$APP/node_modules/@ubnt/unifi-protect-ui-internal/dist/swai-7.3.31.js"
UNIT=unifi-protect
ROOT=/data/protect-local
STOCK_BE=5e843ae59c7ad921666364e693a288694ed5deb2077b06bc5508874c7484c9d0
STOCK_FE=c0dcd25e21476525a387639a04fce76ed6e3fa6ee4952850489e8b495d37aea3
# Patched hashes for the "full" profile (Smart Detection + Face + LPR unlocked locally).
PATCH_BE=4be403a6ca322baa65dee56e48a7844620ed50cc081147c5fd375e56e9c22bfc
PATCH_FE=4891d18c2668674125d177abe571d7247eaa8b4e6a4f5ce2a197f16d9fab057a
# Candidate locations of Protect's own automatic backups (confirmed in Phase 2).
PROTECT_BACKUP_DIRS=(/srv/unifi-protect/backups /data/unifi-protect/backups /volume1/.srv/unifi-protect/backups)
# Persistence layer: re-patcher + systemd units kept on /data so they survive Protect updates.
TOOLS_DST="$ROOT/tools"
UNIT_DIR=/etc/systemd/system

HERE=$(cd "$(dirname "$0")" && pwd)
UI_BACKUP="" DRY=0 PERSIST=1
while [ $# -gt 0 ]; do
  case "$1" in
    --ui-backup) UI_BACKUP=${2:?}; shift 2 ;;
    --dry-run) DRY=1; shift ;;
    --no-persist) PERSIST=0; shift ;;
    *) echo "unknown arg: $1" >&2; exit 2 ;;
  esac
done

log() { printf '[%s] %s\n' "$(date +%H:%M:%S)" "$*"; }
die() { log "ABORT: $*"; exit 1; }
sha() { sha256sum "$1" | cut -d' ' -f1; }

[ "$(id -u)" = 0 ] || die "run as root"
command -v systemctl >/dev/null || die "systemctl not found"
NODE=$(command -v node24 || command -v node || true)
if [ -z "$NODE" ] && [ -x /usr/bin/node24 ]; then NODE=/usr/bin/node24; fi
[ -n "$NODE" ] && [ -x "$NODE" ] || die "no node binary found"

# ---------------------------------------------------------------- preflight
log "Preflight"
[ -f "$BE" ] || die "missing $BE"
[ -f "$FE" ] || die "missing $FE (is this Protect 7.3.74 / UI 7.3.31?)"
cur_be=$(sha "$BE"); cur_fe=$(sha "$FE")
if [ "$cur_be" = "$PATCH_BE" ] && [ "$cur_fe" = "$PATCH_FE" ]; then
  log "Already installed (patched hashes match). Nothing to do."; exit 0
fi
[ "$cur_be" = "$STOCK_BE" ] || die "installed service.js is not stock 7.3.74 ($cur_be)"
[ "$cur_fe" = "$STOCK_FE" ] || die "installed swai-7.3.31.js is not stock 7.3.31 ($cur_fe)"
for z in "$FE.gz" "$FE.br"; do
  [ -e "$z" ] && die "precompressed copy $z exists; it would be served instead of the patched file (handle before installing)"
done
[ "$(sha "$HERE/service.js")" = "$PATCH_BE" ] || die "bundle service.js hash mismatch"
[ "$(sha "$HERE/swai-7.3.31.js")" = "$PATCH_FE" ] || die "bundle swai-7.3.31.js hash mismatch"
"$NODE" --check "$HERE/service.js" || die "bundle service.js fails node --check"
"$NODE" --check "$HERE/swai-7.3.31.js" || die "bundle swai-7.3.31.js fails node --check"
systemctl is-active --quiet "$UNIT" || die "$UNIT is not active before install; not touching it"
avail_kb=$(df -Pk /data | awk 'NR==2{print $4}')
[ "$avail_kb" -gt 1048576 ] || die "less than 1 GiB free on /data"

# ---------------------------------------------------------------- backup
TS=$(date +%Y%m%d-%H%M%S)
B="$ROOT/backup-$TS-$$"
log "Backup -> $B"
mkdir -p "$ROOT" && chmod 700 "$ROOT"
mkdir -m 700 "$B" "$B/code" "$B/settings"
# Until the backup is complete it is marked INCOMPLETE and "latest" is not moved to it.
touch "$B/INCOMPLETE"

cp -a "$BE" "$B/code/service.js"
cp -a "$FE" "$B/code/swai-7.3.31.js"
[ "$(sha "$B/code/service.js")" = "$STOCK_BE" ] || die "code backup of service.js failed verification"
[ "$(sha "$B/code/swai-7.3.31.js")" = "$STOCK_FE" ] || die "code backup of swai failed verification"
{ echo "BE=$BE"; echo "FE=$FE"; stat -c 'BE_META=%u:%g:%a' "$BE"; stat -c 'FE_META=%u:%g:%a' "$FE"; } > "$B/code/paths.env"
log "  code: stock files saved and verified"

have_settings=0
# (a) Protect DB dump. Connection args are discovered in Phase 2; override with PROTECT_PG="-h ... -p ... -U ... dbname".
try_dump() { # $@ = pg_dump connection args
  if pg_dump "$@" -Fc -f "$B/settings/protect-db.dump" 2>>"$B/settings/pg_dump.err" \
     && [ -s "$B/settings/protect-db.dump" ]; then
    printf '%s\n' "$*" > "$B/settings/pg_args"; return 0
  fi
  rm -f "$B/settings/protect-db.dump"; return 1
}
if command -v pg_dump >/dev/null; then
  if [ -n "${PROTECT_PG:-}" ]; then
    # shellcheck disable=SC2086
    try_dump $PROTECT_PG && have_settings=1
  else
    for args in "-h /run/postgresql -p 5433 -U postgres unifi-protect" "-h /run/postgresql -p 5432 -U postgres unifi-protect"; do
      # shellcheck disable=SC2086
      try_dump $args && { have_settings=1; break; }
    done
  fi
  [ "$have_settings" = 1 ] && log "  settings: DB dump $(du -h "$B/settings/protect-db.dump" | cut -f1) ($(cat "$B/settings/pg_args"))" \
                           || log "  settings: no DB dump (see $B/settings/pg_dump.err)"
fi
# (b) Protect's newest automatic backup file.
for d in "${PROTECT_BACKUP_DIRS[@]}"; do
  [ -d "$d" ] || continue
  newest=$(find "$d" -maxdepth 1 -type f -printf '%T@ %p\n' 2>/dev/null | sort -n | tail -1 | cut -d' ' -f2-)
  if [ -n "$newest" ] && [ -s "$newest" ]; then
    cp -a "$newest" "$B/settings/"; have_settings=1
    log "  settings: copied Protect auto-backup $(basename "$newest") ($(date -r "$newest" '+%F %T'))"
    break
  fi
done
# (c) Backup exported from the Protect UI.
if [ -n "$UI_BACKUP" ]; then
  [ -s "$UI_BACKUP" ] || die "--ui-backup file is missing or empty"
  cp -a "$UI_BACKUP" "$B/settings/"; have_settings=1
  log "  settings: copied UI backup $(basename "$UI_BACKUP")"
fi
[ "$have_settings" = 1 ] || die "no settings backup could be made; export one in Protect (Settings > System > Backups) and pass --ui-backup"

{ date -Is; dpkg-query -W unifi-protect 2>/dev/null || true; systemctl show "$UNIT" -p ActiveState -p MainPID; } > "$B/state.txt"
rm -f "$B/INCOMPLETE"
(cd "$B" && find . -type f ! -name MANIFEST.sha256 -exec sha256sum {} + > MANIFEST.sha256)
ln -sfn "$B" "$ROOT/latest"
log "Backup complete. Copy it off the console before continuing if you want an off-box copy: $B"

if [ "$DRY" = 1 ]; then log "Dry run: stopping before install."; exit 0; fi

# ---------------------------------------------------------------- install
place() { # src dst meta(uid:gid:mode)
  local src=$1 dst=$2 meta=$3 uid gid mode
  IFS=: read -r uid gid mode <<<"$meta"
  install -o "$uid" -g "$gid" -m "$mode" "$src" "$dst.protect-local.new"
  mv -f "$dst.protect-local.new" "$dst"
}
code_rollback() {
  log "Rolling code back to stock"
  place "$B/code/service.js" "$BE" "$(stat -c '%u:%g:%a' "$B/code/service.js")"
  place "$B/code/swai-7.3.31.js" "$FE" "$(stat -c '%u:%g:%a' "$B/code/swai-7.3.31.js")"
  systemctl restart "$UNIT" || true
}

BE_META=$(stat -c '%u:%g:%a' "$BE"); FE_META=$(stat -c '%u:%g:%a' "$FE")
log "Installing patched files (Protect restarts; recording pauses briefly)"
trap 'log "error during install"; code_rollback' ERR
place "$HERE/service.js" "$BE" "$BE_META"
place "$HERE/swai-7.3.31.js" "$FE" "$FE_META"
if [ "$(sha "$BE")" != "$PATCH_BE" ] || [ "$(sha "$FE")" != "$PATCH_FE" ]; then
  trap - ERR; code_rollback; die "installed files do not have the patched hashes; restored stock"
fi
systemctl restart "$UNIT"
trap - ERR

ok=0
for _ in $(seq 1 24); do
  sleep 5
  if systemctl is-active --quiet "$UNIT"; then ok=1; break; fi
done
if [ "$ok" = 1 ]; then
  sleep 20   # catch an early crash loop
  systemctl is-active --quiet "$UNIT" || ok=0
fi
if [ "$ok" != 1 ]; then
  journalctl -u "$UNIT" --since "-3 min" --no-pager | tail -50 > "$B/failed-start.log" || true
  code_rollback
  die "$UNIT did not stay active with the patch; code restored to stock (log: $B/failed-start.log)"
fi
log "Installed. $UNIT is active."

# ---------------------------------------------------------------- persistence
if [ "$PERSIST" = 1 ]; then
  if [ ! -f "$HERE/repatch.py" ] || [ ! -d "$HERE/systemd" ]; then
    log "WARN: repatch.py or systemd/ not in bundle; skipping update-survival setup"
  elif ! command -v python3 >/dev/null; then
    log "WARN: python3 not found on this console; update-survival not installed."
    log "      The patch is in place but a Protect update will revert it until re-run."
    log "      (Phase 2 item: confirm python3, or switch to the Node re-patcher.)"
  else
    log "Installing update-survival layer"
    mkdir -p "$TOOLS_DST"
    install -m 644 "$HERE/patch.py" "$TOOLS_DST/patch.py"
    install -m 755 "$HERE/repatch.py" "$TOOLS_DST/repatch.py"
    # Prove the re-patcher is a no-op now (already patched) before we let systemd run it.
    python3 -I "$TOOLS_DST/repatch.py" --dry-run >/dev/null 2>&1 || log "  note: repatch dry-run reported work pending (unexpected)"
    for u in "$HERE"/systemd/*.service "$HERE"/systemd/*.path; do
      install -m 644 "$u" "$UNIT_DIR/$(basename "$u")"
    done
    systemctl daemon-reload
    systemctl enable unifi-protect-local-smartdetect.service unifi-protect-local-smartdetect.path >/dev/null 2>&1 || true
    systemctl start unifi-protect-local-smartdetect.path || log "  WARN: could not start the watch path unit"
    log "  re-patcher: $TOOLS_DST/repatch.py ; kill-switch: touch $ROOT/DISABLED"
    log "  after a Protect update the watch unit re-applies the patch and restarts Protect."
  fi
fi

log "Next: hard-refresh the browser, sign in as the local owner, enable Smart Detection + Face/LPR."
log "Undo:  $HERE/uninstall.sh          (removes patch + persistence, restores stock)"
log "       $HERE/rollback.sh $B           (code only)"
log "       $HERE/rollback.sh $B --settings (also restore the Protect DB dump; asks first)"
