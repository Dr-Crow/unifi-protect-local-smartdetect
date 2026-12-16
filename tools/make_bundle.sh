#!/usr/bin/env bash
# Assemble the console bundle you copy to the gateway. Run on the Mac from the project root:
#   tools/make_bundle.sh [full|base]
# Produces dist/bundle-<profile>/ with the patched files, scripts, re-patcher and units.
set -euo pipefail
PROFILE=${1:-full}
PROJ=$(cd "$(dirname "$0")/.." && pwd)
SRC="$PROJ/build/7.3.74"; [ "$PROFILE" = base ] && SRC="$PROJ/build/7.3.74-base"
OUT="$PROJ/dist/bundle-$PROFILE"

[ -f "$SRC/service.js" ] || { echo "build $PROFILE first: python3 -I tools/patch.py <stock be> <stock fe> $SRC --profile $PROFILE"; exit 1; }
rm -rf "$OUT"; mkdir -p "$OUT/systemd"
cp "$SRC/service.js" "$SRC/swai-7.3.31.js" "$OUT/"
cp "$PROJ/tools/install.sh" "$PROJ/tools/rollback.sh" "$PROJ/tools/uninstall.sh" "$OUT/"
cp "$PROJ/tools/patch.py" "$PROJ/tools/repatch.py" "$OUT/"
cp "$PROJ"/tools/systemd/*.service "$PROJ"/tools/systemd/*.path "$OUT/systemd/"
chmod +x "$OUT"/*.sh "$OUT/repatch.py"
( cd "$OUT" && sha256sum service.js swai-7.3.31.js > SHA256SUMS )
echo "bundle: $OUT"
ls -1 "$OUT" "$OUT/systemd"
