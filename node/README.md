# protect-local

Enable UniFi Protect **Smart Detection**, **Face Recognition** and **License Plate
Recognition** on a gateway you own, **locally** — no ui.com account, Remote Access off.

One self-contained Node script (`protect-local.mjs`). Node builtins only — nothing to
`npm install`. Drop it on the console and run it.

> This edits software on a console you own, for local use. Face recognition is biometric
> processing; recording consent is the operator's responsibility (BIPA and similar laws).

## Two ways to enable

### `enable` — headless data write (default, `--method db`)

On Protect 7.3.74 the datastore is **PostgreSQL on `:5433`** (db `unifi-protect`) and the
NVR is the single row of table **`nvrs`**. `enable` sets three of its `json` columns,
straight in the DB:

| column | written value |
|---|---|
| `smartDetectAgreement` | `{"status":"agreed","lastUpdateAt":<now>}` |
| `smartDetection` | `{"enable":true,"faceRecognition":true,"licensePlateRecognition":true}` (per `--features`) |
| `agreements` | `{"smartDetectAgreement":{"data":<JWT>}}` |

Every Face/LPR gate in `service.js` reduces to `status && "local" !== status && <flag>`, so
a plain **`"agreed"`** status (not `"local"`) unlocks them with **zero edits to vendor code**
and Remote Access off. The `<JWT>` is HS256-signed with the NVR device id
(`nvrs.deviceId` — exactly what `getNvrDeviceId` returns for a primary NVR); pre-signing it
makes Protect's `checkSmartDetectAgreement` **verify cleanly instead of calling Ironclad
cloud**. It's data, not a code patch, so nothing needs re-applying after a Protect update —
and it's version-generic (depends on the DB shape, not minified bundle identifiers).

The signing secret comes from `nvrs.deviceId` directly; if an acceptance JWT already exists
the tool also verifies it to be sure. `--dry-run` prints the exact SQL and changes nothing.

> Why it can't un-grey the stock web-UI buttons with Remote Access off: the compiled UI
> disables the toggle on an independent `|| !isRemoteAccessEnabled` term, and that flag is
> runtime-only (not stored in the DB), so no data write can flip it. The data write instead
> sets the feature **state** directly — there's no button to click. The buttons appear
> on-but-greyed; the features are on and working. If you want them clickable in the stock
> UI with RA off, use `patch --ui`.

### `patch` — code patch (fallback / for in-UI toggling)

The proven patch of `service.js` and the `swai-*.js` UI bundle (full profile). Use it if
the data path hits a schema surprise, or with `--ui` so the stock toggles become clickable
in the web UI with Remote Access off.

Version-pinned by stock hash + exact anchors, and **fail-safe**: on any anchor mismatch it
leaves the stock files untouched. `repatch` re-applies it idempotently and can be wired to
systemd for update survival (`install-persistence`).

## Quick start (on the gateway, as root)

```
PSQL="sudo -u postgres psql -p 5433 -d unifi-protect"
node protect-local.mjs status     --psql "$PSQL"   # read-only: what's installed, DB state
node protect-local.mjs backup-db  --psql "$PSQL"   # snapshot the columns enable will touch
node protect-local.mjs enable --dry-run --psql "$PSQL"  # show the SQL it would run, change nothing
node protect-local.mjs enable     --psql "$PSQL"   # headless: write acceptance + enable all (backs up first)
systemctl restart unifi-protect                    # pick up the DB change
```

Enable only some features:

```
node protect-local.mjs enable  --features smart,face      # Smart Detection + Face, no LPR
node protect-local.mjs disable --features lpr             # turn LPR back off
```

Undo everything:

```
node protect-local.mjs revert --psql "$PSQL"               # restore stock bundles + clear local agreement (backs up first)
node protect-local.mjs restore-db --file <backup.sql> --psql "$PSQL"   # or restore an exact prior snapshot
```

## Commands

| Command | What it does |
|---|---|
| `status` | Read-only: bundle paths, patch state, DB agreement status, feature flags, whether the device-id secret is present and the token verifies. `--json` for machine output. |
| `enable [--features ...]` | Headless DB write of acceptance + flags (default; writes a DB backup first). `--method patch` to code-patch instead. |
| `disable [--features ...]` | Clear the selected feature flags in the DB (backs up first). |
| `backup-db [--out FILE]` | Snapshot the columns `enable`/`disable`/`revert` touch to a restore `.sql` (default under `/data/protect-local/db/`). |
| `restore-db --file FILE` | Restore a `backup-db` snapshot (fed to psql on stdin, so it needs no db-user file access). |
| `patch [--ui] [--profile full\|base]` | Apply the code patch to installed bundles. `--ui` documents intent to allow in-UI toggling. |
| `repatch [--restart]` | Idempotent re-apply (for systemd); fail-safe, exits 0 unless `--restart` itself fails. |
| `install-persistence` / `remove-persistence` | systemd units: re-patch before boot and on bundle change. For the code-patch route only. |
| `revert` | Restore the most recent stock backup and clear the local agreement + flags. |
| `uninstall` | `remove-persistence`, then `revert`. |

### Global flags

`--app-dir DIR` (default `/usr/share/unifi-protect/app`) · `--backup-root DIR`
(default `/data/protect-local`) · `--node PATH` · `--psql "psql ..."` · `--db NAME` ·
`--nvr-id VALUE` · `--file FILE` · `--out FILE` · `--no-backup` · `--profile full|base` ·
`--dry-run` · `--yes` · `--json`

- `--psql` overrides the whole base command (connection is site-specific), e.g.
  `--psql "sudo -u postgres psql -p 5433 -d unifi-protect"`. The tool adds `-tAqX` /
  `ON_ERROR_STOP=1` itself if you leave them out.
- `--nvr-id` overrides the signing secret; by default it is the NVR `deviceId`, read from
  the row (what Protect's `getNvrDeviceId` returns for a primary NVR).
- `--no-backup` skips the automatic pre-write DB backup. `--out` sets the backup path;
  `--file` points `restore-db` at a backup to apply.

## Profiles

- **full** (default) — Smart Detection **+** Face **+** LPR. The local acceptance stores the
  real contract version, so all gates pass unmodified. Face/LPR still need camera hardware
  that supports them.
- **base** — Smart Detection only; Face/LPR forced off (stores the `"local"` marker, which
  the stock gates keep face/LPR disabled under).

## Safety

- `enable`, `disable` and `revert` write a restore `.sql` **before** touching the DB (skip
  with `--no-backup`); restore with `restore-db --file …`.
- The DB path locates the `nvrs` row before writing; the code path refuses (leaves stock)
  on any anchor mismatch, and every patched file must pass `node --check` before install.
- Stock files are backed up before any code change; `revert` restores them exactly.
- Kill-switch: `touch /data/protect-local/DISABLED` stops `repatch` from doing anything.
- `--dry-run` on `enable`/`disable`/`patch`/`revert`/`backup-db`/`restore-db` prints the
  exact SQL / edits and changes nothing.

## Status

Validated end-to-end on UniFi Protect 7.3.74 (UI 7.3.31) on a Cloud Gateway Fiber: the DB
path's `status`, `enable --dry-run`, the real write (exercised inside a transaction and
rolled back), and backup/restore were all confirmed against the live datastore. Offline
tests (25/25) cover HS256 compatibility with Protect's `jsonwebtoken`, feature parsing,
secret handling, and the code patch against the real stock bundles. A real `enable` still
needs an operator decision and a Protect restart — see the [user guide](../docs/USER-GUIDE.md).

## Tests

```
node test/run.mjs
```

Offline only — no device, DB, or network. Covers HS256 compatibility (against a real
jsonwebtoken token), feature parsing, secret discovery, and the code patch applied to the
actual stock bundles (markers, idempotency, `node --check`, fail-safe on anchor miss).
