# User guide

A step-by-step walkthrough for enabling Smart Detection / Face / LPR locally with
`protect-local.mjs`. Read the top-level [README](../README.md) first for what the patch
does and which versions are confirmed.

> You are modifying software on a console you own. Take the backup (step 2). Face
> recognition is biometric processing — obtaining any required recording consent is your
> responsibility.

## Before you start

- A **root shell on the gateway** (the UniFi console itself), e.g. over SSH.
- The gateway's bundled Node: `node24` (`/usr/bin/node24`). The tool uses only Node
  built-ins — nothing to install.
- Protect's database connection. On the tested build it is PostgreSQL on **port 5433**,
  database `unifi-protect`, reachable as the `postgres` OS user via peer auth:

  ```bash
  PSQL="sudo -u postgres psql -p 5433 -d unifi-protect"
  ```

  If your build differs, pass whatever `psql` invocation reaches Protect's database to
  `--psql`. `status` will tell you if it found the `nvrs` row.

## Get the tool onto the gateway

Copy `node/protect-local.mjs` to the console (e.g. `scp` it to `/tmp`), then run it with
`node24`:

```bash
node24 /tmp/protect-local.mjs status --psql "$PSQL"
```

## 1. Check the current state (read-only)

```bash
node24 /tmp/protect-local.mjs status --psql "$PSQL"
```

Look for the `db agreement:` / `db features:` lines. A fresh console shows
`status=pending`, `smart=false face=false lpr=false`, and a present device-id secret.

## 2. Back up the database

```bash
node24 /tmp/protect-local.mjs backup-db --psql "$PSQL"
```

This writes a restore `.sql` under `/data/protect-local/db/` capturing the exact current
values of the three columns `enable` touches. Note the path it prints. (`enable`, `disable`
and `revert` also take this backup automatically; `backup-db` just lets you take one on
demand.)

## 3. Preview the change (still no write)

```bash
node24 /tmp/protect-local.mjs enable --dry-run --psql "$PSQL"
```

Prints the exact `UPDATE` it would run against the `nvrs` row. Nothing is written.

## 4. Enable, then restart Protect

```bash
node24 /tmp/protect-local.mjs enable --psql "$PSQL"
systemctl restart unifi-protect
```

`enable` writes a backup first, sets `smartDetectAgreement.status = "agreed"`, flips the
three `smartDetection` flags on, and stores a device-id-signed agreement JWT. The restart
makes the running Protect pick up the change. After it comes back, open Protect and confirm
Smart Detection, Face Recognition and License Plate Recognition are available and can be
configured per camera.

### Only some features

```bash
node24 /tmp/protect-local.mjs enable  --features smart,face --psql "$PSQL"   # no LPR
node24 /tmp/protect-local.mjs disable --features lpr        --psql "$PSQL"   # turn LPR back off
```

## Undo

```bash
# Clear the local agreement + flags (also backs up first), then restart:
node24 /tmp/protect-local.mjs revert --psql "$PSQL"
systemctl restart unifi-protect

# …or restore an exact earlier snapshot:
node24 /tmp/protect-local.mjs restore-db --file /data/protect-local/db/nvrs-<stamp>.sql --psql "$PSQL"
systemctl restart unifi-protect
```

You can also restore a backup by hand without the tool:

```bash
sudo -u postgres psql -p 5433 -d unifi-protect < /data/protect-local/db/nvrs-<stamp>.sql
```

## Surviving Protect updates

The **data path needs nothing** after a Protect update — the change is in the database, not
in Protect's code. If a future update were to reset the agreement, simply run `enable`
again.

The **code-patch path** (`patch`, only needed for in-UI toggling with Remote Access off) is
overwritten by updates; `install-persistence` adds systemd units that re-apply it before
boot and when the bundles change. See [`node/README.md`](../node/README.md).

## Troubleshooting

- **`could not locate the nvrs row`** — your `--psql` isn't reaching Protect's database.
  Confirm the port/db (the tested build uses `:5433` / `unifi-protect`).
- **Features still greyed in the UI after enabling** — the data path sets the feature
  *state* directly; the stock UI toggles can stay greyed while Remote Access is off because
  that's a runtime-only check no DB value can flip. The features are on regardless. If you
  want the toggles clickable, use `patch --ui` (code-patch path).
- **Nothing detected even though it's enabled** — Face/LPR also need camera hardware (or an
  AI Key) that supports those detection types.
