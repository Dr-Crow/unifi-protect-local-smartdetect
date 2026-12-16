# unifi-protect-local-smartdetect

Enable UniFi Protect **Smart Detection**, **Face Recognition** and **License Plate
Recognition** on a gateway you own, **entirely locally** — no ui.com account required and
with Remote Access off.

UniFi Protect gates these features behind an "Ironclad agreement" that is normally signed
through Ubiquiti's cloud (ui.com). On a console with no cloud account and Remote Access
disabled, the toggles stay greyed out. This project records that acceptance **locally** —
the same record the cloud would write — so the features turn on without ever contacting
ui.com and without leaving Remote Access on.

> **Disclaimer.** This is an independent interoperability / right-to-repair project for
> hardware you own. It is **not affiliated with, endorsed by, or sponsored by Ubiquiti
> Inc.** "UniFi" and "UniFi Protect" are trademarks of Ubiquiti. **No Ubiquiti code is
> included or redistributed here** — only small anchor strings needed to locate patch
> points. Face recognition is biometric processing; obtaining any required consent for
> recording is the operator's responsibility (e.g. BIPA and similar laws). Modifying your
> console is at your own risk; keep the backups this tooling makes.

## How it works (two paths)

The analysis behind this lives in [`research/face-lpr.md`](research/face-lpr.md) and
[`PLAN.md`](PLAN.md). In short:

- Protect stores the acceptance as a JWT of `{status:<contract version>}` signed with the
  NVR device id. Every "is this cloud-signed?" gate for Face/LPR reduces to *"is the status
  something other than `local`?"* — so writing the **real contract version** (exactly what
  the cloud writes) makes a local acceptance indistinguishable from a cloud one, and all
  the Face/LPR gates pass **with zero edits to vendor code**.
- The compiled web UI greys the toggles whenever Remote Access is off (an independent
  `|| !isRemoteAccessEnabled` term that no database value can flip). So the clean path
  doesn't try to click the UI — it writes the feature **state** directly.

**Default — headless data write (`enable`).** Writes the acceptance JWT + feature flags
straight into Protect's Postgres. Version-generic (it depends on the DB schema, not on
minified bundle identifiers) and survives Protect updates with nothing to re-apply.

**Fallback — code patch (`patch`).** Patches `service.js` and the `swai-*.js` UI bundle by
exact anchor (hash-gated, fail-safe). Use it if the data path hits a schema surprise, or
with `--ui` to make the stock toggles clickable in the web UI with Remote Access off.
`repatch` + systemd units keep it applied across updates.

## Repository layout

```
node/                 the tool — one self-contained Node CLI (no npm deps) + tests
  protect-local.mjs   CLI: status / enable / disable / patch / repatch / revert / ...
  test/run.mjs        offline test suite (25 checks)
  README.md           full command reference
phase2/
  collect.sh          READ-ONLY recon to run on the gateway before the first enable
tools/                earlier Python builder + shell installer (reference implementation)
research/face-lpr.md  why the real-version signature unlocks Face/LPR locally
PLAN.md               phased plan and open questions
```

Ubiquiti's stock and patched bundles are **not** in this repo (see `.gitignore`); the tool
operates on the copies already installed on your console.

## Workflow

1. **Recon (read-only).** On the gateway, as root:
   ```
   sudo ./phase2/collect.sh
   ```
   It reports Protect version/paths/hashes, the node binary, the `unifi-protect` unit, free
   space, the Postgres connection, and the exact DB schema that holds the agreement and the
   feature flags — everything `protect-local` needs. It changes nothing.

2. **Dry run.** Using the psql connection the recon found:
   ```
   node node/protect-local.mjs enable --dry-run --psql "psql -d unifi-protect ..."
   ```
   Prints the exact SQL it would run.

3. **Enable.**
   ```
   node node/protect-local.mjs enable --psql "psql -d unifi-protect ..."
   systemctl restart unifi-protect
   ```

4. **Undo** at any time: `node node/protect-local.mjs revert`.

See [`node/README.md`](node/README.md) for every command, flag, profile, and the safety
model (backups, `node --check` gating, read-only-until-confirmed, kill-switch).

## Status

Offline-built and tested (25/25): HS256 is byte-compatible with Protect's `jsonwebtoken`,
and the code patch applies cleanly to the real stock 7.3.74 bundles. The data-write path
needs one read-only on-device confirmation of the Postgres schema (`phase2/collect.sh`)
before the first real `enable`; until then `enable --dry-run` shows precisely what it would
do. Target: Protect 7.3.74 / UI 7.3.31 on a Cloud Gateway Fiber (Debian 13).
