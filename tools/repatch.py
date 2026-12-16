#!/usr/bin/env python3
"""Re-apply the local Smart Detection patch to whatever UniFi Protect build is installed.

Runs on the console (from systemd, before unifi-protect, and on a file-change watch).
Designed to survive Protect updates: it patches by ANCHOR, not by version hash, so a new
Protect release whose bundle still contains the same anchors is patched automatically.

Fail-safe by construction:
  * a kill-switch file disables it,
  * it is idempotent (does nothing if already patched),
  * if any anchor is missing or not unique for this build, it leaves the stock files alone,
  * it only installs files that pass `node --check`,
  * it backs up the stock files first,
  * and on any problem it exits 0 so Protect still starts (stock, unpatched).

Usage:
  python3 -I repatch.py [--app-dir DIR] [--backup-root DIR] [--profile full|base]
                        [--node PATH] [--restart] [--dry-run]
Exit code is 0 unless --restart was asked and the restart itself failed.
"""
import glob
import hashlib
import os
import shutil
import subprocess
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import patch as P  # noqa: E402

APP_DIR = "/usr/share/unifi-protect/app"
BACKUP_ROOT = "/data/protect-local"
UNIT = "unifi-protect"
FE_GLOB = "node_modules/@ubnt/unifi-protect-ui-internal/dist/swai-*.js"
# Markers that prove our patch is present (and absent in stock).
BE_MARKER = "Saved local Smart Detection agreement"
FE_MARKER = "localAgreement:!0"


def log(msg):
    print(f"[repatch {time.strftime('%H:%M:%S')}] {msg}", flush=True)


def find_node(opt):
    for c in ([opt] if opt else []) + ["/usr/bin/node24", "node24", "node", "/usr/bin/node"]:
        p = shutil.which(c) or (c if os.path.isabs(c) and os.path.exists(c) else None)
        if p:
            return p
    return None


def node_check(node, path):
    try:
        subprocess.run([node, "--check", path], check=True,
                       stdout=subprocess.DEVNULL, stderr=subprocess.PIPE)
        return True
    except Exception as e:  # noqa: BLE001
        log(f"node --check failed for {path}: {getattr(e, 'stderr', b'') or e}")
        return False


def main():
    a = sys.argv[1:]

    def opt(name, default=None):
        return a[a.index(name) + 1] if name in a and a.index(name) + 1 < len(a) else default

    app_dir = opt("--app-dir", APP_DIR)
    backup_root = opt("--backup-root", BACKUP_ROOT)
    profile = opt("--profile", "full")
    restart = "--restart" in a
    dry = "--dry-run" in a
    node = find_node(opt("--node"))

    if os.path.exists(os.path.join(backup_root, "DISABLED")):
        log("kill-switch present (DISABLED); doing nothing"); return 0
    if not node:
        log("no node binary; leaving stock"); return 0

    be_path = os.path.join(app_dir, "service.js")
    fe_matches = sorted(glob.glob(os.path.join(app_dir, FE_GLOB)))
    if not os.path.exists(be_path) or not fe_matches:
        log(f"Protect files not found under {app_dir}; leaving stock"); return 0
    fe_path = fe_matches[-1]

    targets = [("service.js", be_path, BE_MARKER, P.edits_for(profile)[0]),
               (os.path.basename(fe_path), fe_path, FE_MARKER, P.edits_for(profile)[1])]

    # Already patched?
    already = []
    for _, path, marker, _edits in targets:
        already.append(marker in open(path, encoding="utf-8", errors="replace").read())
    if all(already):
        log("already patched; nothing to do"); return 0
    if any(already):
        log("partially patched (one file stock, one patched) — will re-apply to the stock one")

    # Build patched copies in memory; bail out safely on any problem.
    staged = []  # (path, new_bytes)
    for name, path, marker, edits in targets:
        data = open(path, encoding="utf-8", errors="replace").read()
        if marker in data:
            continue  # this file already patched
        try:
            new = P.apply(name, data, edits, verbose=False)
        except P.PatchError as e:
            log(f"{e}; anchors do not match this build — leaving stock, Protect will run unpatched")
            return 0
        staged.append((name, path, new.encode("utf-8")))

    if dry:
        for name, path, _ in staged:
            log(f"would patch {path}")
        return 0

    # Verify every staged file with node before touching anything on disk.
    ts = time.strftime("%Y%m%d-%H%M%S")
    work = os.path.join(backup_root, f"auto-{ts}")
    os.makedirs(os.path.join(work, "stock"), mode=0o700, exist_ok=True)
    os.chmod(backup_root, 0o700)
    for name, path, new in staged:
        tmp = os.path.join(work, name + ".new")
        with open(tmp, "wb") as f:
            f.write(new)
        if not node_check(node, tmp):
            log("patched file failed node --check; leaving stock"); return 0

    # Back up stock, then install atomically preserving owner/mode.
    for name, path, new in staged:
        st = os.stat(path)
        shutil.copy2(path, os.path.join(work, "stock", name))
        tmp = os.path.join(work, name + ".new")
        dst_tmp = path + ".protect-local.new"
        shutil.copy2(tmp, dst_tmp)
        os.chmod(dst_tmp, st.st_mode)
        os.chown(dst_tmp, st.st_uid, st.st_gid)
        os.replace(dst_tmp, path)
        log(f"patched {path} (stock backed up in {work}/stock/{name})")

    if restart:
        try:
            subprocess.run(["systemctl", "restart", UNIT], check=True)
            log(f"restarted {UNIT}")
        except Exception as e:  # noqa: BLE001
            log(f"restart failed: {e}")
            return 1
    else:
        log("patched; a Protect restart is needed for it to take effect")
    return 0


if __name__ == "__main__":
    sys.exit(main())
