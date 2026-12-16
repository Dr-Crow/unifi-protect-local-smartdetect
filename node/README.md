# protect-local

Enable UniFi Protect **Smart Detection**, **Face Recognition** and **License Plate
Recognition** on a gateway you own, **locally** — no ui.com account, Remote Access off.

One self-contained Node script (`protect-local.mjs`). Node builtins only — nothing to
`npm install`. Drop it on the console and run it.

> This edits software on a console you own, for local use. Face recognition is biometric
> processing; recording consent is the operator's responsibility (BIPA and similar laws).

## Two ways to enable

### `enable` — headless data write (default, `--method db`)

Writes the exact acceptance record the cloud path would write — a JWT of
`{status:<actualVersion>}` signed with the NVR device id, which is byte-for-byte what
ui.com stores — **plus** the feature flags, straight into Protect's Postgres.

Because the stored agreement is signed with the real contract version, every
"is this Ironclad-signed?" gate treats it as a cloud acceptance, so Face/LPR unlock with
**zero edits to vendor code** and Remote Access stays off. Nothing to re-apply after a
Protect update — it's data, not a code patch. This is the simple, version-generic path.

It **refuses to write** unless it can (1) locate the agreement record in the DB and
(2) positively confirm the signing secret by verifying an existing acceptance token
against candidate NVR identifiers. No guessing.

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
node protect-local.mjs status                 # read-only: what's installed, DB state
node protect-local.mjs enable --dry-run        # show the SQL it would run, change nothing
node protect-local.mjs enable                  # headless: write acceptance + enable all
systemctl restart unifi-protect                # pick up the DB change
```

Enable only some features:

```
node protect-local.mjs enable  --features smart,face      # Smart Detection + Face, no LPR
node protect-local.mjs disable --features lpr             # turn LPR back off
```

Undo everything:

```
node protect-local.mjs revert                  # restore stock bundles + clear local agreement
```

## Commands

| Command | What it does |
|---|---|
| `status` | Read-only: bundle paths, patch state, DB agreement + whether the secret is confirmed. `--json` for machine output. |
| `enable [--features ...]` | Headless DB write of acceptance + flags (default). `--method patch` to code-patch instead. |
| `disable [--features ...]` | Clear the selected feature flags in the DB. |
| `patch [--ui] [--profile full\|base]` | Apply the code patch to installed bundles. `--ui` documents intent to allow in-UI toggling. |
| `repatch [--restart]` | Idempotent re-apply (for systemd); fail-safe, exits 0 unless `--restart` itself fails. |
| `install-persistence` / `remove-persistence` | systemd units: re-patch before boot and on bundle change. For the code-patch route only. |
| `revert` | Restore the most recent stock backup and clear the local agreement + flags. |
| `uninstall` | `remove-persistence`, then `revert`. |

### Global flags

`--app-dir DIR` (default `/usr/share/unifi-protect/app`) · `--backup-root DIR`
(default `/data/protect-local`) · `--node PATH` · `--psql "psql ..."` · `--db NAME` ·
`--nvr-id VALUE` · `--profile full|base` · `--dry-run` · `--yes` · `--json`

- `--psql` overrides the whole base command (connection is site-specific), e.g.
  `--psql "psql -U unifi-protect -h /run/postgresql -d unifi-protect"`.
- `--nvr-id` supplies the signing secret if there's no existing token to confirm it from.

## Profiles

- **full** (default) — Smart Detection **+** Face **+** LPR. The local acceptance stores the
  real contract version, so all gates pass unmodified. Face/LPR still need camera hardware
  that supports them.
- **base** — Smart Detection only; Face/LPR forced off (stores the `"local"` marker, which
  the stock gates keep face/LPR disabled under).

## Safety

- Nothing is written until confirmed: the DB path refuses without a located record and a
  confirmed secret; the code path refuses (leaves stock) on any anchor mismatch.
- Every patched file must pass `node --check` before it's installed.
- Stock files are backed up before any code change; `revert` restores them exactly.
- Kill-switch: `touch /data/protect-local/DISABLED` stops `repatch` from doing anything.
- `--dry-run` on `enable`/`disable`/`patch`/`revert` prints the exact SQL / edits and
  changes nothing.

## Status: ready, pending one on-device check

The code-patch path is fully built and tested offline (anchors verified against the real
stock 7.3.74 bundles; patched output passes `node --check`). The data-write path is built
with schema introspection + secret discovery, but the **exact Postgres schema** (which
table/column holds `smartDetectAgreement`, and the NVR device-id field) needs a one-time
**read-only** confirmation on the gateway (Phase 2) before the first real `enable`. Until
then, `enable --dry-run` shows precisely what it would run.

## Tests

```
node test/run.mjs
```

Offline only — no device, DB, or network. Covers HS256 compatibility (against a real
jsonwebtoken token), feature parsing, secret discovery, and the code patch applied to the
actual stock bundles (markers, idempotency, `node --check`, fail-safe on anchor miss).
