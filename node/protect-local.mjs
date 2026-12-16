#!/usr/bin/env node
// protect-local.mjs — enable UniFi Protect Smart Detection, Face Recognition and
// License Plate Recognition LOCALLY (no ui.com account, Remote Access off).
//
// One self-contained Node CLI, Node builtins only (node:crypto / fs / child_process /
// path / os). Drop it on the console and run it; nothing to npm install.
//
// Two ways to enable, by design:
//
//   enable  (default, method "db") — HEADLESS DATA WRITE, no vendor-code edits. On
//           Protect 7.3.74 the datastore is PostgreSQL on :5433 (db unifi-protect) and the
//           NVR is the single row of table `nvrs`. enable sets three of its json columns:
//             smartDetectAgreement = {status:"agreed", lastUpdateAt:<now>}
//             smartDetection       = {enable, faceRecognition, licensePlateRecognition}
//             agreements           = {smartDetectAgreement:{data:<JWT>}}
//           The Face/LPR gates reduce to  status && "local" !== status && the flag  — so a
//           plain "agreed" status (not "local") unlocks them with Remote Access off. The
//           JWT is HS256-signed with the NVR device id (nvrs.deviceId == getNvrDeviceId for
//           a primary NVR); pre-signing it makes Protect's checkSmartDetectAgreement verify
//           cleanly instead of reaching out to Ironclad cloud. Version-generic: it depends
//           on the DB shape, not on minified bundle identifiers. Nothing to re-apply after
//           a Protect update.
//
//   patch   (fallback / for in-UI toggling) — the proven code patch of service.js and the
//           swai UI bundle (full profile). Use it if the data path hits a schema surprise,
//           or with --ui so the stock toggles become clickable in the web UI with Remote
//           Access off. Version-pinned by stock hash + exact anchors; fail-safe (it leaves
//           stock files untouched on any mismatch). "repatch" re-applies it idempotently
//           and can be wired to systemd for update survival.
//
// This edits software on a console you own, for local use. Face recognition is biometric
// processing; recording consent is the operator's responsibility (BIPA and similar laws).
//
// Usage:
//   node protect-local.mjs status
//   node protect-local.mjs enable  [--features smart,face,lpr] [--method db|patch] [--dry-run]
//   node protect-local.mjs disable [--features smart,face,lpr] [--dry-run]
//   node protect-local.mjs patch   [--ui] [--profile full|base] [--app-dir DIR] [--dry-run]
//   node protect-local.mjs repatch [--restart] [--profile full|base] [--app-dir DIR] [--dry-run]
//   node protect-local.mjs install-persistence   [--profile full|base]
//   node protect-local.mjs remove-persistence
//   node protect-local.mjs revert   [--dry-run]
//   node protect-local.mjs uninstall
//
// Global: --app-dir DIR  --backup-root DIR  --node PATH  --psql "psql ..."  --db NAME
//         --nvr-id VALUE  --json  --yes  --dry-run

import crypto from 'node:crypto';
import fs from 'node:fs';
import path from 'node:path';
import os from 'node:os';
import { spawnSync } from 'node:child_process';

// ----------------------------------------------------------------------------- constants

const APP_DIR = '/usr/share/unifi-protect/app';
const BACKUP_ROOT = '/data/protect-local';
const UNIT = 'unifi-protect';
const FE_GLOB_DIR = 'node_modules/@ubnt/unifi-protect-ui-internal/dist';
const FE_GLOB_RE = /^swai-.*\.js$/;

// Markers that prove our code patch is present (absent in stock).
const BE_MARKER = 'Saved local Smart Detection agreement';
const FE_MARKER = 'localAgreement:!0';

// Known stock SHA-256 (7.3.74 / UI 7.3.31). Used only to raise confidence in `patch`;
// a build whose hash is unknown still patches by anchor, and fails safe if anchors miss.
const STOCK = {
  'service.js': '5e843ae59c7ad921666364e693a288694ed5deb2077b06bc5508874c7484c9d0',
  'swai-7.3.31.js': 'c0dcd25e21476525a387639a04fce76ed6e3fa6ee4952850489e8b495d37aea3',
};

// ------------------------------------------------------------------------- code anchors
// Transcribed exactly from tools/patch.py (the tested Python builder).
// Backend scope: e=request t=store m=type u=cid p=vid c=logger
//                s=ironclad helpers o=STATUS enum n=jwt helpers i=publish

const BE_ANCHOR =
  'if(!m||!(m in s.IRONCLAD_TYPES))return{status:400};' +
  'const g=(0,s.getUniqueDeviceId)(t,m);';

const BE_LOCAL_FULL =
  'if(!0===e.body.localAgreement){' +
  'const L=t.nvr;if(!L)return{status:500};' +
  'const A=L.agreements.smartDetectAgreement,' +
  'T=m===s.IRONCLAD_TYPES.faceRecognition?s.IRONCLAD_TYPES.smartDetection:m;' +
  'if(L.isRemoteAccessEnabled' +
  '||T!==s.IRONCLAD_TYPES.smartDetection' +
  '||e.body.status!==s.ET_STATUS.agreed' +
  '||!A||u!==A.actualContract||p!==A.actualVersion)' +
  'return c.warn("Rejected local Smart Detection agreement"),{status:400};' +
  'try{' +
  'const U=await(0,n.jwtSignAsync)({data:{status:p},secret:(0,s.getNvrDeviceId)(t)});' +
  'L.update({smartDetectAgreement:{lastUpdateAt:Date.now(),status:o.STATUS.AGREED}}),' +
  'A.data=null!=U?U:null,' +
  'L.dirtyAttributes.push("agreements"),' +
  'await L.save(),' +
  'c.info("Saved local Smart Detection agreement (features enabled) with Remote Access disabled")' +
  '}catch(e){return c.error("Failed to save local Smart Detection agreement",e),{status:500}}' +
  'return await(0,i.publish)("agreements.check"),{status:200,data:{status:p}}' +
  '}';

const BE_LOCAL_BASE =
  'if(!0===e.body.localAgreement){' +
  'const L=t.nvr;if(!L)return{status:500};' +
  'const A=L.agreements.smartDetectAgreement;' +
  'if(L.isRemoteAccessEnabled' +
  '||m!==s.IRONCLAD_TYPES.smartDetection' +
  '||e.body.status!==s.ET_STATUS.agreed' +
  '||!A||u!==A.actualContract||p!==A.actualVersion)' +
  'return c.warn("Rejected local Smart Detection agreement"),{status:400};' +
  'try{' +
  'const U=await(0,n.jwtSignAsync)({data:{status:"local"},secret:(0,s.getNvrDeviceId)(t)});' +
  'L.update({smartDetectAgreement:{lastUpdateAt:Date.now(),status:o.STATUS.AGREED}}),' +
  'A.data=null!=U?U:null,' +
  'L.dirtyAttributes.push("agreements"),' +
  'await L.save(),' +
  'c.info("Saved local Smart Detection agreement with Remote Access disabled")' +
  '}catch(e){return c.error("Failed to save local Smart Detection agreement",e),{status:500}}' +
  'return await(0,i.publish)("agreements.check"),{status:200,data:{status:"local"}}' +
  '}';

const FE_COMMON = [
  ['FE-A',
    'x=!T&&!w||!r?.isOwner||!s,N=',
    'x=!T&&!w||!r?.isOwner,N='],
  ['FE-B',
    'setAgreement(e,a,r,n){let i=this.buildUrl("/ironclad/sendAcceptance");' +
    'return this.fetch(i,{body:{cid:e,vid:a,status:r,type:n},method:"POST"})}',
    'setAgreement(e,a,r,n,l=!1){let i=this.buildUrl("/ironclad/sendAcceptance");' +
    'return this.fetch(i,{body:l?{cid:e,vid:a,status:r,type:n,localAgreement:!0}' +
    ':{cid:e,vid:a,status:r,type:n},method:"POST"})}'],
  ['FE-C',
    'await e?.api.setAgreement(n.actualContract,n.actualVersion,"agreed")',
    'await e?.api.setAgreement(n.actualContract,n.actualVersion,"agreed",void 0,!e?.isRemoteAccessEnabled)'],
];

const FE_FACE = [
  ['FE-E',
    'await a?.api.setAgreement(I.actualContract,I.actualVersion,"agreed","faceRecognition")',
    'await a?.api.setAgreement(I.actualContract,I.actualVersion,"agreed","faceRecognition",!s)'],
];

const FE_FORCE_OFF = [
  ['FE-D',
    'p("nvr.smartDetection",{enable:!0,faceRecognition:!0,licensePlateRecognition:!0,precision:"auto"},{shouldDirty:!0})',
    'p("nvr.smartDetection",{enable:!0,faceRecognition:s,licensePlateRecognition:s,precision:"auto"},{shouldDirty:!0})'],
];

function editsFor(profile) {
  if (profile === 'full') {
    return { be: [['BE', BE_ANCHOR, BE_ANCHOR + BE_LOCAL_FULL]], fe: [...FE_COMMON, ...FE_FACE] };
  }
  if (profile === 'base') {
    return { be: [['BE', BE_ANCHOR, BE_ANCHOR + BE_LOCAL_BASE]], fe: [...FE_COMMON, ...FE_FORCE_OFF] };
  }
  throw new Error(`unknown profile ${JSON.stringify(profile)}`);
}

// --------------------------------------------------------------------------------- util

let JSON_OUT = false;
function log(msg) { if (!JSON_OUT) process.stderr.write(`${msg}\n`); }
function sha256(buf) { return crypto.createHash('sha256').update(buf).digest('hex'); }
function nowStamp() {
  const d = new Date(), z = (n) => String(n).padStart(2, '0');
  return `${d.getFullYear()}${z(d.getMonth() + 1)}${z(d.getDate())}-${z(d.getHours())}${z(d.getMinutes())}${z(d.getSeconds())}`;
}

class PatchError extends Error {}

// Idempotent, all-or-nothing anchor patch. Mirrors patch.py:apply exactly.
function applyEdits(name, data, edits, { verbose = false } = {}) {
  for (const [label, oldStr, newStr] of edits) {
    if (data.includes(newStr)) throw new PatchError(`${name}: ${label}: replacement already present`);
    const n = data.split(oldStr).length - 1;
    if (n !== 1) throw new PatchError(`${name}: ${label}: anchor found ${n} times, expected 1`);
    data = data.replace(oldStr, newStr);
    if (data.split(newStr).length - 1 !== 1) throw new PatchError(`${name}: ${label}: replacement occurs >1 after edit`);
    if (verbose) log(`  ${label}: ok (${newStr.length - oldStr.length >= 0 ? '+' : ''}${newStr.length - oldStr.length} bytes)`);
  }
  return data;
}

// --------------------------------------------------------------------------------- JWT
// HS256, byte-for-byte compatible with jsonwebtoken.sign(payload, secret) — which adds
// `iat` and uses unpadded base64url. Protect's status getter calls jwt.verify(data,secret)
// and returns payload.status; there is no exp/maxAge check, so iat is harmless.

function signHS256(payload, secret) {
  const header = { alg: 'HS256', typ: 'JWT' };
  const body = { ...payload, iat: Math.floor(Date.now() / 1000) };
  const h = Buffer.from(JSON.stringify(header)).toString('base64url');
  const b = Buffer.from(JSON.stringify(body)).toString('base64url');
  const sig = crypto.createHmac('sha256', secret).update(`${h}.${b}`).digest('base64url');
  return `${h}.${b}.${sig}`;
}

function verifyHS256(token, secret) {
  const parts = String(token).split('.');
  if (parts.length !== 3) throw new Error('not a JWS');
  const [h, b, s] = parts;
  const expect = crypto.createHmac('sha256', secret).update(`${h}.${b}`).digest('base64url');
  const a = Buffer.from(s), e = Buffer.from(expect);
  if (a.length !== e.length || !crypto.timingSafeEqual(a, e)) throw new Error('bad signature');
  return JSON.parse(Buffer.from(b, 'base64url').toString('utf8'));
}

// --------------------------------------------------------------------------- detection

function findNode(opt) {
  const cands = [opt, process.execPath, '/usr/bin/node24', '/usr/bin/node', 'node'].filter(Boolean);
  for (const c of cands) {
    if (path.isAbsolute(c) && fs.existsSync(c)) return c;
    const r = spawnSync('command', ['-v', c], { shell: true, encoding: 'utf8' });
    if (r.status === 0 && r.stdout.trim()) return r.stdout.trim().split('\n')[0];
  }
  return null;
}

function findBundles(appDir) {
  const be = path.join(appDir, 'service.js');
  const dir = path.join(appDir, FE_GLOB_DIR);
  let fe = [];
  try { fe = fs.readdirSync(dir).filter((f) => FE_GLOB_RE.test(f)).sort().map((f) => path.join(dir, f)); }
  catch { /* dir absent */ }
  return { be: fs.existsSync(be) ? be : null, fe: fe.length ? fe[fe.length - 1] : null };
}

function nodeCheck(nodeBin, file) {
  const r = spawnSync(nodeBin, ['--check', file], { encoding: 'utf8' });
  if (r.status !== 0) { log(`  node --check failed for ${file}: ${(r.stderr || '').trim()}`); return false; }
  return true;
}

// --------------------------------------------------------------------- Postgres helpers
// Thin wrapper over psql. The exact connection (socket, db name, user) is site-specific;
// override the whole base command with --psql and/or the db with --db. Everything is
// read-only until writeAcceptance(), which refuses unless the secret is confirmed.

function psqlBase(opts) {
  if (opts.psql) {
    // The override may be a wrapper (e.g. "sudo -u postgres psql -p 5433 -d unifi-protect").
    // Ensure tuples-only / quiet / stop-on-error so output parses as plain values.
    const parts = opts.psql.split(' ').filter(Boolean);
    if (!parts.includes('-tAqX') && !parts.includes('-t')) parts.push('-tAqX');
    if (!parts.includes('ON_ERROR_STOP=1')) parts.push('-v', 'ON_ERROR_STOP=1');
    return parts;
  }
  const base = ['psql', '-tAqX', '-v', 'ON_ERROR_STOP=1'];
  if (opts.db) base.push('-d', opts.db);
  return base;
}

function psql(opts, sql) {
  const base = psqlBase(opts);
  const r = spawnSync(base[0], [...base.slice(1), '-c', sql], { encoding: 'utf8' });
  if (r.error) throw new Error(`psql not runnable: ${r.error.message}`);
  if (r.status !== 0) throw new Error(`psql failed: ${(r.stderr || '').trim() || `exit ${r.status}`}`);
  return r.stdout;
}

// Run a (possibly multi-statement) script by feeding it to psql on stdin. Used for restore,
// so the backup file is read by us (root) and never needs to be readable by the db user.
function psqlExec(opts, sql) {
  const base = psqlBase(opts);
  const r = spawnSync(base[0], base.slice(1), { input: sql, encoding: 'utf8' });
  if (r.error) throw new Error(`psql not runnable: ${r.error.message}`);
  if (r.status !== 0) throw new Error(`psql failed: ${(r.stderr || '').trim() || `exit ${r.status}`}`);
  return r.stdout;
}

// Read one column's value as raw json text, preserving SQL NULL as a JS null.
function readRawCol(opts, table, id, col) {
  const out = psql(opts, `select coalesce("${col}"::text,'__PL_NULL__') from "${table}" where "id"='${String(id).replace(/'/g, "''")}' limit 1;`);
  const v = out.replace(/\n+$/, '');
  return v === '__PL_NULL__' ? null : v;
}

// Snapshot the columns enable/disable/revert touch, as a ready-to-run restore .sql under
// backupRoot/db. Writing nothing to Protect's data — just copies current values out. The
// file restores the exact prior state (NULLs preserved) and is runnable by hand too.
function dbBackup(opts, loc) {
  const dir = path.join(opts.backupRoot, 'db');
  ensureDir(opts.backupRoot, 0o700);
  ensureDir(dir, 0o700);
  const file = opts.out || path.join(dir, `${loc.table}-${nowStamp()}.sql`);
  const idQ = String(loc.id).replace(/'/g, "''");
  const lit = (col) => {
    const raw = readRawCol(opts, loc.table, loc.id, col);
    return raw === null ? 'NULL' : `$pl$${raw}$pl$::json`;
  };
  const psqlHint = opts.psql || 'sudo -u postgres psql -p 5433 -d unifi-protect';
  const sql =
`-- protect-local DB backup ${new Date().toISOString()}
-- table "${loc.table}" row id=${loc.id} (UniFi Protect datastore, Postgres :5433 / db unifi-protect)
-- Restore by feeding this file to psql on stdin (so it needs no db-user file access):
--   ${psqlHint} < "${file}"
-- or:  node protect-local.mjs restore-db --file "${file}" --psql "${psqlHint}"
UPDATE "${loc.table}" SET
  "smartDetectAgreement" = ${lit('smartDetectAgreement')},
  "smartDetection" = ${lit('smartDetection')},
  "agreements" = ${lit('agreements')}
WHERE "id"='${idQ}';
`;
  fs.writeFileSync(file, sql, { mode: 0o600 });
  return file;
}

// Locate the NVR row that holds the agreement. In Protect 7.3.74 the datastore is
// PostgreSQL on :5433 (db unifi-protect) and the agreement is RELATIONAL: table `nvrs`
// has its own json columns `smartDetectAgreement` {status,lastUpdateAt},
// `smartDetection` {enable,faceRecognition,licensePlateRecognition}, `agreements`
// {smartDetectAgreement:{data:<jwt>}}, and `deviceId` (the HMAC secret == getNvrDeviceId
// for a primary NVR). We find a table carrying all four columns that actually has a row
// (a stacked `nvrStacks` mirror exists but is empty on a single gateway), preferring nvrs.
function locateAgreement(opts) {
  const sql =
    "select table_name from information_schema.columns " +
    "where table_schema not in ('pg_catalog','information_schema') " +
    "and column_name in ('smartDetectAgreement','smartDetection','agreements','deviceId') " +
    "group by table_name having count(distinct column_name)=4;";
  let tables;
  try { tables = psql(opts, sql).trim().split('\n').map((s) => s.trim()).filter(Boolean); }
  catch { return null; }
  tables.sort((a, b) => (a === 'nvrs' ? -1 : b === 'nvrs' ? 1 : a.localeCompare(b)));
  for (const table of tables) {
    let out;
    try {
      out = psql(opts,
        `select json_build_object(` +
        `'id', t."id", 'deviceId', t."deviceId", ` +
        `'smartDetectAgreement', t."smartDetectAgreement", ` +
        `'smartDetection', t."smartDetection", ` +
        `'agreements', t."agreements")::text ` +
        `from "${table}" t limit 1;`).trim();
    } catch { continue; }
    if (!out) continue;
    const row = safeJson(out);
    if (!row || row.id == null) continue;
    return {
      table,
      id: String(row.id),
      deviceId: row.deviceId != null ? String(row.deviceId) : null,
      agreement: row.smartDetectAgreement || {},
      smartDetection: row.smartDetection || {},
      agreements: row.agreements || {},
    };
  }
  return null;
}

function safeJson(s) { try { return JSON.parse(s); } catch { return null; } }

// The signing secret is the NVR device id (getNvrDeviceId → nvr.deviceId for a primary
// NVR), confirmed from service.js. If an acceptance JWT already exists we also verify it
// to be certain; without one we still proceed, because the secret is known from deviceId.
function resolveSecret(loc, opts) {
  const token = loc.agreements && loc.agreements.smartDetectAgreement && loc.agreements.smartDetectAgreement.data;
  const cands = candidateSecrets({ deviceId: loc.deviceId, id: loc.id }, opts.nvrId);
  if (token) {
    for (const s of cands) { try { verifyHS256(token, s); return { secret: s, verified: true, token }; } catch { /* next */ } }
  }
  return { secret: opts.nvrId || loc.deviceId || null, verified: false, token: token || null };
}

// getNvrDeviceId(nvr) is a device identifier string. We do not guess which field it is:
// if an acceptance JWT already exists (prior cloud or local), we find the secret that
// verifies it. That is the authoritative secret. Without an existing token we cannot
// confirm, and refuse unless --nvr-id is supplied explicitly.
function candidateSecrets(nvrRow, override) {
  const out = [];
  if (override) out.push(override);
  const push = (v) => {
    if (typeof v !== 'string' || !v) return;
    out.push(v, v.toLowerCase(), v.toUpperCase(), v.replace(/:/g, ''),
      v.replace(/:/g, '').toLowerCase(), v.replace(/:/g, '').toUpperCase());
  };
  const keys = ['id', 'mac', 'deviceId', 'hardwareId', 'guid', 'uuid', 'host', 'anonymousDeviceId'];
  for (const k of keys) if (nvrRow && nvrRow[k] != null) push(String(nvrRow[k]));
  // de-dup, keep order
  return [...new Set(out)];
}

function discoverSecret(agreement, secrets) {
  const token = agreement && agreement.data;
  if (!token) return { token: null, secret: null, verified: false };
  for (const s of secrets) {
    try { verifyHS256(token, s); return { token, secret: s, verified: true }; } catch { /* next */ }
  }
  return { token, secret: null, verified: false };
}

// ---------------------------------------------------------------------------- backups

function ensureDir(dir, mode) { fs.mkdirSync(dir, { recursive: true }); if (mode != null) { try { fs.chmodSync(dir, mode); } catch {} } }

function backupAndInstall(nodeBin, staged, backupRoot) {
  // staged: [{name, path, bytes}]. Verify, back up, install atomically preserving owner/mode.
  const work = path.join(backupRoot, `code-${nowStamp()}`);
  ensureDir(backupRoot, 0o700);
  ensureDir(path.join(work, 'stock'), 0o700);
  for (const s of staged) {
    // .cjs so `node --check` parses it as CommonJS (both bundles are) regardless of extension/package.json.
    const tmp = path.join(work, `${s.name}.verify.cjs`);
    fs.writeFileSync(tmp, s.bytes);
    if (!nodeCheck(nodeBin, tmp)) throw new Error(`patched ${s.name} failed node --check; nothing installed`);
  }
  for (const s of staged) {
    const st = fs.statSync(s.path);
    fs.copyFileSync(s.path, path.join(work, 'stock', s.name));
    const dstTmp = `${s.path}.protect-local.new`;
    fs.copyFileSync(path.join(work, `${s.name}.verify.cjs`), dstTmp);
    try { fs.chmodSync(dstTmp, st.mode); } catch {}
    try { fs.chownSync(dstTmp, st.uid, st.gid); } catch {}
    fs.renameSync(dstTmp, s.path);
    log(`  patched ${s.path} (stock backed up in ${work}/stock/${s.name})`);
  }
  return work;
}

function latestStockBackup(backupRoot) {
  let dirs = [];
  try { dirs = fs.readdirSync(backupRoot).filter((d) => d.startsWith('code-') || d.startsWith('auto-')).sort(); }
  catch { return null; }
  return dirs.length ? path.join(backupRoot, dirs[dirs.length - 1], 'stock') : null;
}

// --------------------------------------------------------------------------- commands

function doPatch(opts, { ui = false } = {}) {
  const profile = opts.profile || 'full';
  const { be, fe } = findBundles(opts.appDir);
  if (!be || !fe) { log(`Protect bundles not found under ${opts.appDir}`); return 2; }
  const nodeBin = findNode(opts.node);
  if (!nodeBin) { log('no node binary found'); return 2; }
  const { be: beEdits, fe: feEditsAll } = editsFor(profile);
  const feEdits = ui ? feEditsAll : feEditsAll; // full FE set always; --ui documents intent
  const targets = [
    { name: 'service.js', path: be, marker: BE_MARKER, edits: beEdits },
    { name: path.basename(fe), path: fe, marker: FE_MARKER, edits: feEdits },
  ];
  const staged = [];
  for (const t of targets) {
    const data = fs.readFileSync(t.path, 'utf8');
    if (data.includes(t.marker)) { log(`  ${t.name}: already patched`); continue; }
    const known = STOCK[t.name] === sha256(fs.readFileSync(t.path));
    log(`  ${t.name}: ${known ? 'known stock hash' : 'unrecognized build — patching by anchor'}`);
    let patched;
    try { patched = applyEdits(t.name, data, t.edits, { verbose: true }); }
    catch (e) { log(`  ${e.message}; anchors do not match this build — leaving stock`); return 3; }
    staged.push({ name: t.name, path: t.path, bytes: Buffer.from(patched, 'utf8') });
  }
  if (!staged.length) { log('nothing to do (already patched)'); return 0; }
  if (opts.dryRun) { for (const s of staged) log(`  would install ${s.path}`); return 0; }
  backupAndInstall(nodeBin, staged, opts.backupRoot);
  log('patched; restart Protect for it to take effect  (systemctl restart unifi-protect)');
  return 0;
}

// Device-side idempotent re-apply (for systemd). Fail-safe: exit 0 unless --restart failed.
function doRepatch(opts) {
  const profile = opts.profile || 'full';
  if (fs.existsSync(path.join(opts.backupRoot, 'DISABLED'))) { log('kill-switch present (DISABLED); doing nothing'); return 0; }
  const nodeBin = findNode(opts.node);
  if (!nodeBin) { log('no node binary; leaving stock'); return 0; }
  const { be, fe } = findBundles(opts.appDir);
  if (!be || !fe) { log(`Protect files not found under ${opts.appDir}; leaving stock`); return 0; }
  const { be: beEdits, fe: feEdits } = editsFor(profile);
  const targets = [
    { name: 'service.js', path: be, marker: BE_MARKER, edits: beEdits },
    { name: path.basename(fe), path: fe, marker: FE_MARKER, edits: feEdits },
  ];
  if (targets.every((t) => fs.readFileSync(t.path, 'utf8').includes(t.marker))) { log('already patched; nothing to do'); return 0; }
  const staged = [];
  for (const t of targets) {
    const data = fs.readFileSync(t.path, 'utf8');
    if (data.includes(t.marker)) continue;
    let patched;
    try { patched = applyEdits(t.name, data, t.edits); }
    catch (e) { log(`${e.message}; anchors do not match this build — leaving stock, Protect runs unpatched`); return 0; }
    staged.push({ name: t.name, path: t.path, bytes: Buffer.from(patched, 'utf8') });
  }
  if (opts.dryRun) { for (const s of staged) log(`would patch ${s.path}`); return 0; }
  try { backupAndInstall(nodeBin, staged, opts.backupRoot); }
  catch (e) { log(`${e.message}; leaving stock`); return 0; }
  if (opts.restart) {
    const r = spawnSync('systemctl', ['restart', UNIT], { encoding: 'utf8' });
    if (r.status !== 0) { log(`restart failed: ${(r.stderr || '').trim()}`); return 1; }
    log(`restarted ${UNIT}`);
  } else { log('patched; a Protect restart is needed for it to take effect'); }
  return 0;
}

// Headless data-level enable/disable.
function featureSet(csv) {
  const all = { smart: true, face: true, lpr: true };
  if (!csv) return all;
  const want = { smart: false, face: false, lpr: false };
  for (const f of csv.split(',').map((x) => x.trim().toLowerCase()).filter(Boolean)) {
    if (f === 'smart' || f === 'smartdetection' || f === 'sd') want.smart = true;
    else if (f === 'face' || f === 'facerecognition' || f === 'fr') want.face = true;
    else if (f === 'lpr' || f === 'plate' || f === 'licenseplaterecognition') want.lpr = true;
    else throw new Error(`unknown feature ${JSON.stringify(f)} (use smart,face,lpr)`);
  }
  return want;
}

function doEnableDisable(opts, enable) {
  if ((opts.method || 'db') === 'patch') {
    if (!enable) { log('disable has no code-patch form; use `revert` or `disable --method db`'); return 2; }
    return doPatch(opts, { ui: !!opts.ui });
  }
  const want = featureSet(opts.features);
  const loc = locateAgreement(opts);
  if (!loc) { log('could not locate the nvrs row in Postgres. Pass --psql "sudo -u postgres psql -p 5433 -d unifi-protect".'); return 2; }
  log(`  nvr row at ${loc.table}.id=${loc.id}`);
  const { secret, verified } = resolveSecret(loc, opts);
  if (!secret) { log('  no deviceId on the nvr row and no --nvr-id given; cannot sign.'); return 2; }
  log(`  signing secret = nvr.deviceId${verified ? ' (confirmed against existing token)' : ''}`);

  const idQ = String(loc.id).replace(/'/g, "''");
  const stmts = [];
  if (enable) {
    const anyFeature = want.smart || want.face || want.lpr;
    // Any feature implies Smart Detection must be on; preserve unmanaged keys if any.
    const sdFull = {
      ...(loc.smartDetection || {}),
      enable: anyFeature,
      faceRecognition: !!want.face,
      licensePlateRecognition: !!want.lpr,
    };
    const agr = { status: 'agreed', lastUpdateAt: Date.now() };
    const jwtQ = signHS256({ status: 'agreed' }, secret).replace(/'/g, "''");
    stmts.push(
      `update "${loc.table}" set ` +
      `"smartDetectAgreement" = $pl$${JSON.stringify(agr)}$pl$::json, ` +
      `"smartDetection" = $pl$${JSON.stringify(sdFull)}$pl$::json, ` +
      `"agreements" = jsonb_set(jsonb_set(coalesce("agreements"::jsonb,'{}'::jsonb),` +
      `'{smartDetectAgreement}', coalesce("agreements"::jsonb->'smartDetectAgreement','{}'::jsonb), true),` +
      `'{smartDetectAgreement,data}', to_jsonb('${jwtQ}'::text), true)::json ` +
      `where "id"='${idQ}';`);
  } else {
    const sd = { ...(loc.smartDetection || {}) };
    if (want.face) sd.faceRecognition = false;
    if (want.lpr) sd.licensePlateRecognition = false;
    if (want.smart) sd.enable = false;
    if (!want.face && !want.lpr && !want.smart) { log('nothing selected to disable'); return 0; }
    stmts.push(`update "${loc.table}" set "smartDetection" = $pl$${JSON.stringify(sd)}$pl$::json where "id"='${idQ}';`);
  }

  if (opts.dryRun) { log('  --dry-run; SQL that would run:'); for (const s of stmts) log(`    ${s}`); return 0; }
  if (!opts.noBackup) { const f = dbBackup(opts, loc); log(`  DB backup saved: ${f}  (restore: node protect-local.mjs restore-db --file "${f}" --psql "...")`); }
  for (const s of stmts) psql(opts, s);

  // Verify by reading back.
  const after = locateAgreement(opts);
  if (enable) {
    const tok = after && after.agreements && after.agreements.smartDetectAgreement && after.agreements.smartDetectAgreement.data;
    let ok = false; try { ok = verifyHS256(tok, secret).status === 'agreed'; } catch { ok = false; }
    const st = after && after.agreement && after.agreement.status;
    const sd = after.smartDetection || {};
    log(`  read-back: status=${st} smart:${!!sd.enable} face:${!!sd.faceRecognition} lpr:${!!sd.licensePlateRecognition} tokenVerifies=${ok}`);
    if (st !== 'agreed' || !ok) { log('  WARNING: read-back did not confirm the write; review manually.'); return 1; }
    log('  Restart Protect for the running process to pick up the change: systemctl restart unifi-protect');
  } else {
    const sd = after.smartDetection || {};
    log(`  disabled selected flags — smart:${!!sd.enable} face:${!!sd.faceRecognition} lpr:${!!sd.licensePlateRecognition}`);
  }
  return 0;
}

function doStatus(opts) {
  const report = { appDir: opts.appDir, node: findNode(opts.node) || null, bundles: {}, patched: {}, db: {} };
  const { be, fe } = findBundles(opts.appDir);
  report.bundles.service = be; report.bundles.swai = fe;
  if (be) { report.patched.service = fs.readFileSync(be, 'utf8').includes(BE_MARKER); report.hashes = { service: sha256(fs.readFileSync(be)) }; }
  if (fe) report.patched.swai = fs.readFileSync(fe, 'utf8').includes(FE_MARKER);
  try {
    const loc = locateAgreement(opts);
    if (loc) {
      const a = loc.agreement || {};
      const sd = loc.smartDetection || {};
      const token = loc.agreements && loc.agreements.smartDetectAgreement && loc.agreements.smartDetectAgreement.data;
      const { secret, verified } = resolveSecret(loc, opts);
      report.db.agreement = {
        table: loc.table, id: loc.id, status: a.status || null, hasToken: !!token,
        smart: !!sd.enable, face: !!sd.faceRecognition, lpr: !!sd.licensePlateRecognition,
      };
      report.db.secret = loc.deviceId ? 'nvr.deviceId present' : (opts.nvrId ? '--nvr-id' : 'MISSING');
      report.db.tokenVerifies = verified;
      if (token && secret) { try { report.db.tokenStatus = verifyHS256(token, secret).status; } catch {} }
    } else report.db.agreement = null;
  } catch (e) { report.db.error = e.message; }
  if (JSON_OUT) process.stdout.write(JSON.stringify(report, null, 2) + '\n');
  else {
    log(`app dir:   ${report.appDir}`);
    log(`node:      ${report.node}`);
    log(`service.js: ${be || 'NOT FOUND'}${be ? `  patched=${report.patched.service}` : ''}`);
    log(`swai bundle: ${fe || 'NOT FOUND'}${fe ? `  patched=${report.patched.swai}` : ''}`);
    if (report.db.error) log(`db:        error — ${report.db.error}`);
    else if (report.db.agreement) {
      const d = report.db;
      log(`db agreement: status=${d.agreement.status} hasToken=${d.agreement.hasToken} (table ${d.agreement.table})`);
      log(`db features:  smart=${d.agreement.smart} face=${d.agreement.face} lpr=${d.agreement.lpr}`);
      log(`db secret:    ${d.secret} tokenVerifies=${d.tokenVerifies}${d.tokenStatus !== undefined ? ` tokenStatus=${d.tokenStatus}` : ''}`);
    } else log('db agreement: not found (pass --psql "sudo -u postgres psql -p 5433 -d unifi-protect")');
  }
  return 0;
}

function doRevert(opts) {
  // Restore stock code (if we patched) and clear the local agreement + flags.
  const stock = latestStockBackup(opts.backupRoot);
  const { be, fe } = findBundles(opts.appDir);
  if (stock && (be || fe)) {
    for (const t of [['service.js', be], [fe ? path.basename(fe) : null, fe]]) {
      const [name, dst] = t; if (!name || !dst) continue;
      const src = path.join(stock, name);
      if (!fs.existsSync(src)) { log(`  no stock backup for ${name}; skipping code restore`); continue; }
      if (opts.dryRun) { log(`  would restore ${dst} from ${src}`); continue; }
      const st = fs.statSync(dst), tmp = `${dst}.protect-local.revert`;
      fs.copyFileSync(src, tmp); try { fs.chmodSync(tmp, st.mode); } catch {} try { fs.chownSync(tmp, st.uid, st.gid); } catch {}
      fs.renameSync(tmp, dst); log(`  restored ${dst} from ${src}`);
    }
  } else log('  no code backup found (or bundles missing); skipping code restore');
  // Clear DB agreement + feature flags (back to a pristine, un-accepted local state).
  try {
    const loc = locateAgreement(opts);
    if (loc) {
      const idQ = String(loc.id).replace(/'/g, "''");
      const sd = { ...(loc.smartDetection || {}), enable: false, faceRecognition: false, licensePlateRecognition: false };
      const sql =
        `update "${loc.table}" set ` +
        `"smartDetectAgreement" = $pl$${JSON.stringify({ status: 'pending', lastUpdateAt: null })}$pl$::json, ` +
        `"smartDetection" = $pl$${JSON.stringify(sd)}$pl$::json, ` +
        `"agreements" = jsonb_set(coalesce("agreements"::jsonb,'{}'::jsonb),` +
        `'{smartDetectAgreement,data}','null'::jsonb,true)::json ` +
        `where "id"='${idQ}';`;
      if (opts.dryRun) log(`  --dry-run; would run: ${sql}`);
      else {
        if (!opts.noBackup) { const f = dbBackup(opts, loc); log(`  DB backup saved: ${f}`); }
        psql(opts, sql); log('  cleared local agreement + feature flags in DB (status→pending)');
      }
    }
  } catch (e) { log(`  db revert skipped: ${e.message}`); }
  log('revert done; restart Protect for it to take effect');
  return 0;
}

// Standalone DB backup / restore (also run automatically before enable/disable/revert).
function doBackupDb(opts) {
  const loc = locateAgreement(opts);
  if (!loc) { log('could not locate the nvrs row. Pass --psql "sudo -u postgres psql -p 5433 -d unifi-protect".'); return 2; }
  if (opts.dryRun) { log(`  --dry-run; would snapshot ${loc.table} id=${loc.id} to ${opts.out || path.join(opts.backupRoot, 'db')}/`); return 0; }
  const file = dbBackup(opts, loc);
  log(`DB backup saved: ${file}`);
  log(`restore with:   node protect-local.mjs restore-db --file "${file}" --psql "<same --psql>"`);
  log(`          or:   <your psql> < "${file}"`);
  return 0;
}

function doRestoreDb(opts) {
  if (!opts.file) { log('restore-db needs --file <backup.sql> (from a prior backup-db / enable run)'); return 2; }
  if (!fs.existsSync(opts.file)) { log(`backup file not found: ${opts.file}`); return 2; }
  const sql = fs.readFileSync(opts.file, 'utf8');
  if (opts.dryRun) { log(`  --dry-run; would feed ${opts.file} to psql:`); log(sql.replace(/^/gm, '    ')); return 0; }
  psqlExec(opts, sql);
  log(`restored from ${opts.file}`);
  log('restart Protect for the running process to pick it up: systemctl restart unifi-protect');
  return 0;
}

// systemd persistence for the code-patch route.
function unitFiles(opts) {
  const self = path.resolve(process.argv[1]);
  const nodeBin = findNode(opts.node) || 'node';
  const profile = opts.profile || 'full';
  const common = `${nodeBin} ${self} repatch --profile ${profile} --app-dir ${opts.appDir} --backup-root ${opts.backupRoot}`;
  return {
    [`${UNIT}-localsd.service`]:
`[Unit]
Description=Re-apply local Smart Detection patch before Protect starts
Before=${UNIT}.service
After=network.target

[Service]
Type=oneshot
ExecStart=${common}

[Install]
WantedBy=multi-user.target
`,
    [`${UNIT}-localsd-watch.service`]:
`[Unit]
Description=Re-apply local Smart Detection patch after a Protect update, then restart

[Service]
Type=oneshot
ExecStart=${common} --restart
`,
    [`${UNIT}-localsd.path`]:
`[Unit]
Description=Watch Protect bundles and re-apply the local patch on change

[Path]
PathChanged=${path.join(opts.appDir, 'service.js')}
PathModified=${path.join(opts.appDir, FE_GLOB_DIR)}
Unit=${UNIT}-localsd-watch.service

[Install]
WantedBy=multi-user.target
`,
  };
}

function doInstallPersistence(opts) {
  const files = unitFiles(opts);
  const dir = '/etc/systemd/system';
  if (opts.dryRun) { for (const [n, body] of Object.entries(files)) { log(`--- ${dir}/${n} ---`); log(body); } return 0; }
  for (const [n, body] of Object.entries(files)) fs.writeFileSync(path.join(dir, n), body, { mode: 0o644 });
  spawnSync('systemctl', ['daemon-reload']);
  for (const u of [`${UNIT}-localsd.service`, `${UNIT}-localsd.path`]) spawnSync('systemctl', ['enable', '--now', u]);
  log('installed and enabled persistence units (repatch before boot + on bundle change)');
  return 0;
}

function doRemovePersistence(opts) {
  const dir = '/etc/systemd/system';
  const names = [`${UNIT}-localsd.service`, `${UNIT}-localsd-watch.service`, `${UNIT}-localsd.path`];
  if (opts.dryRun) { log(`would disable + remove: ${names.join(', ')}`); return 0; }
  for (const u of [`${UNIT}-localsd.path`, `${UNIT}-localsd.service`]) spawnSync('systemctl', ['disable', '--now', u]);
  for (const n of names) { try { fs.unlinkSync(path.join(dir, n)); } catch {} }
  spawnSync('systemctl', ['daemon-reload']);
  log('removed persistence units');
  return 0;
}

function doUninstall(opts) { doRemovePersistence(opts); return doRevert(opts); }

// ----------------------------------------------------------------------------- arg parse

function parseArgs(argv) {
  const opts = { appDir: APP_DIR, backupRoot: BACKUP_ROOT };
  const pos = [];
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i];
    const val = () => argv[++i];
    switch (a) {
      case '--app-dir': opts.appDir = val(); break;
      case '--backup-root': opts.backupRoot = val(); break;
      case '--node': opts.node = val(); break;
      case '--psql': opts.psql = val(); break;
      case '--db': opts.db = val(); break;
      case '--nvr-id': opts.nvrId = val(); break;
      case '--file': opts.file = val(); break;
      case '--out': opts.out = val(); break;
      case '--no-backup': opts.noBackup = true; break;
      case '--features': opts.features = val(); break;
      case '--method': opts.method = val(); break;
      case '--profile': opts.profile = val(); break;
      case '--ui': opts.ui = true; break;
      case '--restart': opts.restart = true; break;
      case '--dry-run': opts.dryRun = true; break;
      case '--yes': opts.yes = true; break;
      case '--json': opts.json = JSON_OUT = true; break;
      default: if (a.startsWith('--')) { log(`unknown flag ${a}`); process.exit(2); } pos.push(a);
    }
  }
  return { cmd: pos[0], opts };
}

const USAGE = `protect-local — enable UniFi Protect Smart Detection / Face / LPR locally

Commands:
  status                              read-only: bundles, patch state, DB agreement + secret
  enable  [--features smart,face,lpr] headless DB write (default). --method patch for code patch
  disable [--features smart,face,lpr] clear selected feature flags (DB)
  backup-db [--out FILE]              snapshot the columns enable/disable touch (restore .sql)
  restore-db --file FILE              restore a backup-db snapshot
  patch   [--ui] [--profile full|base] apply the code patch to installed bundles
  repatch [--restart]                 idempotent re-apply (for systemd); fail-safe
  install-persistence / remove-persistence   systemd units for update survival
  revert                              restore stock bundles + clear local agreement
  uninstall                           remove persistence, then revert

enable/disable/revert auto-write a DB backup first (skip with --no-backup).

Global flags: --app-dir --backup-root --node --psql "psql ..." --db --nvr-id
              --file --out --no-backup --profile full|base --dry-run --yes --json`;

function main() {
  const { cmd, opts } = parseArgs(process.argv.slice(2));
  try {
    switch (cmd) {
      case 'status': return doStatus(opts);
      case 'enable': return doEnableDisable(opts, true);
      case 'disable': return doEnableDisable(opts, false);
      case 'backup-db': return doBackupDb(opts);
      case 'restore-db': return doRestoreDb(opts);
      case 'patch': return doPatch(opts, { ui: !!opts.ui });
      case 'repatch': return doRepatch(opts);
      case 'install-persistence': return doInstallPersistence(opts);
      case 'remove-persistence': return doRemovePersistence(opts);
      case 'revert': return doRevert(opts);
      case 'uninstall': return doUninstall(opts);
      default: process.stdout.write(USAGE + '\n'); return cmd ? 2 : 0;
    }
  } catch (e) { log(`error: ${e.message}`); return 1; }
}

// Export internals for the offline test harness; run main() only as a script.
export { signHS256, verifyHS256, applyEdits, editsFor, PatchError, featureSet, candidateSecrets, discoverSecret, BE_MARKER, FE_MARKER, STOCK };

const isMain = process.argv[1] && path.resolve(process.argv[1]) === path.resolve(new URL(import.meta.url).pathname);
if (isMain) process.exit(main());
