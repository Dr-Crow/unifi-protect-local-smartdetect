#!/usr/bin/env bash
# phase2/collect-db.sh — READ-ONLY Postgres discovery for protect-local.
#
# UniFi consoles run MORE THAN ONE Postgres server. The default cluster (:5432) holds the
# UniFi OS platform DBs; UniFi Protect keeps its NVR/agreement data in a SEPARATE Postgres
# instance — observed on :5433 as role "unifi-protect" (confirmed in service.js, which shells
# out to `psql -U unifi-protect -p 5433`). So this script connects via peer auth as the
# postgres OS superuser and SCANS EVERY local Postgres port, finds the database + jsonb column
# holding 'smartDetectAgreement', and dumps the schema protect-local needs. If it finds node +
# protect-local.mjs it also runs status + enable --dry-run.
#
# Changes NOTHING — every statement runs inside a READ ONLY transaction.
#
#   sudo ./collect-db.sh                   # masked report -> stdout + ./protect-local-phase2-db.txt
#   sudo ./collect-db.sh --out /tmp/r.txt
#   sudo ./collect-db.sh --full            # do NOT mask identifiers (local only; do NOT commit)
#   sudo ./collect-db.sh --no-tool         # skip the protect-local status / dry-run step
#
# Env overrides: PL_PGUSER (postgres OS user), PL_PGPORT (ports to scan, space-separated),
#   PL_NODE, PL_MJS.
set -u

OUT="./protect-local-phase2-db.txt"
FULL=0
NOTOOL=0
while [ $# -gt 0 ]; do
  case "$1" in
    --out) OUT="$2"; shift 2;;
    --full) FULL=1; shift;;
    --no-tool) NOTOOL=1; shift;;
    -h|--help) sed -n '2,21p' "$0"; exit 0;;
    *) echo "unknown arg: $1" >&2; exit 2;;
  esac
done

: > "$OUT" 2>/dev/null || { echo "cannot write $OUT" >&2; exit 1; }
say()   { printf '%s\n' "$*" | tee -a "$OUT"; }
head_() { say ""; say "===== $* ====="; }
mask()  {
  local v="$1"
  [ "$FULL" = 1 ] && { printf '%s' "$v"; return; }
  local n=${#v}
  if [ "$n" -le 6 ]; then printf '***'; else printf '%s…%s' "${v:0:3}" "${v: -2}"; fi
}

say "protect-local Phase 2 DB report — $(date -u '+%Y-%m-%dT%H:%M:%SZ')  (read-only)"
[ "$FULL" = 1 ] && say "MODE: --full (identifiers NOT masked — keep this file private)" \
                || say "MODE: masked (safe-ish to share; still review before posting)"
[ "$(id -u)" = 0 ] || say "WARNING: not running as root; peer auth to postgres may fail."

PU="${PL_PGUSER:-}"
[ -z "$PU" ] && PU="$(ps -o user= -C postgres 2>/dev/null | sort | uniq -c | sort -rn | awk 'NR==1{print $2}')"
PU="${PU:-postgres}"
say "postgres OS user: $PU  (override with PL_PGUSER)"

if command -v sudo >/dev/null 2>&1; then HAVE_SUDO=1; else HAVE_SUDO=0; say "note: sudo not found — using 'su $PU'"; fi

PORT=""   # the port currently being queried (set in the scan loop / after a find)
run_as_pu() { # run_as_pu DB  (SQL on stdin) -> stdout ; connects to DB as OS user $PU on $PORT
  local db="$1"
  if [ "$HAVE_SUDO" = 1 ]; then
    sudo -u "$PU" psql -p "$PORT" -d "$db" -tAqX -v ON_ERROR_STOP=1 -f - 2>&1
  else
    local tf; tf="$(mktemp)"; cat > "$tf"; chmod 644 "$tf"
    su "$PU" -s /bin/sh -c "psql -p '$PORT' -d '$db' -tAqX -v ON_ERROR_STOP=1 -f '$tf'" 2>&1
    rm -f "$tf"
  fi
}
q() { printf 'BEGIN;\nSET TRANSACTION READ ONLY;\n%s\nROLLBACK;\n' "$2" | run_as_pu "$1"; }
mdb() { # a maintenance db that accepts a connection on the current $PORT
  local d
  for d in postgres template1 unifi-protect; do
    printf '%s' "$(q "$d" 'SELECT 1;')" | grep -q '^1$' && { echo "$d"; return; }
  done
  echo ""
}

# candidate ports: all listening 54xx, else sensible defaults. Scan non-5432 first.
PORTS="${PL_PGPORT:-}"
if [ -z "$PORTS" ]; then
  PORTS="$(ss -lnt 2>/dev/null | grep -oE ':54[0-9][0-9]' | tr -d ':' | sort -u | tr '\n' ' ')"
  [ -z "$(printf '%s' "$PORTS" | tr -d ' ')" ] && PORTS="5433 5435 5432"
fi
ORD=""; for p in $PORTS; do [ "$p" = 5432 ] || ORD="$ORD $p"; done
for p in $PORTS; do [ "$p" = 5432 ] && ORD="$ORD $p"; done
PORTS="$ORD"
say "scanning postgres ports:$PORTS"

FOUNDPORT=""; DB=""; T=""; COL=""
for PORT in $PORTS; do
  M="$(mdb)"
  if [ -z "$M" ]; then say ""; say "port $PORT: no connection as $PU — skip"; continue; fi
  head_ "Port $PORT (connected via '$M')"
  say "roles:"
  q "$M" 'SELECT rolname FROM pg_roles ORDER BY 1;' | sed 's/^/  /' | tee -a "$OUT" >/dev/null
  DBS="$(q "$M" 'SELECT datname FROM pg_database WHERE datallowconn AND NOT datistemplate ORDER BY 1;')"
  say "databases:"
  printf '%s\n' "$DBS" | sed 's/^/  /' | tee -a "$OUT" >/dev/null
  while IFS= read -r d; do
    [ -n "$d" ] || continue
    cols="$(q "$d" "SELECT table_name||'|'||column_name FROM information_schema.columns
                    WHERE data_type IN ('jsonb','json') AND table_schema NOT IN ('pg_catalog','information_schema');")"
    while IFS='|' read -r t col; do
      [ -n "$t" ] || continue
      hit="$(q "$d" "SELECT 1 FROM \"$t\" WHERE \"$col\" ? 'smartDetectAgreement' LIMIT 1;")"
      if [ "$hit" = "1" ]; then FOUNDPORT="$PORT"; DB="$d"; T="$t"; COL="$col"; break; fi
    done <<< "$cols"
    [ -n "$DB" ] && break
  done <<< "$DBS"
  [ -n "$DB" ] && break
done

if [ -z "$DB" ]; then
  say ""
  say "could NOT find 'smartDetectAgreement' on any scanned port ($PORTS)."
  say "If Protect's psql uses another port, re-run e.g.:  PL_PGPORT='5433' sudo ./collect-db.sh"
  exit 1
fi

PORT="$FOUNDPORT"
head_ "FOUND agreement"
say "port=$PORT  database=\"$DB\"  table=\"$T\"  column=\"$COL\""
[ "$HAVE_SUDO" = 1 ] && PSQL_SHOW="sudo -u $PU psql -p $PORT -d $DB" || PSQL_SHOW="su $PU -s /bin/sh -c 'psql -p $PORT -d $DB'"
say "protect-local --psql value:  $PSQL_SHOW"

head_ "Agreement record (no token value)"
q "$DB" "SELECT jsonb_pretty(jsonb_build_object(
            'status',         \"$COL\"->'smartDetectAgreement'->'status',
            'actualContract', \"$COL\"->'smartDetectAgreement'->'actualContract',
            'actualVersion',  \"$COL\"->'smartDetectAgreement'->'actualVersion',
            'hasToken',       (\"$COL\"->'smartDetectAgreement'->>'data') IS NOT NULL))
         FROM \"$T\" WHERE \"$COL\" ? 'smartDetectAgreement' LIMIT 1;" \
  | sed 's/^/  /' | tee -a "$OUT" >/dev/null

head_ "Feature flags (smartDetection object)"
q "$DB" "SELECT COALESCE((\"$COL\"->'smartDetection')::text,'<none>')
         FROM \"$T\" WHERE \"$COL\" ? 'smartDetectAgreement' LIMIT 1;" \
  | sed 's/^/  /' | tee -a "$OUT" >/dev/null

head_ "Candidate NVR device-id fields (secret for the acceptance JWT)"
for k in id mac deviceId hardwareId guid uuid host anonymousDeviceId; do
  v="$(q "$DB" "SELECT \"$COL\"->>'$k' FROM \"$T\" WHERE \"$COL\" ? 'smartDetectAgreement' LIMIT 1;")"
  [ -n "$v" ] && say "  $k = $(mask "$v")"
done

head_ "Remote Access state (if stored)"
q "$DB" "SELECT jsonb_build_object(
            'isRemoteAccessEnabled',   \"$COL\"->'isRemoteAccessEnabled',
            'remoteConnectionEnabled', \"$COL\"->'remoteConnectionEnabled')
         FROM \"$T\" WHERE \"$COL\" ? 'smartDetectAgreement' LIMIT 1;" \
  | sed 's/^/  /' | tee -a "$OUT" >/dev/null

OWNER="$(q "$DB" "SELECT \"$COL\"->>'email' FROM \"$T\" WHERE \"$COL\" ? 'smartDetectAgreement' LIMIT 1;")"
[ -n "$OWNER" ] && say "owner email: $( [ "$FULL" = 1 ] && printf '%s' "$OWNER" || printf '%s***' "${OWNER:0:1}")"

head_ "Cameras (Face/LPR capability)"
CAMLOC=""
cols="$(q "$DB" "SELECT table_name||'|'||column_name FROM information_schema.columns
             WHERE data_type IN ('jsonb','json') AND table_schema NOT IN ('pg_catalog','information_schema');")"
while IFS='|' read -r t col; do
  [ -n "$t" ] || continue
  hit="$(q "$DB" "SELECT 1 FROM \"$t\" WHERE \"$col\" ? 'featureFlags' AND \"$col\" ? 'type' LIMIT 1;")"
  if [ "$hit" = "1" ]; then CAMLOC="$t|$col"; break; fi
done <<< "$cols"
if [ -n "$CAMLOC" ]; then
  CT="${CAMLOC%%|*}"; CC="${CAMLOC#*|}"
  say "camera table=\"$CT\" column=\"$CC\":"
  q "$DB" "SELECT COALESCE(\"$CC\"->>'type','?')||'  smartDetectTypes='||COALESCE((\"$CC\"->'featureFlags'->'smartDetectTypes')::text,'[]')
           FROM \"$CT\" WHERE \"$CC\" ? 'featureFlags' LIMIT 50;" \
    | sed 's/^/  /' | tee -a "$OUT" >/dev/null
else
  say "no camera jsonb (featureFlags+type) located."
fi

if [ "$NOTOOL" = 0 ]; then
  head_ "protect-local status + enable --dry-run"
  NODE="${PL_NODE:-}"
  [ -z "$NODE" ] && for n in node24 /usr/bin/node24 node /usr/bin/node; do command -v "$n" >/dev/null 2>&1 && { NODE="$n"; break; }; done
  HERE="$(cd "$(dirname "$0")" 2>/dev/null && pwd || echo .)"
  MJS="${PL_MJS:-}"
  if [ -z "$MJS" ]; then
    for m in "$HERE/protect-local.mjs" "$HERE/../node/protect-local.mjs" "./protect-local.mjs" "/tmp/protect-local.mjs"; do
      [ -f "$m" ] && { MJS="$m"; break; }
    done
  fi
  if [ -n "$NODE" ] && [ -n "$MJS" ]; then
    say "node: $NODE   mjs: $MJS"
    say "--- status ---"
    "$NODE" "$MJS" status --psql "$PSQL_SHOW" 2>&1 | sed 's/^/  /' | tee -a "$OUT" >/dev/null
    say "--- enable --dry-run (writes NOTHING) ---"
    "$NODE" "$MJS" enable --dry-run --psql "$PSQL_SHOW" 2>&1 | sed 's/^/  /' | tee -a "$OUT" >/dev/null
  else
    say "skipped (node or protect-local.mjs not found)."
    say "run:  <node> protect-local.mjs enable --dry-run --psql \"$PSQL_SHOW\""
  fi
fi

head_ "Done"
say "Report written to: $OUT  — send it back (read-only; masked unless --full)."
[ "$FULL" = 1 ] && say "Reminder: --full output is sensitive — do not commit it to a public repo."
