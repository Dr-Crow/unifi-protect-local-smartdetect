# Local Smart Detection on RTR-01 (Protect 7.3.74 / UI 7.3.31): plan

Status: **Phase 1 done + install/rollback built (2026-12-15)**. See *Revision 2* at the end. Phase 2 (read-only SSH) not started. No changes have been made to the gateway.

Source approach: Ryan Haines, "UniFi Smart Detection Without a ui.com Account" (Oct 27 2026), written for
UDM SE · UniFi OS 5.1.33 · Protect 7.3.70 · UI 7.3.26.
Our target: RTR-01 (Cloud Gateway Fiber, Debian 13) · Protect 7.3.74 · UI 7.3.31.

## What the blog patch does (summary)

Protect already lets an NVR hold a **local** Smart Detection agreement: the backend's periodic re-check signs
`{status:"local"}` when the cloud has no record but the NVR's `smartDetectAgreement.status` is `AGREED`.
The only thing missing is a way to *record* that acceptance without ui.com. The patch adds that:

| # | File | Change |
|---|------|--------|
| BE | `service.js` → `agreementController.postAcceptance` | New branch: when the request carries `localAgreement:true`, Remote Access is off, the type is `smartDetection`, the status is `agreed` and cid/vid match the active contract → mark the agreement `AGREED`, store a JWT `{status:"local"}` signed with the NVR device id, save, publish `agreements.check`. It never calls Ironclad. |
| FE-A | `swai-*.js` Smart Detection toggle | Drop `\|\|!s` (`s` = Remote Access on) from the "disabled" condition so the checkbox is usable with Remote Access off. |
| FE-B | `swai-*.js` API client `setAgreement` | Optional 5th arg; when true, the POST to `/ironclad/sendAcceptance` also sends `localAgreement:true`. |
| FE-C | `swai-*.js` Camera Intelligence save | Pass `localAgreement = !isRemoteAccessEnabled` on the save path's `setAgreement` call. |
| FE-D | `swai-*.js` toggle on-change | Turning Smart Detection on sets `faceRecognition`/`licensePlateRecognition` to `s` (Remote Access flag) instead of `true`, so face and plate recognition stay off. |

## What I found comparing 7.3.70 against 7.3.74

**Backend: the blog's backend edit carries over unchanged.**
- The find anchor occurs exactly once in both files.
- Every module the patch reads or relies on is **byte-identical** between 7.3.70 and 7.3.74 apart from
  its position: `agreementController` (215423), the IRONCLAD helpers (375960), the JWT helpers (564403), `STATUS` (759760),
  publish (376995), `checkSmartDetectAgreement` (the job that keeps a `"local"` agreement alive), `ironcladMiddleware`,
  `getAgreementsStatus`, `checkAgreementsStatus`, and the NVR update handler.
- Of 5,313 backend modules, 21 changed and 5 were added. The 6 changed modules that mention smart detection
  are unrelated to the gate: a smart-detect dedup sweep (a memory fix), "UniFi Cloud Storage" labels, and an
  owner-only check for UCS archives.
- The minified local variable names are the same, so the replacement can use the same names
  (`e` = request, `t` = context, `m` = type, `u` = cid, `p` = vid, `s` = ironclad helpers, `o` = STATUS, `n` = JWT, `i` = publish).

**Frontend: the bundle was renamed, but the logic around all four edits is the same.**
- Only 49% of 1 KB blocks match, but this comes from renaming module-level identifiers across the
  bundle (`t3E→t3b`, `PH→PZ`, `KY→KQ`, ...).
- Token-diffing the Smart Detection component and the Camera Intelligence form found **only** those identifier renames.
  The local names the edits depend on did not change: `s` = `!!nvr.isRemoteAccessEnabled`, `x` = the disabled flag,
  and `e`/`n` in the save hook.
- The four anchors are each found exactly once in `swai-7.3.31.js`:
  - A `x=!T&&!w||!r?.isOwner||!s,N=`
  - B `setAgreement(e,a,r,n){let i=this.buildUrl("/ironclad/sendAcceptance");…` (the whole method is identical)
  - C `await e?.api.setAgreement(n.actualContract,n.actualVersion,"agreed")`
  - D `p("nvr.smartDetection",{enable:!0,faceRecognition:!0,licensePlateRecognition:!0,precision:"auto"},{shouldDirty:!0})`
- The agreement selector `termsAccepted = status === actualVersion` is unchanged. A local agreement therefore shows
  as "not accepted" in the UI state, so every save re-sends the local acceptance. That is harmless, and the same as on 7.3.70.

**Our differences from the blog**
1. Different files and hashes: `swai-7.3.31.js` instead of `swai-7.3.26.js`; stock SHA-256s are
   `service.js 5e843ae5…c9d0` and `swai-7.3.31.js c0dcd25e…aea3`.
2. Different platform: Cloud Gateway Fiber on Debian 13, not a UDM SE on Debian 11. The Node binary path (`/usr/bin/node24`?), the unit name, and the
   install path all need confirming on the device.
3. We write our own backend replacement instead of copying the blog's text. It goes at the same anchor, with the same guards.
   (Correction made in Phase 1: cid/vid are checked against the agreement model's `actualContract`/`actualVersion`, which read Protect's static
   ironclad config. The request context has no config object.) Ours also logs rejections and returns `{status:"local"}`.
4. We check for precompressed or cached frontend copies (`swai-7.3.31.js.gz`/`.br`, any other `swai-*.js`). If nginx
   serves a precompressed copy, editing the `.js` alone would have no effect. The blog doesn't cover this.
5. We script it: one idempotent `patch.sh` that refuses to run unless the stock hashes match, so it can be re-run safely after an update.

## Plan

### Phase 1: Build and test offline on the Mac (no gateway access)
1. Write `patch.py` (Python stdlib, run with `-I`). For each edit it requires the anchor to occur exactly once, applies it,
   and asserts that the new text occurs exactly once. It writes patched copies to `build/7.3.74/`.
2. Run `node --check` on both patched files.
3. Smoke-test the backend: load `postAcceptance` with stubs for the nvr, config and helpers, and confirm that
   (a) the local branch rejects these cases: remote access on, wrong type, wrong cid/vid, status ≠ agreed;
   (b) the local branch saves AGREED plus a JWT for `"local"` and publishes `agreements.check` without calling `sendAcceptance`;
   (c) a request without `localAgreement` behaves exactly as stock.
4. Write the patched hashes to `build/SHA256SUMS`, and produce `patch.diff` (the windows around each change) for you to review.

### Phase 2: Read-only checks on RTR-01 (SSH; I'll ask before connecting)
5. Confirm the Protect version, and that both installed files match the stock hashes.
6. Confirm the Node path, the `unifi-protect` unit, the free space in `/data`, and whether precompressed or duplicate `swai` assets exist.
7. Take a Protect settings backup (UI → Protect → Settings → Backups). You do this step, or I can walk you through it.

### Phase 3: Install (I'll ask before this step; recording pauses for about 30–60 s)
8. Copy the build to `/data/protect-local-<ts>/` (`mkdir -m 700`), and keep the stock files there as `.original` copies.
9. On the device, re-check the hashes, run `node --check`, then `cp -a` both files into place, then `systemctl restart unifi-protect`, then check `is-active`.
10. Hard-refresh the browser, sign in as the local owner with Remote Access off, open Settings → Legal Permissions,
    and enable Smart Detection. Then confirm: the save succeeds, the log line appears in the `ironclad` logger,
    audio detection options appear, a G4 camera's smart detect types can be enabled, and a test person/vehicle event lands.
11. Restart Protect once more to confirm the agreement survives a restart. This exercises `checkSmartDetectAgreement`, which should
    keep `"local"` because the status is AGREED.

### Phase 4: Rollback and updates
12. `undo.sh`: stop Protect, restore the `.original` copies, start Protect. This restores code only; a saved agreement
    stays in the DB until it is declined or restored from the settings backup.
13. Updates: any Protect update replaces both files. `patch.sh` will refuse anything other than the known 7.3.74 hashes.
    For a new version, re-run Phase 1 against the new files to re-check the anchors, then re-install. Recommend turning off
    **auto-update for Protect** on RTR-01. Optional, and only if you want it: a check after updates that alerts when the patch is missing.
    Auto-repatching on boot is not planned, because it is risky.

## Risks and open questions
- This modifies Ubiquiti's installed JS. It is unsupported and may conflict with the ToS; any support case should be done after `undo.sh`.
- The agreement is legally still "you accepted the contract"; this only records it locally instead of via ui.com.
- Face recognition and license-plate recognition remain off by design (FE-D). Do you want those touched? (I recommend not.)
- Which camera(s) and firmware are on RTR-01? The blog tested a G4 Instant on 5.5.31.
- Open question: is RTR-01's Remote Access fully off? The backend branch refuses the local path if it is on.

## Revision 2 (2026-12-15): backup and rollback, face/LPR decision

**Face and license-plate recognition: kept off (your decision).** Research is in `research/face-lpr.md`. I checked the key claim against the stock code:
the NVR save handler (module 919514) computes `t = !!status` (any agreement, including `"local"`, is enough for Smart Detection) and
`r = status && "local" !== status`. It throws "Can't enable AI features without signed Ironclad agreement" if face or LPR is on without `r`.
Ubiquiti deliberately requires a real Ironclad signature for those two. So Ryan's FE-D is **required**, not just cautious: without it, the save fails.
Those features also run on cameras that support them, or on an AI Key. The Cloud Gateway Fiber does no inference itself, and the UI hides those rows without such hardware.
Offering them locally would mean patching about 5 more backend gates. That is not planned.

**Install and rollback are now scripted, with a backup gate:**
- `tools/install.sh` (runs on the console as root, from a bundle dir with the patched files):
  1. Preflight: checks the stock hashes, Node syntax, that Protect is active, that there are no precompressed `swai` copies, and that at least 1 GiB is free.
  2. Backup to `/data/protect-local/backup-<ts>-<pid>/` (mode 700), marked `INCOMPLETE` until done:
     - **code**: the stock `service.js` and `swai-7.3.31.js`, hash-verified, plus their owner and mode.
     - **settings**: at least one of these is required, or the script refuses to continue:
       a `pg_dump` of the Protect DB, Protect's newest automatic backup file, or a backup you export from the UI (`--ui-backup`).
     - a `MANIFEST.sha256` of everything; `latest` is updated to point at it.
  3. `--dry-run` stops after the backup.
  4. Atomic install (`install` + `mv`, keeping the original owner and mode), a hash check, then a restart. Protect must stay active for about 20 s.
     If it doesn't, **the stock code is restored automatically** and the journal is saved.
- `tools/rollback.sh [backup] [--settings]`: checks the manifest and the stock hashes. It stops Protect, restores the stock code, and starts it again.
  With `--settings` it asks you to type RESTORE and then runs `pg_restore` from the dump. The preferred way to restore settings is from the Protect UI, using the backup file.
- `tools/test_scripts.sh`: an offline Debian container with stubbed systemd. **16/16 pass**: it refuses without a settings backup,
  the dry run touches nothing, install works, a re-run is a no-op, rollback works, a failed start rolls back automatically,
  it refuses non-stock files, and it refuses a damaged backup.
- **Not tested yet:** the real `pg_dump`/`pg_restore` connection to the Protect DB, and the location of Protect's backup folder.
  Both are Phase 2 checks. The connection can be overridden with `PROTECT_PG="-h … -p … -U … dbname"`.
- Phase 3 also copies the backup folder to the Mac (`device-backups/`) before the install step.

**Phase 2 checklist (read-only):** Protect version and hashes · Node path · the `unifi-protect` unit · free space in `/data` ·
precompressed `swai` copies · the Protect DB (postgres socket, port, user, DB name, whether `pg_dump` is available) · Protect's backup folder and its newest file ·
camera models and `smartDetectTypes` · whether an AI Key is adopted · Remote Access state · whether the owner has an email.

## Revision 3 (2026-12-15): option 3 — enable Face + LPR locally, and survive updates

**Decision:** enable Smart Detection, Face Recognition and License Plate Recognition locally, no ui.com account,
Remote Access off. Local-only, for your own testing, with the aim of a support ticket + PR to Ubiquiti afterward.

**The key simplification.** Face/LPR are gated in ~7 places that all ask the same thing: "is the agreement
cloud-signed (status != 'local')?". The ui.com path stores a JWT of `{status:<contract version>}` signed with the
NVR device id. So instead of editing those 7 vendor gates, our local branch now signs **the same thing** — the real
contract version — making the agreement indistinguishable from a cloud-signed one. Every gate passes, with **zero edits
to Ubiquiti's gate code**. That is also what makes it update-proof: we don't depend on those 7 scattered code points
staying byte-identical across releases.

This is verified against the stock code: the daily re-check only phones home if the local JWT fails to verify (ours
verifies), and the reset side-effect only fires when status is empty or `"local"` (ours is neither). Nothing wipes it.
Face/LPR still only produce events on cameras that support them (e.g. UVC AI / AI LPR) or via an AI Key — a physical
limit we leave in place. The Cloud Gateway Fiber does no inference itself.

**Patch set (profile `full`, the default in `tools/patch.py`):**
- BE: local-agreement branch signs `{status: <vid>}`, accepts the `faceRecognition` type (mapped to smartDetection like stock). (`+904 B`)
- FE-A: checkbox usable with Remote Access off. FE-B: API client can send `localAgreement`. FE-C: main save sends it.
  FE-E: the face sub-control sends it too. (FE-D from the base profile is intentionally **not** applied.)
- Profile `base` (Smart Detection only, face/LPR off) is still available: `tools/patch.py … --profile base`.
- Hashes in `build/SHA256SUMS`; review windows in `build/patch.diff`. `node --check` OK; backend tests **12/12** full, 11/11 base.

**Update survival (`tools/repatch.py` + `tools/systemd/*`):**
- `repatch.py` re-applies the patch by **anchor**, not by version hash, so a future Protect build whose bundle still
  contains the same anchors is patched automatically. It is idempotent, finds the UI bundle by glob (handles the
  `swai-<ver>.js` rename), backs up stock first, only installs files that pass `node --check`, honours a kill-switch
  (`/data/protect-local/DISABLED`), and on any mismatch leaves the stock files alone and exits 0 (Protect still starts).
- Two systemd units: a boot `.service` ordered **before** `unifi-protect` (patch before start), and a `.path` watcher
  that re-applies and restarts Protect when an in-place update rewrites the files. Everything the re-patcher needs lives
  in `/data/protect-local/` so it survives Protect application updates.
- `tools/install.sh` deploys this layer (skip with `--no-persist`); `tools/uninstall.sh` removes it and restores stock;
  `tools/make_bundle.sh` assembles the console bundle in `dist/bundle-full/`.
- Container test `tools/test_scripts.sh`: **19/19** — install, idempotent re-patch, a simulated update (stock revert +
  renamed UI bundle) that re-patches and restarts, the fail-safe on an unknown build, the kill-switch, and uninstall.

**Honest limits (to confirm in Phase 2 / on the device):**
- **`python3` on the console.** The re-patcher is Python. UniFi OS ships node (guaranteed) but may not ship python3.
  If it's absent, the one-time patch still works but auto-survival won't install until we port `repatch.py` to Node (small). **Phase-2 check.**
- **UniFi OS *firmware* updates** (not Protect app updates) can wipe `/etc/systemd/system`. The re-patcher and backups in
  `/data` survive, but the units may need reinstalling (re-run `install.sh`, or add an `on_boot.d` installer if that package is present).
- **Legal/consent:** signing the version locally means there is no server-side record of accepting the biometric terms.
  For your own premises that's your call; worth noting before any wider or commercial use (e.g. BIPA).
- Still unverified on hardware: camera models + `smartDetectTypes`, whether an AI Key is adopted, the Protect DB
  connection for backups, and Protect's backup folder.

**For the eventual Ubiquiti PR:** the clean upstream proposal is the gate-level change — let a `"local"` agreement unlock
on-device Smart Detection/Face/LPR without ui.com — rather than reusing the version string. That keeps the local/cloud
distinction Ubiquiti designed. Our running patch takes the simpler route; the PR can propose the principled one.
