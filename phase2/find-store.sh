#!/usr/bin/env bash
# phase2/find-store.sh — READ-ONLY: locate UniFi Protect's datastore.
#
# The system Postgres cluster holds only UniFi OS platform DBs (ucs/uid/ulp/unifi-access/
# -core/-credential-server/-directory/-user-assets) — NO Protect database and no
# 'smartDetectAgreement'. So Protect keeps its NVR/agreement data in its own store. This
# script finds it: the Protect process's live DB connections, listening DB ports, which
# datastore daemons/clients are present, and config/env hints. If a local MongoDB is
# reachable it searches every db/collection for the document containing 'smartDetectAgreement'
# and prints that db.collection + the document's top-level keys (no values).
#
# It changes NOTHING. Mongo access is listDatabases / getCollectionNames / findOne only.
#
#   ./find-store.sh                  # masked report -> stdout + ./protect-local-phase2-store.txt
#   ./find-store.sh --out /tmp/r.txt
#   ./find-store.sh --full           # do NOT mask identifiers (local use only; do NOT commit)
#
# Env overrides: PL_PID (protect pid), PL_MONGO_PORT, PL_MONGO (mongosh|mongo binary).
set -u

OUT="./protect-local-phase2-store.txt"
FULL=0
while [ $# -gt 0 ]; do
  case "$1" in
    --out) OUT="$2"; shift 2;;
    --full) FULL=1; shift;;
    -h|--help) sed -n '2,19p' "$0"; exit 0;;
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
have()  { command -v "$1" >/dev/null 2>&1; }
line()  { printf '  %-14s %s\n' "$1" "$2" | tee -a "$OUT" >/dev/null; }

say "protect-local Phase 2 STORE report — $(date -u '+%Y-%m-%dT%H:%M:%SZ')  (read-only)"
[ "$FULL" = 1 ] && say "MODE: --full (identifiers NOT masked — keep this file private)" \
                || say "MODE: masked (safe-ish to share; still review before posting)"
[ "$(id -u)" = 0 ] || say "WARNING: not running as root; process/connection reads may be limited."

# ---- Protect process ----------------------------------------------------------------------
PID="${PL_PID:-}"
[ -z "$PID" ] && PID="$(pgrep -f 'unifi-protect/app/service.js' 2>/dev/null | head -1)"
[ -z "$PID" ] && PID="$(pgrep -f 'unifi-protect' 2>/dev/null | head -1)"
say ""
say "protect pid: ${PID:-NOT FOUND}"

head_ "Protect DB-ish network connections"
if have ss; then
  if [ -n "$PID" ]; then
    ss -tnp 2>/dev/null | grep -E "pid=$PID," | sed 's/^/  /' | tee -a "$OUT" >/dev/null
  fi
  say "listening DB-ish ports:"
  ss -lntp 2>/dev/null | grep -E ':(27017|27117|5432|5433|3306|6379|9042)' | sed 's/^/  /' | tee -a "$OUT" >/dev/null
else
  say "  ss not available"
fi

head_ "Datastore daemons / clients present"
X="$(pgrep -a mongod 2>/dev/null | head -1)";    line "mongod:"   "${X:-<none>}"
X="$(pgrep -a postgres 2>/dev/null | head -1)";  line "postgres:" "${X:-<none>}"
for c in mongosh mongo psql; do have "$c" && line "$c:" "$(command -v "$c")"; done

head_ "Protect env hints (keys; secret-ish values masked)"
if [ -n "$PID" ] && [ -r "/proc/$PID/environ" ]; then
  tr '\0' '\n' < "/proc/$PID/environ" 2>/dev/null \
    | grep -iE 'mongo|postgre|^pg|db|uri|url|store|host|port|data' \
    | while IFS= read -r kv; do
        k="${kv%%=*}"; v="${kv#*=}"
        case "$k" in
          *PASS*|*SECRET*|*TOKEN*|*KEY*|*PWD*|*URI*|*URL*) say "  $k=$(mask "$v")";;
          *) say "  $k=$v";;
        esac
      done
else
  say "  /proc/$PID/environ not readable"
fi

head_ "Config hints under Protect dirs (host/creds redacted)"
for d in /data/unifi-protect /srv/unifi-protect /usr/share/unifi-protect; do
  [ -d "$d" ] || continue
  find "$d" -maxdepth 3 -type f \( -name '*.json' -o -name '*.conf' -o -name '*.env' -o -name '*.yaml' -o -name '*.yml' \) -size -1M 2>/dev/null \
    | while IFS= read -r f; do
        m="$(grep -aoiE 'mongodb(\+srv)?://[^"'"'"' ]{1,80}|127\.0\.0\.1:(27117|27017|5432)' "$f" 2>/dev/null | head -1)"
        [ -n "$m" ] && say "  $f: $(printf '%s' "$m" | sed 's#//[^@]*@#//<redacted>@#')"
      done
done

# ---- optional Mongo probe -----------------------------------------------------------------
MPORT="${PL_MONGO_PORT:-}"
if [ -z "$MPORT" ] && have ss; then
  for p in 27117 27017; do ss -lnt 2>/dev/null | grep -qE ":$p([^0-9]|$)" && { MPORT="$p"; break; }; done
fi
MCLI="${PL_MONGO:-}"
if [ -z "$MCLI" ]; then for c in mongosh mongo; do have "$c" && { MCLI="$c"; break; }; done; fi

head_ "MongoDB probe"
if [ -n "$MCLI" ] && [ -n "$MPORT" ]; then
  say "client=$MCLI  port=$MPORT  host=127.0.0.1"
  DBS="$("$MCLI" --quiet --host 127.0.0.1 --port "$MPORT" --eval 'db.adminCommand({listDatabases:1}).databases.forEach(function(d){print(d.name)})' 2>&1)"
  if printf '%s' "$DBS" | grep -qiE 'error|refused|cannot|auth|Unauthorized'; then
    say "could not list databases:"
    printf '%s\n' "$DBS" | sed 's/^/  /' | tee -a "$OUT" >/dev/null
  else
    say "databases:"
    printf '%s\n' "$DBS" | sed 's/^/  /' | tee -a "$OUT" >/dev/null
    say "searching every collection for smartDetectAgreement (findOne only) ..."
    printf '%s\n' "$DBS" | while IFS= read -r d; do
      [ -n "$d" ] || continue
      "$MCLI" --quiet --host 127.0.0.1 --port "$MPORT" "$d" --eval '
        db.getCollectionNames().forEach(function(c){
          try {
            var doc = db.getCollection(c).findOne();
            if (doc && JSON.stringify(doc).indexOf("smartDetectAgreement") >= 0) {
              var loc = doc.smartDetectAgreement ? "top-level" : "nested";
              print("HIT db="+db.getName()+" collection="+c+" smartDetectAgreement="+loc+" topKeys="+Object.keys(doc).join(","));
            }
          } catch (e) {}
        });
      ' 2>/dev/null | sed 's/^/  /' | tee -a "$OUT" >/dev/null
    done
    say "(a HIT line names the db.collection protect-local must target, and where the agreement sits)"
  fi
else
  say "no local mongo client/port detected (client=${MCLI:-none} port=${MPORT:-none})."
  say "if the connections section shows Protect talking to another host:port, that is the store."
fi

head_ "Done"
say "Report written to: $OUT  — send it back (read-only; masked unless --full)."
