#!/usr/bin/env bash
# phase2/collect.sh — READ-ONLY reconnaissance for protect-local on a UniFi Protect console.
#
# Run this on the gateway (as root) to gather everything protect-local needs to finalize the
# headless data-write path: Protect version/paths/hashes, node, the unifi-protect unit, free
# space, the Postgres connection, and — crucially — the DB schema that holds the Ironclad
# agreement and the NVR feature flags. It also reports which cameras support Face/LPR and the
# Remote Access state.
#
# It changes NOTHING. Every database statement runs inside a READ ONLY transaction. It does
# not touch Protect's files or services. It writes only its own report file.
#
#   sudo ./collect.sh                 # masked report to stdout + ./protect-local-phase2.txt
#   sudo ./collect.sh --out /tmp/r.txt
#   sudo ./collect.sh --full          # do NOT mask identifiers (local use only)
#
# Overrides (env): PL_APP_DIR, PL_PSQL (full psql base command, e.g. "psql -U x -d y"),
#   and the standard PG* vars (PGHOST/PGPORT/PGUSER/PGDATABASE/PGPASSWORD) if you set them.
#
# ⚠  The report can contain device identifiers (MAC, device id) and the owner email. The
#    NVR device id is the signing secret for the acceptance token, so treat --full output as
#    sensitive: do NOT commit it to a public repo. protect-local can discover the secret
#    on-device without you copying it anywhere, so the masked report is normally enough.

set -u
APP_DIR="${PL_APP_DIR:-/usr/share/unifi-protect/app}"
OUT="./protect-local-phase2.txt"
FULL=0
while [ $# -gt 0 ]; do
  case "$1" in
    --out) OUT="$2"; shift 2;;
    --full) FULL=1; shift;;
    --app-dir) APP_DIR="$2"; shift 2;;
    -h|--help) sed -n '2,25p' "$0"; exit 0;;
    *) echo "unknown arg: $1" >&2; exit 2;;
  esac
done

# Known stock SHA-256 (Protect 7.3.74 / UI 7.3.31), to flag drift.
STOCK_SERVICE="5e843ae59c7ad921666364e693a288694ed5deb2077b06bc5508874c7484c9d0"
STOCK_SWAI="c0dcd25e21476525a387639a04fce76ed6e3fa6ee4952850489e8b495d37aea3"

# Report to both stdout and $OUT.
: > "$OUT" 2>/dev/null || { echo "cannot write $OUT" >&2; exit 1; }
say()  { printf '%s\n' "$*" | tee -a "$OUT"; }
head_() { say ""; say "===== $* ====="; }
run()  { # run a command, label it, never abort the script
  local label="$1"; shift
  local o; o="$( "$@" 2>&1 )"
  printf '%-22s %s\n' "$label:" "${o:-<none>}" | tee -a "$OUT"
}
mask() { # mask a value unless --full
  local v="$1"
  [ "$FULL" = 1 ] && { printf '%s' "$v"; return; }
  local n=${#v}
  if [ "$n" -le 6 ]; then printf '***'; else printf '%s…%s' "${v:0:3}" "${v: -2}"; fi
}
have() { command -v "$1" >/dev/null 2>&1; }
sha() { if have sha256sum; then sha256sum "$1" 2>/dev/null | awk '{print $1}';
        elif have shasum; then shasum -a 256 "$1" 2>/dev/null | awk '{print $1}'; else echo "?"; fi; }

say "protect-local Phase 2 report — $(date -u '+%Y-%m-%dT%H:%M:%SZ')  (read-only)"
[ "$FULL" = 1 ] && say "MODE: --full (identifiers NOT masked — keep this file private)" \
                || say "MODE: masked (safe-ish to share; still review before posting)"
[ "$(id -u)" = 0 ] || say "WARNING: not running as root; some reads (process env, DB) may fail."

head_ "OS / firmware"
run "uname" uname -a
run "os-release" sh -c 'cat /etc/os-release 2>/dev/null | tr "\n" " "'
for f in /usr/lib/version /etc/version; do [ -f "$f" ] && run "version($f)" cat "$f"; done
have ubnt-device-info && run "ubnt-device-info" sh -c 'ubnt-device-info summary 2>/dev/null | head -20'

head_ "UniFi Protect version"
for pj in "$APP_DIR/../package.json" "$APP_DIR/package.json" /usr/share/unifi-protect/package.json; do
  [ -f "$pj" ] && { run "pkg($pj)" sh -c "grep -m1 '\"version\"' '$pj'"; break; }
done

head_ "Node runtime"
for n in node24 /usr/bin/node24 node /usr/bin/node; do
  if command -v "$n" >/dev/null 2>&1; then run "node($n)" sh -c "command -v $n; $n --version"; fi
done

head_ "Protect bundles"
BE="$APP_DIR/service.js"
if [ -f "$BE" ]; then
  h="$(sha "$BE")"; say "service.js: $BE"
  say "  sha256: $h  [$( [ "$h" = "$STOCK_SERVICE" ] && echo 'STOCK 7.3.74' || echo 'differs from recorded stock' )]"
else say "service.js: NOT FOUND under $APP_DIR"; fi
SWAI_DIR="$APP_DIR/node_modules/@ubnt/unifi-protect-ui-internal/dist"
if [ -d "$SWAI_DIR" ]; then
  for f in "$SWAI_DIR"/swai-*.js; do
    [ -f "$f" ] || continue
    h="$(sha "$f")"; say "swai bundle: $f"
    say "  sha256: $h  [$( [ "$h" = "$STOCK_SWAI" ] && echo 'STOCK 7.3.31' || echo 'differs from recorded stock' )]"
    # precompressed siblings the UI may serve instead of the .js (patch must cover these too)
    for ext in gz br; do [ -f "$f.$ext" ] && say "  precompressed sibling present: $f.$ext"; done
  done
else say "swai dist dir: NOT FOUND ($SWAI_DIR)"; fi

head_ "unifi-protect service"
if have systemctl; then
  run "is-active" systemctl is-active unifi-protect
  run "is-enabled" systemctl is-enabled unifi-protect
  run "ExecStart" sh -c "systemctl show unifi-protect -p ExecStart --value 2>/dev/null | head -c 400"
  run "FragmentPath" systemctl show unifi-protect -p FragmentPath --value
fi

head_ "Storage"
run "df /data" sh -c 'df -h /data 2>/dev/null | tail -1'
run "df /" sh -c 'df -h / 2>/dev/null | tail -1'
say "note: /data persists across Protect app updates; /etc can be reset by firmware updates."
for b in /srv/unifi-protect/backups /data/unifi-protect/backups /data/unifi-os/unifi-protect/backups; do
  [ -d "$b" ] && run "backup dir" sh -c "ls -1 '$b' 2>/dev/null | tail -5; echo '($b)'"
done

head_ "Postgres connection discovery"
PSQL_BIN=""
for c in psql /usr/bin/psql /usr/lib/postgresql/*/bin/psql; do command -v "$c" >/dev/null 2>&1 && { PSQL_BIN="$c"; break; }; [ -x "$c" ] && { PSQL_BIN="$c"; break; }; done
say "psql binary: ${PSQL_BIN:-NOT FOUND}"
# Harvest PG* connection hints from the running Protect process environment (read-only).
PID="$(pgrep -f 'unifi-protect' 2>/dev/null | head -1)"
if [ -n "${PID:-}" ] && [ -r "/proc/$PID/environ" ]; then
  say "protect pid: $PID — PG* env hints:"
  tr '\0' '\n' < "/proc/$PID/environ" 2>/dev/null | grep -E '^(PG|DATABASE|POSTGRES)' | while read -r kv; do
    k="${kv%%=*}"; v="${kv#*=}"
    case "$k" in *PASSWORD*|*SECRET*|*URL*) say "  $k=$(mask "$v")";; *) say "  $k=$v";; esac
  done
fi

# Build the psql base command: explicit override wins, else rely on PG* env / defaults.
if [ -n "${PL_PSQL:-}" ]; then read -ra PSQL <<< "$PL_PSQL"; else PSQL=( "${PSQL_BIN:-psql}" -tAqX -v ON_ERROR_STOP=1 ); fi
say "psql base: ${PSQL[*]}  (override with PL_PSQL or PG* env if this fails)"

# q <sql> — run SELECTs inside a strict READ ONLY transaction.
q() {
  "${PSQL[@]}" <<SQL 2>&1
BEGIN;
SET TRANSACTION READ ONLY;
$1
ROLLBACK;
SQL
}

head_ "Database: agreement + feature-flag schema"
PROBE="$(q 'SELECT 1;')"
if printf '%s' "$PROBE" | grep -q '^1$'; then
  say "db reachable: yes"
  run "database" sh -c "printf 'SELECT current_database();' | ${PSQL[*]} 2>/dev/null"
  # Locate the jsonb column that holds the Ironclad agreement.
  LOC="$(q "SELECT c.table_name||'|'||c.column_name
           FROM information_schema.columns c
           WHERE c.data_type IN ('jsonb','json')
             AND c.table_schema NOT IN ('pg_catalog','information_schema');" \
        | while IFS='|' read -r t col; do
            [ -n "$t" ] || continue
            hit="$(q "SELECT 1 FROM \"$t\" WHERE $col ? 'smartDetectAgreement' LIMIT 1;")"
            [ "$hit" = "1" ] && { echo "$t|$col"; break; }
          done)"
  if [ -n "$LOC" ]; then
    T="${LOC%%|*}"; COL="${LOC#*|}"
    say "agreement JSONB: table=\"$T\" column=\"$COL\"   <-- protect-local --psql target"
    say "smartDetectAgreement keys (no token value):"
    q "SELECT jsonb_build_object(
          'status', $COL->'smartDetectAgreement'->'status',
          'actualContract', $COL->'smartDetectAgreement'->'actualContract',
          'actualVersion', $COL->'smartDetectAgreement'->'actualVersion',
          'hasToken', ($COL->'smartDetectAgreement'->>'data') IS NOT NULL)
        FROM \"$T\" WHERE $COL ? 'smartDetectAgreement' LIMIT 1;" | sed 's/^/  /' | tee -a "$OUT" >/dev/null
    say "feature flags (smartDetection object):"
    q "SELECT COALESCE(($COL->'smartDetection')::text,'<none>') FROM \"$T\" WHERE $COL ? 'smartDetectAgreement' LIMIT 1;" | sed 's/^/  /' | tee -a "$OUT" >/dev/null
    say "candidate NVR device-id fields (secret for the acceptance JWT):"
    for k in id mac deviceId hardwareId guid uuid host anonymousDeviceId; do
      v="$(q "SELECT $COL->>'$k' FROM \"$T\" WHERE $COL ? 'smartDetectAgreement' LIMIT 1;")"
      [ -n "$v" ] && [ "$v" != "" ] && say "  $k = $(mask "$v")"
    done
    say "remote access state (if stored):"
    q "SELECT jsonb_build_object('isRemoteAccessEnabled',$COL->'isRemoteAccessEnabled','remoteConnectionEnabled',$COL->'remoteConnectionEnabled') FROM \"$T\" WHERE $COL ? 'smartDetectAgreement' LIMIT 1;" | sed 's/^/  /' | tee -a "$OUT" >/dev/null
    # owner email (masked)
    OWNER="$(q "SELECT $COL->>'email' FROM \"$T\" WHERE $COL ? 'smartDetectAgreement' LIMIT 1;")"
    [ -n "$OWNER" ] && say "owner email: $( [ "$FULL" = 1 ] && printf '%s' "$OWNER" || printf '%s***' "${OWNER:0:1}")"
  else
    say "could not locate a JSONB column containing 'smartDetectAgreement'."
    say "JSONB columns present (for manual inspection):"
    q "SELECT table_name||'.'||column_name FROM information_schema.columns
       WHERE data_type IN ('jsonb','json') AND table_schema NOT IN ('pg_catalog','information_schema');" | sed 's/^/  /' | tee -a "$OUT" >/dev/null
  fi
  head_ "Database: cameras (Face/LPR capability)"
  CAMLOC="$(q "SELECT c.table_name||'|'||c.column_name FROM information_schema.columns c
              WHERE c.data_type IN ('jsonb','json') AND c.table_schema NOT IN ('pg_catalog','information_schema');" \
           | while IFS='|' read -r t col; do
               [ -n "$t" ] || continue
               hit="$(q "SELECT 1 FROM \"$t\" WHERE $col ? 'featureFlags' AND $col ? 'type' LIMIT 1;")"
               [ "$hit" = "1" ] && { echo "$t|$col"; break; }
             done)"
  if [ -n "$CAMLOC" ]; then
    CT="${CAMLOC%%|*}"; CC="${CAMLOC#*|}"
    say "camera table=\"$CT\" column=\"$CC\":"
    q "SELECT COALESCE($CC->>'type','?')||'  smartDetectTypes='||COALESCE(($CC->'featureFlags'->'smartDetectTypes')::text,'[]')
       FROM \"$CT\" WHERE $CC ? 'featureFlags' LIMIT 50;" | sed 's/^/  /' | tee -a "$OUT" >/dev/null
  else say "no camera JSONB (featureFlags+type) located."; fi
else
  say "db NOT reachable with: ${PSQL[*]}"
  say "  $PROBE"
  say "  → set PL_PSQL or PG* env (see the PG* hints above) and re-run this section."
fi

head_ "Summary → what protect-local needs"
say "1. service.js + swai present and hash state:  see 'Protect bundles' above."
say "2. node path for --node / unit ExecStart:     see 'Node runtime'."
say "3. psql base command for enable --psql:        see 'psql base' / 'db reachable'."
say "4. agreement JSONB table.column:               see 'agreement JSONB'."
say "5. feature-flag object + camera capability:    see 'feature flags' / 'cameras'."
say "6. secret discovery works if hasToken=true;    else pass --nvr-id (device-id field above)."
say ""
say "Report written to: $OUT"
[ "$FULL" = 1 ] && say "Reminder: --full output is sensitive — do not commit it to a public repo."
