# Contributing

Thanks for your interest. This is an independent interoperability project; contributions
that improve correctness, safety, and version coverage are very welcome.

## Ground rules

- **Never commit Ubiquiti code.** Stock and patched `service.js` / `swai-*.js` bundles and
  diffs of them stay local — they're git-ignored (`reference/`, `build/`, `dist/`). Only the
  short anchor strings already embedded in the scripts ship.
- **Never commit anything from a real console.** No device ids, MAC addresses, NVR ids,
  tokens, hostnames, IPs, account emails, or database backups (`*.sql` is git-ignored).
  Keep examples generic (documentation IPs, redacted ids).
- **Read-only by default.** New analysis or discovery code must not write to a console's
  data unless the user explicitly runs a writing command; everything else reads only.
- Keep the tool dependency-free: `node/protect-local.mjs` uses Node built-ins only.

## Running the tests

```bash
node node/test/run.mjs
```

The suite is offline — no device, DB, or network. It covers HS256 compatibility with
Protect's `jsonwebtoken`, feature parsing, secret handling, and the code patch applied to
real stock bundles. The patch tests look for stock bundles under `reference/` (not shipped);
without them those specific checks are skipped/fail locally, which is expected on a clean
clone.

## Porting to another Protect version

The data-write path keys off the database shape, so it's the most portable. To confirm a
new version:

1. On your own console, read (read-only) the `nvrs` row: the `smartDetectAgreement`,
   `smartDetection`, and `agreements` columns, plus `deviceId`.
2. Check the Face/LPR gates in `service.js` still reduce to
   `status && "local" !== status && <flag>`, and that `getNvrDeviceId` still returns the
   NVR `deviceId` for a primary NVR.
3. Run `enable --dry-run`, then validate the real `UPDATE` inside a transaction you
   `ROLLBACK`, and confirm `backup-db` + `restore-db` round-trip — before any committed
   write.
4. Open an issue/PR with the version, hardware, and what matched or differed (generically —
   no device identifiers). Add the version to the "Tested on" table.

For the code-patch path, anchors are version-pinned and hash-gated; a new build needs its
own anchors and recorded stock hashes. `applyEdits` is fail-safe — it refuses on any
mismatch rather than guessing.

## Reporting findings

Research notes live in [`research/`](research/). Keep them about the stock code's behavior,
generic and free of any console-specific data.
