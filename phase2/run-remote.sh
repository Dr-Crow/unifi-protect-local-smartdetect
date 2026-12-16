#!/usr/bin/env bash
# phase2/run-remote.sh — one command, run from YOUR computer (not the gateway).
# Copies the recon scripts to the gateway, runs them there as root over SSH (READ-ONLY),
# streams the output live, and saves the report(s) back next to you.
#
#   ./phase2/run-remote.sh [user@]HOST [which]
#     HOST    gateway address, e.g. 192.0.2.1   (or set PL_GW=192.0.2.1)
#     which   find-store (default) | db | collect | all
#
# Examples:
#   ./phase2/run-remote.sh 192.0.2.1               # the current step (locate the datastore)
#   ./phase2/run-remote.sh root@192.0.2.1 all      # run every recon script
#   PL_GW=192.0.2.1 ./phase2/run-remote.sh         # host from the environment
#
# Nothing on the gateway is modified: collect.sh / collect-db.sh / find-store.sh are all
# read-only (DB access is read-only transactions / findOne). Reports are masked by default.
set -uo pipefail

HOST="${1:-${PL_GW:-}}"
WHICH="${2:-find-store}"
if [ -z "$HOST" ]; then
  echo "usage: $0 [user@]HOST [find-store|db|collect|all]   (or set PL_GW)" >&2
  exit 2
fi
case "$HOST" in *@*) TGT="$HOST";; *) TGT="root@$HOST";; esac

HERE="$(cd "$(dirname "$0")" && pwd)"      # phase2/
ROOT="$(cd "$HERE/.." && pwd)"             # repo root
DEST="$(pwd)"                              # where reports are saved locally

echo ">> gateway: $TGT"
echo ">> copying recon scripts to $TGT:/tmp ..."
scp -q "$HERE/collect.sh" "$HERE/collect-db.sh" "$HERE/find-store.sh" "$ROOT/node/protect-local.mjs" "$TGT:/tmp/" \
  || { echo "!! scp failed — check SSH access to $TGT (is SSH enabled on the console?)" >&2; exit 1; }

run_one() { # run_one <script> <report-filename>
  local script="$1" report="$2"
  echo ""
  echo ">> running $script on $TGT (read-only) ..."
  # shellcheck disable=SC2029  # we intentionally expand $script/$report locally
  ssh "$TGT" "cd /tmp && chmod +x './$script' && './$script' --out '/tmp/$report'" || \
    echo "!! $script exited non-zero (see output above) — fetching whatever it wrote"
  if scp -q "$TGT:/tmp/$report" "$DEST/$report" 2>/dev/null; then
    echo ">> saved: $DEST/$report"
  else
    echo "!! no $report produced on the gateway"
  fi
}

case "$WHICH" in
  find-store) run_one find-store.sh protect-local-phase2-store.txt ;;
  db)         run_one collect-db.sh  protect-local-phase2-db.txt ;;
  collect)    run_one collect.sh     protect-local-phase2.txt ;;
  all)        run_one collect.sh     protect-local-phase2.txt
              run_one collect-db.sh  protect-local-phase2-db.txt
              run_one find-store.sh  protect-local-phase2-store.txt ;;
  *) echo "unknown target '$WHICH' (use find-store|db|collect|all)" >&2; exit 2 ;;
esac

echo ""
echo ">> done. Send back the saved report(s) above."
