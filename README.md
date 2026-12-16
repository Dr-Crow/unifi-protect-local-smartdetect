# unifi-protect-local-smartdetect

Enable UniFi Protect **Smart Detection**, **Face Recognition** and **License Plate
Recognition** on a gateway you own, **entirely locally** — no ui.com account required, with
Remote Access left off.

UniFi Protect gates these features behind an "Ironclad agreement" that is normally signed
through Ubiquiti's cloud (ui.com). On a console with no cloud account and Remote Access
disabled, the toggles stay greyed out. This project records that acceptance **locally** —
the same shape the cloud would write — so the features turn on without ever contacting
ui.com and without turning Remote Access on.

> **Disclaimer.** This is an independent interoperability / right-to-repair project for
> hardware you own. It is **not affiliated with, endorsed by, or sponsored by Ubiquiti
> Inc.** "UniFi" and "UniFi Protect" are trademarks of Ubiquiti. **No Ubiquiti code is
> included or redistributed here** — only short anchor strings needed to locate patch
> points. Face recognition is biometric processing; obtaining any required consent for
> recording is the operator's responsibility (e.g. BIPA and similar laws). Modifying your
> console is at your own risk; keep the backups this tooling makes.

## Tested on

The data-write path has been validated end-to-end (including a transaction-rollback test of
the exact write and of a restore) on:

| | |
|---|---|
| Hardware | UniFi Cloud Gateway Fiber (UCG-Fiber), aarch64 |
| UniFi OS | 6.0.19 |
| UniFi Protect | 7.3.74 (web UI bundle `swai-7.3.31.js`) |
| OS | Debian 13 (trixie) |
| Node | bundled `node24` (v24.x) |
| Datastore | PostgreSQL on port **5433**, database `unifi-protect` |

It should apply to nearby Protect 7.3.x builds — the data path keys off the database shape,
not minified bundle identifiers — but only the versions above are confirmed. Face/LPR also
require camera hardware (or an AI Key) that actually supports those detections.

## What the patch does

On this Protect version the NVR is the single row of the Postgres table `nvrs`, and the
feature gates in `service.js` reduce to:

```
smart detection : smartDetection.enable  &&  smartDetectAgreement.status is set
face / LPR       : the above  &&  smartDetectAgreement.status !== "local"  &&  the per-feature flag
```

So `enable` sets three `json` columns on that row:

| column | value written |
|---|---|
| `smartDetectAgreement` | `{"status":"agreed","lastUpdateAt":<now>}` |
| `smartDetection` | `{"enable":true,"faceRecognition":true,"licensePlateRecognition":true}` |
| `agreements` | `{"smartDetectAgreement":{"data":<JWT>}}` |

A plain `"agreed"` status (anything other than `"local"`) satisfies the Face/LPR gates
**with zero edits to vendor code**, and Remote Access stays off. The `<JWT>` is HS256-signed
with the NVR device id — exactly what Protect's own `getNvrDeviceId` returns — so Protect's
`checkSmartDetectAgreement` verifies it locally and never reaches out to Ubiquiti's Ironclad
service. Because it is data, not a code patch, nothing needs re-applying after a Protect
update.

### Two paths

- **`enable` — headless data write (default).** Writes the three columns above straight into
  Postgres. Version-generic and update-proof. **This is the recommended path.**
- **`patch` — code patch (fallback).** Patches `service.js` and the `swai-*.js` UI bundle by
  exact anchor (hash-gated, fail-safe). Use it only if the data path hits a schema surprise,
  or with `--ui` to make the stock toggles clickable in the web UI with Remote Access off.
  `repatch` + systemd units keep it applied across updates.

## Quick start

Run on the gateway as root. Point `--psql` at Protect's database (port 5433):

```bash
PSQL="sudo -u postgres psql -p 5433 -d unifi-protect"

# 1. See the current state (read-only)
node protect-local.mjs status --psql "$PSQL"

# 2. Take a database backup you can restore from
node protect-local.mjs backup-db --psql "$PSQL"

# 3. Preview the exact SQL, change nothing
node protect-local.mjs enable --dry-run --psql "$PSQL"

# 4. Enable (auto-writes a backup first), then restart Protect
node protect-local.mjs enable --psql "$PSQL"
systemctl restart unifi-protect
```

Undo at any time:

```bash
node protect-local.mjs revert --psql "$PSQL"   # clears the agreement + flags (also backs up first)
# or restore an exact prior snapshot:
node protect-local.mjs restore-db --file /data/protect-local/db/nvrs-<stamp>.sql --psql "$PSQL"
systemctl restart unifi-protect
```

The full command/flag reference is in [`node/README.md`](node/README.md); a step-by-step
walkthrough is in [`docs/USER-GUIDE.md`](docs/USER-GUIDE.md).

## Backups & safety

- `enable`, `disable` and `revert` **write a restore `.sql` first** (under
  `/data/protect-local/db/`) capturing the exact prior values of the columns they touch —
  skip with `--no-backup`. Restore with `restore-db --file …` or by feeding the file to
  `psql` on stdin.
- `--dry-run` on any writing command prints exactly what it would do and changes nothing.
- The code-patch path backs up every stock file before changing it, requires each patched
  bundle to pass `node --check`, refuses to apply on any anchor mismatch (leaving stock
  untouched), and has a kill-switch (`touch /data/protect-local/DISABLED`).

## Repository layout

```
node/
  protect-local.mjs   the tool — one self-contained Node CLI, no npm deps
  test/run.mjs        offline test suite (25 checks)
  README.md           full command / flag reference
tools/                reference implementation of the code-patch path (Python + shell + systemd)
docs/USER-GUIDE.md    step-by-step walkthrough
research/face-lpr.md  why a non-"local" status unlocks Face/LPR, from the stock code
CONTRIBUTING.md       how to help / port to other versions
```

Ubiquiti's stock and patched bundles are **not** in this repo (see `.gitignore`); the tool
operates on the copies already installed on your console.

## License

[MIT](LICENSE).
