#!/usr/bin/env bash
# Exercise install.sh / rollback.sh / uninstall.sh / repatch.py in a disposable container
# with a fake Protect layout. Run from the Mac:  tools/test_scripts.sh
# Image has python3 + bash; systemctl/journalctl/node are stubs. node --check is stubbed to
# pass (real node --check already runs on the Mac during the build), so this tests flow, not JS.
set -euo pipefail
PROJ=$(cd "$(dirname "$0")/.." && pwd)
[ -f "$PROJ/dist/bundle-full/service.js" ] || { echo "run tools/make_bundle.sh full first"; exit 1; }
exec docker run --rm --network none \
  -v "$PROJ/reference/Protect-7.3.70-vs-7.3.74/gateway-7.3.74:/stock:ro" \
  -v "$PROJ/dist/bundle-full:/bundle:ro" \
  python:3.12-slim-bookworm bash -euo pipefail -c '
APP=/usr/share/unifi-protect/app
DIST=$APP/node_modules/@ubnt/unifi-protect-ui-internal/dist
mkdir -p "$DIST" /data /usr/local/bin
# --- stubs ---
cat >/usr/local/bin/systemctl <<"S"
#!/bin/bash
st=/tmp/svc
case "$1" in
  restart|start) [ "$2" = unifi-protect ] && echo active >$st; exit 0 ;;
  stop) [ "$2" = unifi-protect ] && echo inactive >$st; exit 0 ;;
  is-active) shift; [ "$1" = --quiet ] && shift
    if [ "$1" = unifi-protect ]; then
      a=$(cat $st 2>/dev/null || echo active)
      if [ "${FAIL_PATCHED:-0}" = 1 ] && [ "$(sha256sum /usr/share/unifi-protect/app/service.js|cut -c1-8)" = 4be403a6 ]; then a=inactive; fi
      [ "$a" = active ]; exit $?
    fi; exit 0 ;;
  enable|disable|daemon-reload|show) exit 0 ;;
  *) exit 0 ;;
esac
S
printf "#!/bin/sh\necho fake journal\n" >/usr/local/bin/journalctl
printf "#!/bin/sh\nexit 0\n" >/usr/local/bin/node24   # stubbed node --check: always OK
ln -sf /usr/local/bin/node24 /usr/local/bin/node
chmod +x /usr/local/bin/*
reset_stock() {
  install -m 644 /stock/service.js $APP/service.js
  rm -f "$DIST"/swai-*.js
  install -m 644 /stock/swai-7.3.31.js $DIST/swai-7.3.31.js
  echo active >/tmp/svc
}
echo fake-ui-backup >/tmp/ui-backup.zip
h() { sha256sum "$1" | cut -c1-8; }
pass=0; fail=0
check() { if eval "$2"; then echo "ok   $1"; pass=$((pass+1)); else echo "FAIL $1"; fail=$((fail+1)); fi; }
# Markers
BE_M="Saved local Smart Detection agreement"
FE_M="localAgreement:!0"

echo "== 1. refuses without a settings backup"
reset_stock
if /bundle/install.sh >/tmp/o 2>&1; then r=0; else r=$?; fi
check "exit non-zero" "[ $r -ne 0 ]"
check "stock untouched" "[ \$(h $APP/service.js) = 5e843ae5 ]"

echo "== 2. install (full) + persistence deploy"
reset_stock
/bundle/install.sh --ui-backup /tmp/ui-backup.zip >/tmp/o 2>&1 || { cat /tmp/o; false; }
check "patched (full) hashes" "[ \$(h $APP/service.js) = 4be403a6 ] && [ \$(h $DIST/swai-7.3.31.js) = 4891d18c ]"
check "face/LPR markers present" "grep -q \"$BE_M\" $APP/service.js && grep -q \"$FE_M\" $DIST/swai-7.3.31.js"
check "repatcher copied to /data" "[ -f /data/protect-local/tools/repatch.py ] && [ -f /data/protect-local/tools/patch.py ]"
check "systemd units installed" "[ -f /etc/systemd/system/unifi-protect-local-smartdetect.service ] && [ -f /etc/systemd/system/unifi-protect-local-smartdetect.path ]"

echo "== 3. repatch is idempotent on an already-patched system"
before=$(h $APP/service.js)
python3 -I /data/protect-local/tools/repatch.py >/tmp/o 2>&1
check "says already patched" "grep -q \"already patched\" /tmp/o"
check "no change" "[ \$(h $APP/service.js) = $before ]"

echo "== 4. Protect UPDATE reverts files to stock AND renames the UI bundle -> repatch re-applies"
install -m 644 /stock/service.js $APP/service.js
rm -f "$DIST"/swai-*.js
install -m 644 /stock/swai-7.3.31.js $DIST/swai-7.3.99.js   # new version filename, stock content
python3 -I /data/protect-local/tools/repatch.py --restart >/tmp/o 2>&1 || { cat /tmp/o; false; }
check "backend re-patched" "[ \$(h $APP/service.js) = 4be403a6 ]"
check "renamed UI bundle re-patched" "grep -q \"$FE_M\" $DIST/swai-7.3.99.js"
check "restarted Protect" "grep -q \"restarted unifi-protect\" /tmp/o"
check "stock backup kept" "ls -d /data/protect-local/auto-* >/dev/null 2>&1"

echo "== 5. fail-safe: unknown build (anchors absent) -> repatch leaves it, exits 0"
reset_stock
echo "\"use strict\";console.log(\"totally different protect build\");" > $APP/service.js
u=$(h $APP/service.js)
python3 -I /data/protect-local/tools/repatch.py >/tmp/o 2>&1; rc=$?
check "exit 0 (boot not blocked)" "[ $rc -eq 0 ]"
check "file left unchanged" "[ \$(h $APP/service.js) = $u ]"
check "logged anchors mismatch" "grep -qi \"anchors do not match\" /tmp/o"

echo "== 6. kill-switch disables repatch"
reset_stock
touch /data/protect-local/DISABLED
python3 -I /data/protect-local/tools/repatch.py >/tmp/o 2>&1
check "did nothing" "[ \$(h $APP/service.js) = 5e843ae5 ] && grep -q kill-switch /tmp/o"
rm -f /data/protect-local/DISABLED

echo "== 7. install again, then uninstall restores stock and removes units"
reset_stock
/bundle/install.sh --ui-backup /tmp/ui-backup.zip >/tmp/o 2>&1 || { cat /tmp/o; false; }
/bundle/uninstall.sh >/tmp/o 2>&1 || { cat /tmp/o; false; }
check "stock restored" "[ \$(h $APP/service.js) = 5e843ae5 ] && [ \$(h $DIST/swai-7.3.31.js) = c0dcd25e ]"
check "units removed" "[ ! -f /etc/systemd/system/unifi-protect-local-smartdetect.service ] && [ ! -f /etc/systemd/system/unifi-protect-local-smartdetect.path ]"
check "tools removed" "[ ! -d /data/protect-local/tools ]"

echo "$pass passed, $fail failed"; [ $fail = 0 ]
'
