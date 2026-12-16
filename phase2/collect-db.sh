#!/usr/bin/env bash
# phase2/collect-db.sh — READ-ONLY Postgres discovery for protect-local (round 2).
#
# The first recon (collect.sh) couldn't reach Postgres: this console uses PEER authentication,
# so a valid login means running psql AS the OS user that owns the postgres process (it maps
# to a database role of the same name). "root" and "unifi-protect" are not roles, so those
# guesses failed. This script finds the postgres OS user, enumerates the real roles/databases,
# locates the database + jsonb column that holds 'smartDetectAgreement', and dumps exactly the
# schema protect-local needs. If it can find node + protect-local.mjs it also runs
# `status` and `enable --dry-run` for you.
#
# It changes NOTHING. Every statement runs inside a READ ONLY transaction.
#
#   sudo ./collect-db.sh                   # masked report -> stdout + ./protect-local-phase2-db.txt
#   sudo ./collect-db.sh --out /tmp/r.txt
#   sudo ./collect-db.sh --full            # do NOT mask identifiers (local use only; do NOT commit)
#   sudo ./collect-db.sh --no-tool         # skip the protect-local status / dry-run step
#
# Env overrides: PL_NODE (node binary), PL_MJS (path to protect-local.mjs),
#   PL_PGUSER (force the postgres OS user instead of auto-detecting it).
#
# ⚠  --full output exposes the NVR device id, which is the signing secret for the acceptance
#    token. Keep --full private; the masked report is enough — protect-local confirms the
#    secret on-device without anyone copying it.
set -u

OUT="./protect-local-phase2-db.txt"
FULL=0
NOTOOL=0
while [ $# -gt 0 ]; do
  case "$1" in
    --out) OUT="$2"; shift 2;;
    --full) FULL=1; shift;;
    --no-tool) NOTOOL=1; shift;;
    -h|--help) sed -n '2,20p' "$0"; exit 0;;
    *) echo "unknown arg: $1" >&2; exit 2;;
  esac
done

: > "$OUT" 2>/dev/null || { echo "cannot write $OUT" >&2; exit 1; }
say()   { printf '%s\n' "$*" | tee -a "$OUT"; }
head_() { say ""; say "===== $* ====="; }
mask()  { # mask a value unless --full
  local v="$1"
  [ "$FULL" = 1 ] && { printf '%s' "$v"; return; }
  local n=${#v}
  if [ "$n" -le 6 ]; then printf '***'; else printf '%s…%s' "${v:0:3}" "${v: -2}"; fi
}

say "protect-local Phase 2 DB report — $(date -u '+%Y-%m-%dT%H:%M:%SZ')  (read-only)"
[ "$FULL" = 1 ] && say "MODE: --full (identifiers NOT masked — keep this file private)" \
                || say "MODE: masked (safe-ish to share; still review before posting)"
[ "$(id -u)" = 0 ] || say "WARNING: not running as root; peer auth to postgres will likely fail."

# ---- how to run psql as the postgres superuser (peer auth) --------------------------------
PU="${PL_PGUSER:-}"
if [ -z "$PU" ]; then
  PU="$(ps -o user= -C postgres 2>/dev/null | head -1 | tr -d ' ')"
  [ -z "$PU" ] && PU="$(ps -o user= -p "$(pgrep -nx postgres 2>/dev/null)" 2>/dev/null | tr -d ' ')"
fi
PU="${PU:-postgres}"
say "postgres server OS user: $PU  (override with PL_PGUSER=...)"

if command -v sudo >/dev/null 2>&1; then HAVE_SUDO=1; else HAVE_SUDO=0; fi
[ "$HAVE_SUDO" = 1 ] || say "note: sudo not found — using 'su $PU' instead"

# run_as_pu DB  (SQL on stdin) -> stdout ; connects to DB as OS user $PU
run_as_pu() {
  local db="$1"
  if [ "$HAVE_SUDO" = 1 ]; then
    sudo -u "$PU" psql -d "$db" -tAqX -v ON_ERROR_STOP=1 -f - 2>&1
  else
    local tf; tf="$(mktemp)"; cat > "$tf"; chmod 644 "$tf"
    su "$PU" -s /bin/sh -c "psql -d '$db' -tAqX -v ON_ERROR_STOP=1 -f '$tf'" 2>&1
    rm -f "$tf"
  fi
}

# q DB SQL -> run one SELECT inside a strict READ ONLY transaction
q() {
  printf 'BEGIN;\nSET TRANSACTION READ ONLY;\n%s\nROLLBACK;\n' "$2" | run_as_pu "$1"
}

# ---- reachability + enumeration -----------------------------------------------------------
head_ "Postgres reachability (as $PU)"
PROBE="$(q postgres 'SELECT 1;')"
if ! printf '%s' "$PROBE" | grep -q '^1$'; then
  say "could NOT connect as '$PU'. psql said:"
  printf '%s\n' "$PROBE" | sed 's/^/  /' | tee -a "$OUT" >/dev/null
  say ""
  say "Try: find the postgres process owner and pass it, e.g.  PL_PGUSER=<user> sudo ./collect-db.sh"
  say "     ( ps -o user=,args -C postgres | head )"
  exit 1
fi
say "connected: yes"

head_ "Roles"
q postgres 'SELECT rolname FROM pg_roles ORDER BY 1;' | sed 's/^/  /' | tee -a "$OUT" >/dev/null

head_ "Databases"
DBS="$(q postgres 'SELECT datname FROM pg_database WHERE datallowconn AND NOT datistemplate ORDER BY 1;')"
printf '%s\n' "$DBS" | sed 's/^/  /' | tee -a "$OUT" >/dev/null

# ---- locate the agreement db / table / column ---------------------------------------------
head_ "Locate smartDetectAgreement"
DB=""; T=""; COL=""
for d in $DBS; do
  [ -n "$d" ] || continue
  cols="$(q "$d" "SELECT table_name||'|'||column_name FROM information_schema.columns
               WHERE data_type IN ('jsonb','json')
                 AND table_schema NOT IN ('pg_catalog','information_schema');")"
  while IFS='|' read -r t col; do
    [ -n "$t" ] || continue
    hit="$(q "$d" "SELECT 1 FROM \"$t\" WHERE \"$col\" ? 'smartDetectAgreement' LIMIT 1;")"
    if [ "$hit" = "1" ]; then DB="$d"; T="$t"; COL="$col"; break; fi
  done <<< "$cols"
  [ -n "$DB" ] && break
done

if [ -z "$DB" ]; then
  say "could NOT find a jsonb column containing 'smartDetectAgreement' in any database."
  say "jsonb columns seen (for manual inspection):"
  for d in $DBS; do
    [ -n "$d" ] || continue
    q "$d" "SELECT '$d.'||table_name||'.'||column_name FROM information_schema.columns
            WHERE data_type IN ('jsonb','json') AND table_schema NOT IN ('pg_catalog','information_schema');" \
      | sed 's/^/  /' | tee -a "$OUT" >/dev/null
  done
  exit 1
fi

say "agreement: database=\"$DB\"  table=\"$T\"  column=\"$COL\""
[ "$HAVE_SUDO" = 1 ] && PSQL_SHOW="sudo -u $PU psql -d $DB" || PSQL_SHOW="su $PU -s /bin/sh -c 'psql -d $DB'"
say "protect-local --psql value:  $PSQL_SHOW"

# ---- the schema protect-local needs -------------------------------------------------------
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

# ---- optional: let protect-local confirm against the live DB ------------------------------
if [ "$NOTOOL" = 0 ]; then
  head_ "protect-local status + enable --dry-run"
  NODE="${PL_NODE:-}"
  if [ -z "$NODE" ]; then
    for n in node24 /usr/bin/node24 node /usr/bin/node; do command -v "$n" >/dev/null 2>&1 && { NODE="$n"; break; }; done
  fi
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
    say "skipped (node or protect-local.mjs not found; set PL_NODE / PL_MJS, or pass --no-tool)."
    say "run manually:  $NODE protect-local.mjs enable --dry-run --psql \"$PSQL_SHOW\""
  fi
fi

head_ "Done"
say "Report written to: $OUT"
say "Send back this report. It is read-only and (unless --full) masked."
[ "$FULL" = 1 ] && say "Reminder: --full output is sensitive — do not commit it to a public repo."
